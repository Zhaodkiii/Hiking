"""Private avatar assets. Writers always lock the account before the profile."""

import logging
from datetime import timedelta

from django.conf import settings
from django.contrib.auth.models import User
from django.db import transaction
from django.db.models import Q
from django.utils.timezone import now

from file_manager.models import ManagedFile, ManagedFileBusinessRelation
from common.exceptions import APIError
from common.oss_direct import bucket_for_upload, checked_head, sign_put, worker_bucket
from common.oss_image import inspect_image, render_params

from .models import AvatarAsset, AvatarEvent, AvatarProfile, AvatarReceipt
from .services.deactivation_service import DeactivationService

log = logging.getLogger(__name__)
PENDING = ("allocated", "verifying")
MAX_SIZE = 20 * 1024 * 1024


class Problem(Exception):
    def __init__(self, code, status=400):
        self.code, self.status = code, status


def bucket():
    return bucket_for_upload(settings.ALIYUN_OSS_BUCKET)


def eligible(user):
    providers = set(user.social_identities.values_list("provider", flat=True))
    return (
        user.is_active
        and (providers != {"device"})
        and (bool(providers) or user.has_usable_password())
        and not user.deactivations.filter(
            state__in=DeactivationService.ACTIVE_STATES
        ).exists()
    )


def locked(uid):
    user = User.objects.select_for_update().get(pk=uid)
    return AvatarProfile.objects.select_for_update().get_or_create(user=user)[0]


def register(asset):
    # Called once per state transition under the profile lock. No generic file credentials.
    file = ManagedFile.objects.create(
        user_id=asset.user_id,
        original_name="source.jpg",
        mime_type="image/jpeg",
        file_ext="jpg",
        file_size=asset.byte_count,
        object_key=asset.source_key,
        storage_type="hiking_oss",
        is_public=False,
    )
    ManagedFileBusinessRelation.objects.create(
        user_id=asset.user_id,
        file=file,
        business_type="account_avatar_source",
        business_id=str(asset.pk),
    )


def transition(asset, state, actor=None, reason=""):
    asset.state, asset.reason = state, reason
    fields = ["state", "reason", "updated_at"]
    if state == "active":
        fields.append("object_version")
    asset.save(update_fields=fields)
    AvatarEvent.objects.create(asset=asset, actor=actor, state=state, reason=reason)


def advance(profile, *, changed=False):
    profile.revision += 1
    profile.avatar_revision += int(changed)
    profile.save()


@transaction.atomic
def remove(uid, actor=None, expected_asset=None, reason="REMOVED"):
    profile = locked(uid)
    if expected_asset and profile.current_id != expected_asset:
        return
    return remove_locked(profile, actor, reason)


def remove_locked(profile, actor, reason="REMOVED"):
    changed = bool(profile.current_id)
    if profile.pending_id:
        transition(profile.pending, "cancelled", actor, reason)
    if changed:
        transition(profile.current, "removed", actor, reason)
    if profile.pending_id or changed:
        profile.pending = profile.current = None
        advance(profile, changed=changed)
    return profile


def sign(asset, variant, ttl=180):
    # Never sign an untransformed source. The variant and optional verified
    # object version are immutable parts of the OSS signature.
    size = {"s128": 128, "s512": 512}.get(variant)
    if not size or asset.state != "active":
        raise Problem("AVATAR_UNAVAILABLE", 404)
    params = render_params(size, 88, version=asset.object_version, upscale=True)
    params["response-cache-control"] = "private, no-store"
    return bucket().sign_url("GET", asset.source_key, ttl, params=params, slash_safe=True)


def public_many(users):
    ids = {user.pk for user in users if user and user.is_active}
    result = {}
    if not settings.AVATAR_READ_ENABLED or not ids:
        return result
    for profile in AvatarProfile.objects.select_related("current").filter(
        user_id__in=ids, current__state="active"
    ):
        try:
            result[profile.pk] = dict(
                avatar_url=sign(profile.current, "s128"),
                avatar_revision=str(profile.avatar_revision),
                avatar_expires_at=now() + timedelta(seconds=180),
            )
        except Exception as exc:
            log.warning("avatar signing failed %s", type(exc).__name__)
    return result


def public(user):
    return public_many([user]).get(user.pk, {}) if user else {}


def operation(asset, revision, issue=False):
    result = dict(
        upload_id=str(asset.pk),
        state=asset.state,
        revision=str(revision),
        reason_code=asset.reason or None
        if asset.state in ("rejected", "expired")
        else None,
        expires_at=asset.expires_at,
        retry_after_seconds=1,
    )
    if issue and asset.state == "allocated":
        ttl = min(300, int((asset.expires_at - now()).total_seconds()))
        if ttl <= 0:
            raise Problem("UPLOAD_EXPIRED", 410)
        url, headers = sign_put(bucket(), asset.source_key, ttl, "image/jpeg", md5=asset.md5, size=asset.byte_count)
        result["upload"] = dict(
            method="PUT",
            url=url,
            headers=headers,
            max_bytes=MAX_SIZE,
            expires_at=now() + timedelta(seconds=ttl),
        )
    return result


def snapshot(profile):
    current = None
    if profile.current_id and (
        not settings.AVATAR_READ_ENABLED
        or profile.current.state != "active"
        or profile.current.user_id != profile.user_id
    ):
        current = dict(availability="unavailable")
    elif profile.current_id:
        try:
            current = dict(
                # Only the authenticated owner sees this receipt. The source is
                # permitted for local display, never as the bytes of an OSS rendition.
                owner_preview=dict(
                    upload_id=str(profile.current.pk),
                    sha256=profile.current.sha256,
                    byte_count=profile.current.byte_count,
                ),
                small_url=sign(profile.current, "s128"),
                large_url=sign(profile.current, "s512"),
                expires_at=now() + timedelta(seconds=180),
            )
        except Exception:
            current = dict(availability="unavailable")
    last = profile.pending or AvatarAsset.objects.filter(user_id=profile.pk).order_by("-created_at").first()
    return dict(
        revision=str(profile.revision),
        avatar_revision=str(profile.avatar_revision),
        current=current,
        pending=operation(profile.pending, profile.revision)
        if profile.pending_id
        else None,
        last_result=operation(last, profile.revision) if last else None,
        can_upload=settings.AVATAR_UPLOAD_ENABLED and eligible(profile.user),
    )


def head(asset):
    # Only resolve an ambiguous PUT result, e.g. when a reconnect needs a renewal.
    try:
        return checked_head(worker_bucket(), asset.source_key, size=asset.byte_count, mime="image/jpeg")
    except APIError as exc:
        if exc.status_code == 422:
            raise Problem("INVALID_IMAGE", 422) from None
        raise


def verify_master(asset, storage):
    # Content-MD5 and length are covered by the upload signature and checked
    # by OSS. The client-provided SHA-256 is only an owner-local preview hint.
    try:
        info = inspect_image(storage, asset.source_key, size=asset.byte_count, mime="image/jpeg")
    except APIError as exc:
        if exc.msg == "OBJECT_NOT_UPLOADED":
            raise Problem("OBJECT_MISSING", 409) from None
        raise
    if (info.width, info.height) != (asset.width, asset.width) or info.has_gps:
        raise Problem("INVALID_IMAGE", 422)
    return info.version or ""


@transaction.atomic
def finish(asset, expected, state, *, reason="", version=None):
    if not asset.user_id:
        return
    p = locked(asset.user_id)
    if p.pending_id != asset.pk or p.pending.state != expected:
        return
    asset = p.pending
    if asset.expires_at <= now():
        state, reason = "expired", "UPLOAD_EXPIRED"
    elif not eligible(p.user):
        state, reason = "cancelled", "ACCOUNT_UNAVAILABLE"
    if state == "active":
        if version is None:
            raise Problem("UNVERIFIED_AVATAR", 422)
        asset.object_version = version
        register(asset)
    transition(asset, state, reason=reason)
    if state == "active":
        if p.current_id:
            transition(p.current, "retired")
        p.current = asset
    p.pending = None
    advance(p, changed=state == "active")


def process(pk):
    asset = AvatarAsset.objects.filter(
        pk=pk, state="verifying", user__isnull=False
    ).first()
    if not asset:
        return
    if asset.expires_at <= now():
        finish(asset, "verifying", "expired", reason="UPLOAD_EXPIRED")
        return
    try:
        version = verify_master(asset, worker_bucket())
        finish(asset, "verifying", "active", version=version)
    except Problem as exc:
        finish(asset, "verifying", "rejected", reason=exc.code)
    except APIError as exc:
        if exc.status_code >= 500:
            raise
        finish(asset, "verifying", "rejected", reason=exc.msg)


def maintenance():
    from .tasks import verify_avatar

    for a in AvatarAsset.objects.filter(state__in=PENDING, expires_at__lte=now())[:200]:
        finish(a, a.state, "expired", reason="UPLOAD_EXPIRED")
    for pk in AvatarAsset.objects.filter(
        state="verifying", updated_at__lt=now() - timedelta(minutes=2)
    ).values_list("pk", flat=True)[:100]:
        verify_avatar.delay(str(pk))
    # Wait out signed PUTs and running workers before the final sweep.
    due = AvatarAsset.objects.filter(
        cleaned=False, expires_at__lt=now() - timedelta(minutes=10)
    ).filter(
        Q(user=None) | ~Q(state__in=(*PENDING, "active"))
    )
    for asset in due.order_by("updated_at")[:200]:
        try:
            if AvatarProfile.objects.filter(Q(pending=asset) | Q(current=asset)).exists():
                continue
            key = asset.source_key
            params = {"versionId": asset.object_version} if asset.object_version else {}
            worker_bucket().delete_object(key, params=params)
            ManagedFile.objects.filter(
                storage_type="hiking_oss", object_key=key, is_deleted=False,
            ).update(is_deleted=True, deleted_at=now())
            AvatarAsset.objects.filter(pk=asset.pk).update(cleaned=True)
        except Exception as exc:
            log.warning("avatar cleanup failed %s %s", asset.pk, type(exc).__name__)
    AvatarReceipt.objects.filter(created_at__lt=now() - timedelta(days=2)).delete()
