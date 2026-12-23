import base64
import hashlib
import json
import re
from datetime import timedelta
from uuid import UUID

from django.conf import settings
from django.db import transaction
from django.utils.timezone import now
from rest_framework.parsers import JSONParser
from rest_framework.permissions import IsAuthenticated
from rest_framework.throttling import UserRateThrottle
from rest_framework.views import APIView

from common.http_cache import etag_matches
from common.response import error_response, success_response

from . import avatars as av
from .models import AvatarAsset, AvatarEvent, AvatarProfile, AvatarReceipt
from .tasks import verify_avatar


class AvatarThrottle(UserRateThrottle):
    scope = "account_avatar"
    rate = "90/min"


def validate(body):
    size = body.get("byte_count")
    width = body.get("width")
    if (
        body.get("mime") != "image/jpeg"
        or type(size) is not int
        or not 0 < size <= av.MAX_SIZE
        or type(width) is not int
        or not 256 <= width <= 1024
        or body.get("height") != width
        or not re.fullmatch("[a-f0-9]{64}", str(body.get("sha256")))
        or not re.fullmatch("[A-Za-z0-9+/]{22}==", str(body.get("md5_base64")))
    ):
        raise av.Problem("INVALID_IMAGE", 422)
    if len(base64.b64decode(body["md5_base64"])) != 16:
        raise av.Problem("INVALID_IMAGE", 422)


class AvatarView(APIView):
    permission_classes = [IsAuthenticated]
    throttle_classes = [AvatarThrottle]
    parser_classes = [JSONParser]
    action = "profile"

    def finalize_response(self, *args, **kwargs):
        response = super().finalize_response(*args, **kwargs)
        response["Cache-Control"] = "private, no-store"
        return response

    def get(self, request, pk=None):
        if self.action not in ("profile", "detail"):
            return self.http_method_not_allowed(request)
        profile = (
            AvatarProfile.objects.select_related("current", "pending", "user")
            .filter(user=request.user)
            .first()
        )
        profile = profile or AvatarProfile(user=request.user)
        if pk:
            asset = AvatarAsset.objects.filter(user=request.user, pk=pk).first()
            if not asset:
                return error_response("NOT_FOUND", 4040, 404)
            return success_response(av.operation(asset, profile.revision))
        response = success_response(av.snapshot(profile))
        response["ETag"] = f'"{profile.revision}"'
        return response

    def post(self, request, pk=None):
        if request.method != (
            "DELETE" if self.action in ("profile", "detail") else "POST"
        ):
            return self.http_method_not_allowed(request)
        if not isinstance(request.data, dict):
            return error_response("INVALID_ARGUMENT", 4000, 400)
        try:
            with transaction.atomic():
                return self.mutate(request, pk)
        except av.Problem as exc:
            return error_response(
                exc.code, exc.status * 10, exc.status, {"reason_code": exc.code}
            )
        except Exception as exc:
            av.log.error("avatar write failed %s", type(exc).__name__)
            return error_response(
                "STORAGE_UNAVAILABLE", 5030, 503, {"reason_code": "STORAGE_UNAVAILABLE"}
            )

    delete = post

    def mutate(self, request, pk):
        user, body = request.user, request.data
        try:
            key = UUID(request.headers.get("Idempotency-Key", ""))
        except ValueError:
            raise av.Problem("INVALID_IDEMPOTENCY_KEY")
        match = request.headers.get("If-Match")
        # "uploaded" is a transport hint, never authority to publish. An app
        # recovering after a crash may not know the outcome of the previous PUT.
        identity = body
        if self.action == "complete":
            if type(body.get("uploaded", False)) is not bool:
                raise av.Problem("INVALID_ARGUMENT")
            identity = {name: value for name, value in body.items() if name != "uploaded"}
        fingerprint = hashlib.sha256(
            json.dumps([request.path, identity, match], sort_keys=True).encode()
        ).hexdigest()
        p = av.locked(user.pk)
        receipt = AvatarReceipt.objects.select_related("asset").filter(user=user, key=key).first()
        if receipt:
            if receipt.fingerprint != fingerprint:
                raise av.Problem("IDEMPOTENCY_CONFLICT", 409)
            if not receipt.asset_id:
                return success_response(av.snapshot(p))
            return success_response(
                av.operation(
                    receipt.asset,
                    p.revision,
                    self.action in ("create", "renew")
                    and settings.AVATAR_UPLOAD_ENABLED
                    and av.eligible(p.user),
                )
            )
        status = 200
        asset = None
        if self.action == "profile":
            if not match:
                raise av.Problem("PRECONDITION_REQUIRED", 428)
            if not etag_matches(match, f'"{p.revision}"', strong=True, allow_star=False):
                raise av.Problem("REVISION_CONFLICT", 412)
            av.remove_locked(p, user)
        elif self.action == "create":
            if not settings.AVATAR_UPLOAD_ENABLED or not av.eligible(p.user):
                raise av.Problem("UPLOAD_DISABLED", 403)
            validate(body)
            if body.get("expected_revision") != str(p.revision):
                raise av.Problem("REVISION_CONFLICT", 409)
            if (
                AvatarAsset.objects.filter(
                    user=user, created_at__gt=now() - timedelta(hours=1)
                ).count()
                >= 20
            ):
                raise av.Problem("RATE_LIMITED", 429)
            if p.pending_id:
                av.transition(p.pending, "superseded", user)
            asset = AvatarAsset.objects.create(
                user=user,
                prefix=f"hiking/{settings.HIKING_OSS_ENV}/avatars",
                byte_count=body["byte_count"],
                width=body["width"],
                sha256=body["sha256"],
                md5=body["md5_base64"],
                expires_at=now() + timedelta(minutes=30),
            )
            AvatarEvent.objects.create(asset=asset, actor=user, state=asset.state)
            p.pending = asset
            av.advance(p)
            status = 201
        else:
            asset = AvatarAsset.objects.filter(user=user, pk=pk).first()
            if not asset:
                raise av.Problem("NOT_FOUND", 404)
            if self.action == "detail":
                if asset.state in ("active", "retired", "removed"):
                    raise av.Problem("ALREADY_PUBLISHED", 409)
                if p.pending_id == pk:
                    av.transition(asset, "cancelled", user)
                    p.pending = None
                    av.advance(p)
            elif asset.state == "allocated" and p.pending_id == pk:
                if not av.eligible(p.user):
                    raise av.Problem("ACCOUNT_UNAVAILABLE", 403)
                if asset.expires_at <= now():
                    raise av.Problem("UPLOAD_EXPIRED", 410)
                if self.action == "renew":
                    if not settings.AVATAR_UPLOAD_ENABLED or av.head(asset):
                        raise av.Problem("CANNOT_RENEW", 409)
                else:
                    if not body.get("uploaded") and not av.head(asset):
                        raise av.Problem("OBJECT_MISSING", 409)
                    av.transition(asset, "verifying", user)
                    transaction.on_commit(
                        lambda: verify_avatar.delay(str(pk)), robust=True
                    )
                    status = 202
            elif self.action == "renew":
                raise av.Problem("CANNOT_RENEW", 409)
        AvatarReceipt.objects.create(
            user=user, key=key, fingerprint=fingerprint, asset=asset
        )
        data = (
            av.operation(asset, p.revision, self.action in ("create", "renew"))
            if asset
            else av.snapshot(p)
        )
        return success_response(data, status_code=status)
