from datetime import timedelta
import uuid

from django.conf import settings
from django.db import transaction
from django.db.models import Q
from django.shortcuts import get_object_or_404
from django.utils import timezone

from common.exceptions import APIError
from file_manager.models import ManagedFile
from .models import HikingActivity, HikingUploadSession
from .serializers import PHOTO_EXTENSIONS
from .photo_assets import schedule_photo
from .storage import remove_staging, verify_and_promote


def _file_keys(owner, activity, purpose, mime_type, upload_id, file_id, client_file_uuid):
    prefix = f"hiking/{settings.HIKING_OSS_ENV}"
    root = f"{prefix}/private/activities/{activity.uuid}"
    staging = f"{prefix}/uploads/{owner.pk}/{upload_id}/{file_id}/source"
    if purpose == HikingUploadSession.Purpose.TRACK:
        return staging, f"{root}/snapshots/{client_file_uuid}/track.json.gz"
    return staging, f"{root}/photos/{file_id}/original.{PHOTO_EXTENSIONS[mime_type]}"


@transaction.atomic
def open_upload(owner, activity_id, **manifest):
    activity, _ = HikingActivity.objects.select_for_update().get_or_create(
        uuid=activity_id, defaults={"owner": owner},
    )
    if activity.owner_id != owner.pk or activity.deleted_at is not None:
        raise APIError("ACTIVITY_NOT_FOUND", status_code=404)

    upload_id, file_id = uuid.uuid4(), uuid.uuid4()
    staging_key, final_key = _file_keys(
        owner, activity, manifest["purpose"], manifest["mime_type"], upload_id, file_id,
        manifest["client_file_uuid"],
    )
    upload, created = HikingUploadSession.objects.get_or_create(
        owner=owner,
        client_file_uuid=manifest.pop("client_file_uuid"),
        defaults={
            **manifest, "activity": activity, "uuid": upload_id, "file_uuid": file_id,
            "bucket": settings.ALIYUN_OSS_BUCKET, "staging_key": staging_key, "final_key": final_key,
        },
    )
    if upload.activity_id != activity.pk or any(getattr(upload, k) != v for k, v in manifest.items()):
        raise APIError("UPLOAD_IDEMPOTENCY_CONFLICT", status_code=409)
    return upload, created


def lookup_upload(owner, upload_id):
    return get_object_or_404(
        HikingUploadSession.objects.select_related("activity", "file"),
        uuid=upload_id, owner=owner, activity__owner=owner, activity__deleted_at__isnull=True,
    )


def ready_activity_files(owner, activity_id):
    activity = get_object_or_404(HikingActivity, uuid=activity_id, owner=owner, deleted_at__isnull=True)
    return activity.uploads.filter(owner=owner, file__is_deleted=False).select_related("file")


def ensure_file_visible(upload):
    if upload.file_id and upload.file.is_deleted:
        raise APIError("FILE_NOT_FOUND", status_code=404)


def complete_upload(owner, upload_id):
    upload = lookup_upload(owner, upload_id)
    ensure_file_visible(upload)
    if upload.file_id:
        schedule_photo(upload)
        return upload

    # Keep the database lock short. A separate lease serializes the OSS operations.
    token = uuid.uuid4()
    now = timezone.now()
    pending = HikingUploadSession.objects.filter(pk=upload.pk, file__isnull=True)
    claimed = pending.filter(
        Q(verification_expires_at__isnull=True) | Q(verification_expires_at__lte=now)
    ).update(verification_token=token, verification_expires_at=now + timedelta(minutes=5))
    if not claimed:
        current = lookup_upload(owner, upload_id)
        ensure_file_visible(current)
        if current.file_id:
            return current
        raise APIError("UPLOAD_VERIFICATION_IN_PROGRESS", status_code=409)

    try:
        metadata = verify_and_promote(upload) or {}
        with transaction.atomic():
            activity = HikingActivity.objects.select_for_update().get(pk=upload.activity_id)
            if activity.deleted_at is not None:
                raise APIError("ACTIVITY_NOT_FOUND", status_code=404)
            current = HikingUploadSession.objects.select_for_update().get(pk=upload.pk)
            if current.verification_token != token:
                raise APIError("UPLOAD_VERIFICATION_IN_PROGRESS", status_code=409)
            file_name = upload.final_key.rsplit("/", 1)[-1]
            current.file = ManagedFile.objects.create(
                user=owner, file_uuid=upload.file_uuid, original_name=file_name,
                file_ext=file_name.rsplit(".", 1)[-1], mime_type=upload.mime_type,
                file_size=upload.size_bytes, object_key=upload.final_key,
                storage_type="hiking_oss",
            )
            current.ready_at = timezone.now()
            current.processed_metadata = metadata
            current.verification_token = None
            current.verification_expires_at = None
            current.save(update_fields=[
                "file", "ready_at", "processed_metadata", "verification_token", "verification_expires_at",
            ])
            schedule_photo(current)
        remove_staging(upload)
        return current
    finally:
        HikingUploadSession.objects.filter(pk=upload.pk, verification_token=token).update(
            verification_token=None, verification_expires_at=None,
        )
