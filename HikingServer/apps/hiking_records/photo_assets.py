"""Durable, independently retriable public-safe renderings of private photos."""
import logging
import re
from datetime import timedelta
from hashlib import sha256
from io import BytesIO
from uuid import uuid4, uuid5

import oss2
from django.conf import settings
from django.db import transaction
from django.db.models import F
from django.utils import timezone
from PIL import Image, ImageOps
from pillow_heif import register_heif_opener

from common.exceptions import APIError
from common.oss_acl import require_private_reuse

from . import storage
from .content import PHOTO_PIXEL_LIMIT
from .models import HikingPhotoAsset, HikingUploadSession

register_heif_opener(thumbnails=False)
logger = logging.getLogger(__name__)
RUNNABLE = ("queued", "processing", "retry_wait")


def schedule_photo(upload):
    if upload.purpose != HikingUploadSession.Purpose.PHOTO or not upload.file_id:
        return
    from hiking_routes.tasks import prepare_photo
    row, created = HikingPhotoAsset.objects.get_or_create(
        upload=upload, defaults={"next_at": timezone.now()},
    )
    if created:
        transaction.on_commit(lambda: prepare_photo.apply_async(args=(row.pk,), retry=False), robust=True)


def _object_key(upload, filename, digest):
    # Signed URLs are visible to readers. Never put an account or private file ID in them.
    public_id = uuid5(upload.uuid, "sanitized-photo")
    return (f"hiking/{settings.HIKING_OSS_ENV}/media/{public_id.int % 1000}/"
            f"{public_id}/v1/{digest}/{filename}")


def _write(upload, filename, data):
    digest = sha256(data).hexdigest()
    key = _object_key(upload, filename, digest)
    bucket = storage.worker_bucket(upload.bucket)
    try:
        bucket.put_object(key, data, headers={
            "Content-Type": "image/jpeg", "x-oss-object-acl": "private", "x-oss-forbid-overwrite": "true",
        })
    except oss2.exceptions.OssError as exc:
        if not storage.already_exists(exc):
            raise
        require_private_reuse(bucket, key)
        storage.read_verified(bucket, key, len(data), digest)
    return {"bucket": upload.bucket, "final_key": key, "size": len(data), "sha256": digest}


def image_derivatives(content, *, need_display=True, need_thumbnail=True):
    """Create fresh RGB images so EXIF, thumbnails, ICC and XMP never carry over."""
    try:
        with Image.open(BytesIO(content)) as image:
            if image.width * image.height > PHOTO_PIXEL_LIMIT:
                raise ValueError
            ImageOps.exif_transpose(image, in_place=True)
            display = _jpeg(image, (1920, 1920), 85) if need_display else None
            thumbnail = _jpeg(image, (450, 450), 78) if need_thumbnail else None
            return display, thumbnail
    except (OSError, ValueError, TypeError, Image.DecompressionBombError) as exc:
        raise APIError("INVALID_ROUTE_PHOTO", status_code=422) from exc


def _jpeg(image, size, quality):
    # Dropping alpha alone would expose pixels hidden by a transparent mask.
    transparent = image.has_transparency_data
    image = image.convert("RGBA" if transparent else "RGB")
    image.thumbnail(size, Image.Resampling.LANCZOS)
    clean = Image.new("RGB", image.size, "white")
    clean.paste(image, mask=image.getchannel("A") if transparent else None)
    stream = BytesIO()
    clean.save(stream, format="JPEG", quality=quality, optimize=True)
    return stream.getvalue()


def _render(asset, claimed):
    upload = asset.upload
    if not (upload.file_id and not upload.file.is_deleted and not upload.activity.deleted_at
            and upload.owner_id == upload.activity.owner_id == upload.file.user_id
            and upload.purpose == HikingUploadSession.Purpose.PHOTO):
        raise APIError("FILE_NOT_FOUND", status_code=404)
    # A retry may already have one derivative from an earlier worker lease.
    for descriptor in (asset.display, asset.thumbnail):
        if descriptor:
            require_private_reuse(storage.worker_bucket(upload.bucket), descriptor["final_key"])
    if not asset.display or not asset.thumbnail:
        display, thumb = image_derivatives(
            storage.read_original(upload),
            need_display=not asset.display, need_thumbnail=not asset.thumbnail,
        )
        for attr, filename, data in (("display", "display.jpg", display), ("thumbnail", "thumb.jpg", thumb)):
            if data is None:
                continue
            descriptor = _write(upload, filename, data)
            if not claimed.update(**{attr: descriptor}):
                return
    claimed.update(state="ready", token=None, error_code="", updated_at=timezone.now(), next_at=timezone.now())


def render_photo(asset_id):
    now, token = timezone.now(), uuid4()
    rows = HikingPhotoAsset.objects.filter(pk=asset_id)
    if not rows.filter(state__in=RUNNABLE, next_at__lte=now).update(
        state="processing", token=token, next_at=now + timedelta(minutes=5), attempts=F("attempts") + 1,
    ):
        return
    claimed = rows.filter(token=token)
    asset = claimed.select_related("upload__file", "upload__activity").first()
    if asset is None:
        return
    try:
        _render(asset, claimed)
    except Exception as exc:  # noqa: BLE001 - persist a redacted retry outcome at the worker boundary
        recoverable = not isinstance(exc, APIError) or exc.status_code >= 500
        root = exc.__cause__ or exc
        code = exc.msg if isinstance(exc, APIError) else "PHOTO_PROCESSING_FAILED"
        logger.warning("photo_asset=%s attempt=%s class=%s status=%s code=%s oss_request_id=%s",
                       asset_id, asset.attempts, type(root).__name__, getattr(root, "status", None),
                       getattr(root, "code", code), getattr(root, "request_id", None))
        delay = min(900, 5 * 2 ** min(asset.attempts - 1, 8))
        claimed.update(state="retry_wait" if recoverable else "blocked", token=None, error_code=code,
                       next_at=timezone.now() + timedelta(seconds=delay), updated_at=timezone.now())
        if recoverable:
            return
    from hiking_routes.publication_jobs import wake_activity
    wake_activity(asset.upload.activity_id)


def collect_unreferenced_photos(limit=100):
    """Only collect v1 derivatives of tombstoned activities, never originals or version files."""
    from hiking_routes.models import RoutePublicationJob, RouteVersionFile
    from hiking_routes.publication_jobs import ACTIVE

    now = timezone.now()
    cutoff = now - timedelta(days=7)
    candidates = HikingPhotoAsset.objects.select_related("upload").filter(
        upload__activity__deleted_at__lt=cutoff, state__in=("ready", "blocked", "retiring"),
        next_at__lte=now,
    ).order_by("next_at")[:limit]
    for asset in candidates:
        media = [(d, name) for d, name in ((asset.display, "display.jpg"), (asset.thumbnail, "thumb.jpg")) if d]
        if any(d["bucket"] != settings.ALIYUN_OSS_BUCKET or not re.fullmatch("[0-9a-f]{64}", d["sha256"])
               or d["final_key"] != _object_key(asset.upload, name, d["sha256"]) for d, name in media):
            logger.warning("Refusing unexpected photo cleanup descriptor asset=%s", asset.pk)
            continue
        keys = [d["final_key"] for d, _ in media]
        with transaction.atomic():
            # A new publication cannot be accepted after the source tombstone.
            row = HikingPhotoAsset.objects.select_for_update().filter(
                pk=asset.pk, state=asset.state, next_at__lte=now, upload__activity__deleted_at__lt=cutoff,
            ).first()
            if not row:
                continue
            waiting = RoutePublicationJob.objects.filter(activity_id=asset.upload.activity_id, state__in=ACTIVE)
            if waiting.exists() or RouteVersionFile.objects.filter(final_key__in=keys).exists():
                HikingPhotoAsset.objects.filter(pk=row.pk).update(next_at=now + timedelta(days=7))
                continue
            HikingPhotoAsset.objects.filter(pk=row.pk).update(state="retiring", next_at=now + timedelta(hours=1))
        try:
            for d, _ in media:
                storage.worker_bucket(d["bucket"]).delete_object(d["final_key"])
        except (oss2.exceptions.OssError, APIError) as exc:
            logger.warning("Photo cleanup retry asset=%s code=%s", asset.pk, getattr(exc, "code", None))
            continue
        HikingPhotoAsset.objects.filter(pk=asset.pk, state="retiring").update(
            state="retired", display=None, thumbnail=None, updated_at=timezone.now(),
        )
