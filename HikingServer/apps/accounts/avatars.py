"""Private avatar assets. Writers always lock the account before the profile."""

import hashlib
import logging
from datetime import timedelta
from io import BytesIO

import oss2
from django.conf import settings
from django.contrib.auth.models import User
from django.db import transaction
from django.db.models import Q
from django.utils.timezone import now
from PIL import Image, ImageOps, UnidentifiedImageError

from file_manager.models import ManagedFile, ManagedFileBusinessRelation
from hiking_records.storage import bucket_for_upload

from .models import AvatarAsset, AvatarEvent, AvatarProfile, AvatarReceipt
from .services.deactivation_service import DeactivationService

log = logging.getLogger(__name__)
PENDING = ("allocated", "verifying", "reviewing")
MAX_SIZE = 2 * 1024 * 1024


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


def register(asset, variant, size):
    # Called once per state transition under the profile lock. No generic file credentials.
    usage = {"source": "source", "s128": "small", "s512": "large"}[variant]
    file = ManagedFile.objects.create(
        user_id=asset.user_id,
        original_name=f"{variant}.jpg",
        mime_type="image/jpeg",
        file_ext="jpg",
        file_size=size,
        object_key=asset.key(variant),
        storage_type="hiking_oss",
        is_public=False,
    )
    ManagedFileBusinessRelation.objects.create(
        user_id=asset.user_id,
        file=file,
        business_type=f"account_avatar_{usage}",
        business_id=str(asset.pk),
    )


def transition(asset, state, actor=None, reason=""):
    asset.state, asset.reason = state, reason
    asset.save(update_fields=["state", "reason", "updated_at"])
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
    return bucket().sign_url("GET", asset.key(variant), ttl, slash_safe=True)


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
        retry_after_seconds=5,
    )
    if issue and asset.state == "allocated":
        ttl = min(300, int((asset.expires_at - now()).total_seconds()))
        if ttl <= 0:
            raise Problem("UPLOAD_EXPIRED", 410)
        headers = {
            "Content-Type": "image/jpeg",
            "Content-MD5": asset.md5,
            "x-oss-forbid-overwrite": "true",
            "x-oss-object-acl": "private",
        }
        url = bucket().sign_url(
            "PUT", asset.key("source"), ttl, headers=headers, slash_safe=True
        )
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
    last = (
        AvatarAsset.objects.filter(user_id=profile.pk).order_by("-created_at").first()
    )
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
    try:
        obj = bucket().head_object(asset.key("source"))
    except oss2.exceptions.ServerError as exc:
        if exc.status == 404:
            return None
        raise
    if obj.content_length != asset.byte_count or obj.content_type != "image/jpeg":
        raise Problem("INVALID_IMAGE", 422)
    return obj


def variants(asset):
    obj = head(asset)
    if not obj:
        raise Problem("OBJECT_MISSING", 409)
    raw = (
        bucket()
        .get_object(asset.key("source"), headers={"If-Match": obj.etag})
        .read(MAX_SIZE + 1)
    )
    if len(raw) != asset.byte_count or hashlib.sha256(raw).hexdigest() != asset.sha256:
        raise Problem("DIGEST_MISMATCH", 422)
    try:
        with Image.open(BytesIO(raw), formats=["JPEG"]) as img:
            if (
                img.size != (asset.width, asset.width)
                or getattr(img, "n_frames", 1) != 1
            ):
                raise ValueError
            clean = ImageOps.exif_transpose(img).convert("RGB")
            clean.info.clear()
            result = {}
            for size in (128, 512):
                buf = BytesIO()
                clean.resize((size, size), Image.Resampling.LANCZOS).save(
                    buf, "JPEG", quality=88
                )
                result[f"s{size}"] = buf.getvalue()
            return result
    except (
        UnidentifiedImageError,
        Image.DecompressionBombError,
        ValueError,
        OSError,
        SyntaxError,
    ):
        raise Problem("INVALID_IMAGE", 422)


@transaction.atomic
def finish(asset, expected, state, actor=None, reason="", images=None):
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
    if images and state == "active":
        for variant, image in images.items():
            register(asset, variant, len(image))
    transition(asset, state, actor, reason)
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
    try:
        images = variants(asset)
        # Never serve private candidates until both objects exist and publication wins the lock.
        for name, data in images.items():
            bucket().put_object(
                asset.key(name),
                data,
                headers={
                    "Content-Type": "image/jpeg",
                    "x-oss-object-acl": "private",
                    "Cache-Control": "private, no-store",
                },
            )
        finish(asset, "verifying", "active", images=images)
    except Problem as exc:
        finish(asset, "verifying", "rejected", reason=exc.code)


def publish_legacy_avatars():
    # The previous worker entered this state only after validation and both private writes.
    # finish rechecks ownership, expiry, pending pointer and account eligibility under lock.
    for asset in AvatarAsset.objects.filter(state="reviewing", user__isnull=False)[
        :200
    ]:
        finish(asset, "reviewing", "active")


def maintenance():
    from .tasks import verify_avatar

    publish_legacy_avatars()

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
        Q(user=None)
        | ~Q(state__in=(*PENDING, "active"))
        | Q(state="active", source_deleted=False)
    )
    for asset in due.order_by("updated_at")[:200]:
        try:
            if AvatarProfile.objects.filter(pending=asset).exists():
                continue
            keep = AvatarProfile.objects.filter(current=asset).exists()
            for variant in ("source",) if keep else ("source", "s128", "s512"):
                bucket().delete_object(asset.key(variant))
                ManagedFile.objects.filter(
                    storage_type="hiking_oss",
                    object_key=asset.key(variant),
                    is_deleted=False,
                ).update(is_deleted=True, deleted_at=now())
            AvatarAsset.objects.filter(pk=asset.pk).update(
                cleaned=not keep, source_deleted=True
            )
        except Exception as exc:
            log.warning("avatar cleanup failed %s %s", asset.pk, type(exc).__name__)
    AvatarReceipt.objects.filter(created_at__lt=now() - timedelta(days=2)).delete()
