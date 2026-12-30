"""Route and validate against the same versioned HTTP contract as iOS."""

import hashlib
import json
import logging
import math
import re
from datetime import timedelta
from pathlib import Path
from time import monotonic
from uuid import uuid4

from accounts.auth.authentication import SparkJWTAuthentication
from django.conf import settings
from django.core.cache import caches
from django.db import DatabaseError, transaction
from django.urls import path
from django.utils.timezone import now
from jsonschema import Draft202012Validator, FormatChecker
from rest_framework import exceptions
from rest_framework.parsers import JSONParser
from rest_framework.permissions import AllowAny
from rest_framework.renderers import JSONRenderer
from rest_framework.response import Response
from rest_framework.views import APIView

from . import collaboration, personal
from .core import Failure, fail, formal_account
from .models import Receipt

spec = json.loads(Path(__file__).with_name("openapi.json").read_text())
checker = FormatChecker()
logger = logging.getLogger(__name__)


def validate(value, schema):
    check = Draft202012Validator({**schema, "components": spec["components"]}, format_checker=checker)
    if not check.is_valid(value):
        fail("INVALID_ARGUMENT")
    if schema.get("pattern", "").startswith("^(0|") and int(value) > 2**63 - 1:
        fail("INVALID_ARGUMENT")


def parse(request, definition, params):
    query = dict(request.query_params.items())
    arguments = {}
    for arg in definition.get("parameters", []):
        key = arg["name"]
        schema = arg["schema"]
        if arg["in"] == "path":
            value = str(params[key])
        elif arg["in"] == "header":
            value = request.headers.get(key)
        else:
            if len(request.query_params.getlist(key)) > 1:
                fail("INVALID_ARGUMENT")
            value = query.pop(key, None)
            if value is not None:
                if (
                    schema.get("type") == "integer"
                    and value.isascii()
                    and value.isdigit()
                    and len(value) < 20
                ):
                    value = int(value)
                if schema.get("type") == "number":
                    try:
                        value = float(value)
                    except ValueError:
                        fail("INVALID_ARGUMENT")
                    if not math.isfinite(value):
                        fail("INVALID_ARGUMENT")
                if schema.get("type") == "boolean":
                    value = {"true": True, "false": False}.get(value, value)
                arguments[key] = value
        if value is not None or arg.get("required"):
            validate(value, schema)
    if query:
        fail("INVALID_ARGUMENT")
    if definition.get("requestBody"):
        body = request.data
        validate(body, definition["requestBody"]["content"]["application/json"]["schema"])
        arguments.update(body)
    elif request.data:
        fail("INVALID_ARGUMENT")
    return arguments


def dispatch_operation(op, request, body, **params):
    if op in personal.OPS:
        return personal.handle(op, request, body, **params)
    if op in collaboration.OPS:
        return collaboration.handle(op, request, body, **params)
    if op == "syncInbox":
        from .inbox_sync import sync

        return sync(request, body)
    if op == "inboxServices":
        from .inbox_sync import services

        return services(request.user)
    if op.startswith("trail"):
        from .trail import handle

        return handle(op, request, body, **params)
    if op == "avatarLinks":
        from .social import avatar_links

        return avatar_links(request.user, params["room_id"], body)
    if op == "ticket":
        from .socket import ticket

        return ticket(request, body)
    if op in {"getRoom", "teamRoom", "inbox", "setThread"}:
        from .rooms import handle
    elif op in {
        "history",
        "searchMessages",
        "send",
        "events",
        "lookupReceipt",
        "messageContext",
        "react",
        "unreact",
        "removeLocation",
        "withdraw",
        "cleanupPreview",
        "cleanupStatus",
        "startCleanup",
    }:
        from .messages import handle
    elif op in {
        "mediaStatus",
        "allocateBatch",
        "allocateMedia",
        "getLink",
        "batchLinks",
        "abortMedia",
        "renewMedia",
    }:
        from .media import handle
    elif op.startswith(("anonymous", "avatar", "team")) or op in {"positions", "presence", "previewLocation"}:
        from .sharing import handle
    elif request.path.startswith("/api/admin/") or op in {"report", "cases", "appeal"}:
        from .moderation import handle
    else:
        from .social import handle
    return handle(op, request, body, **params)


def run(op, request, body, **params):
    if op == "clientDiagnostics":
        # No receipts or free-form payloads. Suppress retries if the acknowledgement was lost.
        cache = caches["map_chat"]
        for event in body["events"]:
            if cache.add(f"im:diag:{request.user.pk}:{event['request_id']}", 1, timeout=86400):
                logger.warning(
                    "im.client kind=%s code=%d occurred_at=%d client_request=%s",
                    event["kind"], event["code"], event["timestamp"], event["request_id"],
                )
        return {"ok": True}
    # A live fix must not create a persistent receipt (or a 31-day digest of GPS data).
    # Live sessions use client_session_id, generation and monotone seq in the expiring cache.
    if op.startswith(("anonymous", "avatar", "team")) and op.endswith(("Start", "Update", "Stop")):
        return dispatch_operation(op, request, body, **params)
    key = request.headers.get("Idempotency-Key")
    if (
        request.method == "GET"
        or (op == "trailJoin" and body["action"] in ("preview", "status"))
        or op
        in {
            "syncPrivate",
            "searchMessages",
            "syncInbox",
            "ticket",
            "previewLocation",
            "getLink",
            "batchLinks",
            "avatarLinks",
            "previewRoom",
        }
    ):
        return dispatch_operation(op, request, body, **params)
    validate(key, {"type": "string", "format": "uuid"})
    for field in ("client_message_id", "client_media_id", "client_request_id", "request_id"):
        if field in body and body[field].lower() != key.lower():
            fail("CLIENT_ID_CONFLICT", 409)
    digest = hashlib.sha256(
        json.dumps([request.method, request.path, body], sort_keys=True, separators=(",", ":")).encode()
    ).hexdigest()
    request.im_digest = digest
    from .journal import collect

    with transaction.atomic(), collect():
        # Committed receipts are immutable. FOR UPDATE after duplicate INSERT creates S-to-X deadlocks on MySQL.
        receipt, new = Receipt.objects.get_or_create(
            user=request.user,
            operation=op,
            request_uuid=key,
            defaults=dict(digest=digest, expires_at=now() + timedelta(days=31), state="accepted"),
        )
        if receipt.digest != digest:
            fail("CLIENT_ID_CONFLICT", 409)
        request.im_replay = not new
        if not new and receipt.result is not None and not request.path.startswith("/api/admin/"):
            if "schedule_id" in receipt.result:
                from .models import ScheduledMessage

                row = ScheduledMessage.objects.filter(
                    user=request.user, uuid=receipt.result["schedule_id"]
                ).first()
                if not row:
                    fail("RESOURCE_UNAVAILABLE", 404)
                return personal.schedule_view(row)
            if "card_id" in receipt.result:
                from .models import TeamCard

                row = TeamCard.objects.filter(uuid=receipt.result["card_id"]).first()
                if not row:
                    fail("RESOURCE_UNAVAILABLE", 404)
                return collaboration.handle(
                    "readCard", request, {}, plan_id=row.room.plan.uuid, card_id=row.uuid
                )
            if op in collaboration.OPS:
                room = collaboration.room_for(params["plan_id"], request.user, False)
                if op in collaboration.MANAGE and room.plan.organizer_id != request.user.pk:
                    fail("TEAM_ACCESS_REVOKED", 403)
            if op in {"saveMessages", "hideMessages", "forwardMessages"}:
                from .core import get_room

                get_room(request.user, params.get("room_id") or body["room_id"])
                if "source_room_id" in body:
                    get_room(request.user, body["source_room_id"])
            return receipt.result
        result = dispatch_operation(op, request, body, **params)
        data = result[0] if isinstance(result, tuple) else result
        # Persist only compact non-secret acknowledgements. Messages and media
        # always re-check visibility and project the current version.
        if op in (personal.OPS | collaboration.OPS):
            receipt.result = {k: data[k] for k in ("schedule_id", "card_id") if k in data} or json.loads(
                JSONRenderer().render(data)
            )
            receipt.save(update_fields=["result"])
        elif op in {
            "createBlocks",
            "createDenies",
            "updatePrefs",
            "report",
            "appeal",
            "react",
            "unreact",
            "startCleanup",
        }:
            receipt.result = json.loads(JSONRenderer().render(data))
            receipt.save(update_fields=["result"])
        return result


class Endpoint(APIView):
    authentication_classes = [SparkJWTAuthentication]
    permission_classes = [AllowAny]
    parser_classes = [JSONParser]
    renderer_classes = [JSONRenderer]
    operations = {}

    def handle_exception(self, exc):
        if isinstance(exc, Failure):
            code, status, details = exc.code, exc.status, exc.details
        elif isinstance(exc, exceptions.APIException):
            status = exc.status_code
            code = "AUTH_REQUIRED" if status == 401 else "INVALID_ARGUMENT"
            details = {}
        else:
            # Keep SQL, user identifiers, message text and credentials out of logs.
            method = self.request.method
            operation = self.operations.get(method.lower(), {}).get("operationId", "unknown")
            errno = (
                exc.args[0]
                if isinstance(exc, DatabaseError) and exc.args and isinstance(exc.args[0], int)
                else None
            )
            column = None
            if errno == 1054 and len(exc.args) > 1:
                match = re.match(r"Unknown column '([a-zA-Z0-9_.]{1,130})'", str(exc.args[1]))
                column = match[1] if match else None
            logger.error(
                "IM operation failed method=%s operation=%s exception=%s db_code=%s missing_column=%s",
                method,
                operation,
                type(exc).__name__,
                errno,
                column,
            )
            if getattr(settings, "IM_RAISE", False):
                raise exc
            code, status, details = "IM_UNAVAILABLE", 503, {}
        request_id = getattr(self.request, "request_id", None) or str(uuid4())
        return Response(dict(code=-1, msg=code, data=dict(request_id=request_id, **details)), status=status)

    def finalize_response(self, *args, **kwargs):
        response = super().finalize_response(*args, **kwargs)
        if hasattr(self, "_media_operation"):
            elapsed_ms = round((monotonic() - self._media_started) * 1000)
            logger.info(
                "im.media operation=%s status=%d elapsed_ms=%d",
                self._media_operation,
                response.status_code,
                elapsed_ms,
            )
        response["Cache-Control"] = "private, no-store"
        return response

    def execute(self, request, **params):
        definition = self.operations.get(request.method.lower())
        if not definition:
            fail("METHOD_NOT_ALLOWED", 405)
        op = definition["operationId"]
        if op in {"allocateBatch", "allocateMedia", "renewMedia", "abortMedia", "getLink", "batchLinks"}:
            self._media_started = monotonic()
            self._media_operation = op
        privacy_ops = {
            "cancelScheduled",
            "anonymousStop",
            "avatarStop",
            "teamStop",
            "withdraw",
            "removeLocation",
            "abortMedia",
            "cleanupPreview",
            "startCleanup",
            "cleanupStatus",
            "report",
            "appeal",
            "cases",
            "lookupReceipt",
        }
        if not settings.IM_ENABLED and op not in privacy_ops and not request.path.startswith("/api/admin/"):
            fail("IM_DISABLED", 503)
        if not request.user.is_authenticated:
            fail("AUTH_REQUIRED", 401)
        if not formal_account(request.user):
            fail("FORMAL_ACCOUNT_REQUIRED", 403)
        limit_bytes = 2 * 1024 * 1024 if op == "trailChange" else 65536
        if int(request.META.get("CONTENT_LENGTH") or 0) > limit_bytes:
            fail("PAYLOAD_TOO_LARGE", 413)
        if op in (personal.OPS | collaboration.OPS) or op in {
            "clientDiagnostics",
            "avatarNearby",
            "avatarLinks",
            "send",
            "ticket",
            "allocateBatch",
            "allocateMedia",
            "searchMessages",
            "contactProfile",
            "report",
            "card",
            "direct",
        }:
            cache = caches["map_chat"]
            key = f"rate:{op}:{request.user.pk}:{int(now().timestamp())//60}"
            cache.add(key, 0, timeout=90)
            limit = {"clientDiagnostics": 4, "report": 10, "searchMessages": 30}.get(op, 60)
            if cache.incr(key) > limit:
                fail("RATE_LIMITED", 429, retry_after=60)
        body = parse(request, definition, params)
        result = run(op, request, body, **params)
        data, status = result if isinstance(result, tuple) else (result, 200)
        return Response(dict(code=0, msg="success", data=data), status=status)

    get = post = put = patch = delete = execute


def route(raw):
    return re.sub(
        r"\{(\w+)\}", lambda m: "<" + ("str" if m[1] == "key" else "uuid") + ":" + m[1] + ">", raw.lstrip("/")
    )


urlpatterns = [path(route(raw), Endpoint.as_view(operations=ops)) for raw, ops in spec["paths"].items()]
