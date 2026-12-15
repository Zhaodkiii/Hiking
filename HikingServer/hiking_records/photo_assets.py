"""Durable, independently retriable public-safe renderings of private photos."""
from datetime import timedelta
from hashlib import sha256
import logging
from uuid import uuid4

import oss2
from django.conf import settings
from django.db import transaction
from django.db.models import F
from django.utils import timezone

from common.exceptions import APIError
from .models import HikingPhotoAsset, HikingUploadSession
from . import storage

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


def _write(upload, filename, data):
    digest = sha256(data).hexdigest()
    key = (f"hiking/{settings.HIKING_OSS_ENV}/media/{upload.owner_id}/"
           f"{upload.file_uuid}/v1/{digest}/{filename}")
    bucket = storage.bucket_for_upload(upload.bucket)
    try:
        bucket.put_object(key, data, headers={
            "Content-Type": "image/jpeg", "x-oss-object-acl": "private", "x-oss-forbid-overwrite": "true",
        })
    except oss2.exceptions.OssError as exc:
        if not storage.already_exists(exc):
            raise
        from hiking_routes.publication_files import _read_verified
        _read_verified(upload.bucket, key, len(data), digest)
    return {"bucket": upload.bucket, "final_key": key, "size": len(data), "sha256": digest}


def _render(asset, claimed):
    from hiking_routes.publication_files import image_derivatives, read_original
    upload = asset.upload
    if not (upload.file_id and not upload.file.is_deleted and not upload.activity.deleted_at
            and upload.owner_id == upload.activity.owner_id == upload.file.user_id
            and upload.purpose == HikingUploadSession.Purpose.PHOTO):
        raise APIError("FILE_NOT_FOUND", status_code=404)
    display, thumb = image_derivatives(read_original(upload))
    for attr, filename, data in (("display", "display.jpg", display), ("thumbnail", "thumb.jpg", thumb)):
        if not getattr(asset, attr):
            descriptor = _write(upload, filename, data)
            if not claimed.update(**{attr: descriptor}):
                return
    claimed.update(state="ready", token=None, error_code="", updated_at=timezone.now())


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
    except Exception as exc:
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
