"""HK-30 request discipline. The command table contains only digests and non-secret responses."""

import json
import re
from datetime import timedelta
from uuid import UUID, uuid4

from django.core import signing
from django.core.cache import caches
from django.db import IntegrityError, transaction
from django.utils.crypto import salted_hmac
from django.utils.dateparse import parse_datetime
from django.utils.timezone import is_aware, now
from redis.exceptions import RedisError
from rest_framework.exceptions import APIException
from rest_framework.parsers import JSONParser
from rest_framework.permissions import AllowAny
from rest_framework.response import Response
from rest_framework.views import APIView

from accounts.models import AccountDeviceSession
from accounts.services.device_session_service import DeviceSessionService
from map_chat.core import Failure

from .models import Command


class Problem(Exception):
    def __init__(
        self, code="FIELD_INVALID", status=422, message="请求参数有误", **details
    ):
        self.status = status
        self.error = dict(
            code=code, message=message, retryable=status in (429, 503, 504), **details
        )


def missing():
    raise Problem("TARGET_UNAVAILABLE", 404, "内容不可查看或已失效")


def require(condition):
    if not condition:
        raise Problem()


def fields(data, required="", optional=""):
    required = set(required.split())
    require(
        isinstance(data, dict)
        and required <= data.keys() <= required.union(optional.split())
    )


def uuid(value):
    try:
        return UUID(str(value))
    except ValueError:
        raise Problem() from None


def revision(value):
    require(
        type(value) in (int, str)
        and re.fullmatch(r"(0|[1-9][0-9]{0,18})", str(value))
        and int(value) < 2**63
    )
    return int(value)


def match(request, value):
    tag = request.headers.get("If-Match")
    if not tag:
        raise Problem("PRECONDITION_REQUIRED", 428, "请先读取最新版本")
    if tag != f'"{value}"':
        raise Problem(
            "VERSION_MISMATCH",
            412,
            "数据已经变化，请刷新后重试",
            current_rev=str(value),
        )


def date(value):
    try:
        stamp = parse_datetime(value)
        require(stamp and is_aware(stamp))
        return stamp
    except (TypeError, ValueError, OverflowError):
        raise Problem() from None


def digest(purpose, *parts):
    payload = json.dumps(parts, sort_keys=True, separators=(",", ":"), default=str)
    return salted_hmac(
        "push_mobile." + purpose, payload, algorithm="sha256"
    ).hexdigest()


def scope_key(request):
    """Signed cursors must not expose database identifiers or transfer across sessions."""
    return digest(
        "session", request.user.pk, request.install.pk, request.install.session_version
    )


def limit(bucket, identity, maximum):
    key = digest("limit", bucket, identity, int(now().timestamp()) // 60)
    cache = caches["map_chat"]
    try:
        if not cache.add(key, 1, timeout=70) and cache.incr(key) > maximum:
            raise Problem("RATE_LIMITED", 429, "操作过于频繁", retry_after_s=60)
    except (ConnectionError, TimeoutError, ValueError, RedisError):
        raise Problem("CHANNEL_UNAVAILABLE", 503, "服务繁忙，请稍后重试") from None


def signed(scope, data):
    return signing.dumps(data, salt="notify." + scope, compress=True)


def unsign(scope, value, age):
    require(isinstance(value, str) and len(value) < 4096)
    try:
        return signing.loads(value, salt="notify." + scope, max_age=age)
    except (signing.BadSignature, ValueError):
        raise Problem("CURSOR_EXPIRED", 410, "数据已更新，请重新同步") from None


def envelope(request, data, status=200, error=False):
    try:
        request_id = UUID(str(request.headers.get("X-Request-ID", "")))
    except ValueError:
        request_id = uuid4()
    body = {
        "request_id": str(request_id),
        "server_time": now().isoformat(),
        "error" if error else "data": data,
    }
    response = Response(body, status=status)
    response["Cache-Control"] = "no-store"
    if error and "retry_after_s" in data:
        response["Retry-After"] = str(data["retry_after_s"])
    return response


class Mobile(APIView):
    parser_classes = (JSONParser,)
    handlers = None

    def handle_exception(self, exc):
        if isinstance(exc, Failure):
            exc = Problem(exc.code, exc.status, "会话状态已改变，请重新查看")
        if isinstance(exc, APIException):
            exc = (
                Problem("SESSION_EXPIRED", 401, "请重新登录")
                if exc.status_code in (401, 403)
                else Problem("MALFORMED", exc.status_code, "请求格式有误")
            )
        if isinstance(exc, IntegrityError):
            exc = Problem("REV_CONFLICT", 409, "状态发生变化，请重新同步")
        if isinstance(exc, Problem):
            return envelope(self.request, exc.error, exc.status, True)
        return super().handle_exception(exc)

    @transaction.atomic
    def execute(self, request, **kw):
        action = self.handlers.get(request.method)
        if not action:
            return self.http_method_not_allowed(request)
        if request.method != "GET":
            require(not request.query_params)
        if int(request.META.get("CONTENT_LENGTH") or 0) > 32768:
            raise Problem("MALFORMED", 413, "请求过大")
        data = request.query_params.dict() if request.method == "GET" else request.data
        require(isinstance(data, dict))
        saved_key = None
        if action.__name__ != "revoke":
            claims = DeviceSessionService._claims_from_validated_token(
                request.auth or {}
            )
            sessions = AccountDeviceSession.objects.filter(
                pk=claims.get("device_session_id"),
                user=request.user,
                status="active",
                session_version=claims.get("session_version"),
                trusted_device__is_revoked=False,
            )
            if request.method != "GET":
                sessions = sessions.select_for_update()
            request.install = sessions.first()
            if not request.install:
                raise Problem("SESSION_EXPIRED", 401, "请重新登录")
            if request.method != "GET" and action.__name__ not in ("sync", "resolve"):
                key = uuid(request.headers.get("Idempotency-Key"))
                saved_key = digest(
                    "key",
                    request.user.pk,
                    request.install.pk,
                    request.install.session_version,
                    request.method,
                    request.path,
                    key,
                )
                bodyhash = digest("command", data, request.headers.get("If-Match"))
                previous = Command.objects.filter(pk=saved_key).first()
                if previous and previous.digest != bodyhash:
                    raise Problem("KEY_REUSED", 409, "不可重复使用操作编号")
                if previous:
                    if action.__name__ == "bind":
                        from .devices import replay_bind

                        return envelope(request, replay_bind(request, previous.result))
                    if action.__name__ == "action":
                        from .actions import status

                        return envelope(
                            request,
                            status(request, {}, previous.result["operation_id"]),
                        )
                    return envelope(request, previous.result)
        if (
            action.__name__ == "bind"
            and int(request.META.get("CONTENT_LENGTH") or 0) > 16384
        ):
            raise Problem("MALFORMED", 413, "登记请求过大")
        result = action(request, data, **kw)
        if isinstance(result, Response):
            return result
        if saved_key:
            Command.objects.create(
                key=saved_key,
                user=request.user,
                digest=bodyhash,
                result={k: v for k, v in result.items() if k != "revoke_handle"},
                expires_at=now() + timedelta(hours=25),
            )
        return envelope(request, result)

    get = post = put = patch = delete = execute


class PublicRevoke(Mobile):
    permission_classes = (AllowAny,)
    authentication_classes = ()
