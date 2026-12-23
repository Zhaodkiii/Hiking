import uuid

from django.conf import settings
from django.db import transaction
from django.shortcuts import get_object_or_404
from django.utils import timezone

from common.exceptions import APIError
from file_manager.models import ManagedFile

from .models import HikingActivity, HikingUploadSession
from .storage import original_key


@transaction.atomic
def open_upload(owner, activity_id, **manifest):
    activity, _ = HikingActivity.objects.select_for_update().get_or_create(
        uuid=activity_id, defaults={"owner": owner},
    )
    if activity.owner_id != owner.pk or activity.deleted_at is not None:
        raise APIError("ACTIVITY_NOT_FOUND", status_code=404)

    upload_id, file_id = uuid.uuid4(), uuid.uuid4()
    final_key = original_key(activity.uuid, manifest["purpose"], manifest["mime_type"],
                             file_id, manifest["client_file_uuid"])
    upload, created = HikingUploadSession.objects.get_or_create(
        owner=owner,
        client_file_uuid=manifest.pop("client_file_uuid"),
        defaults={
            **manifest, "activity": activity, "uuid": upload_id, "file_uuid": file_id,
            "bucket": settings.ALIYUN_OSS_BUCKET, "final_key": final_key,
        },
    )
    if upload.activity_id != activity.pk or any(getattr(upload, k) != v for k, v in manifest.items()):
        raise APIError("UPLOAD_IDEMPOTENCY_CONFLICT", status_code=409)
    return upload, created


def ensure_file_visible(upload):
    if upload.file_id and (upload.file.is_deleted or upload.file.user_id != upload.owner_id):
        raise APIError("FILE_NOT_FOUND", status_code=404)


@transaction.atomic
def complete_upload(owner, upload_id):
    """Record a client's successful PUT. File metadata is client supplied.

    The signed, immutable object path and its MD5 were bound at allocation.
    This acknowledgement confers no rights to another user's object.
    """
    upload = get_object_or_404(
        HikingUploadSession.objects.select_for_update().select_related("activity"),
        uuid=upload_id, owner=owner, activity__owner=owner, activity__deleted_at__isnull=True,
    )
    ensure_file_visible(upload)
    if upload.file_id:
        return upload
    name = upload.final_key.rsplit("/", 1)[-1]
    upload.file = ManagedFile.objects.create(
        user=owner, file_uuid=upload.file_uuid, original_name=name,
        file_ext=name.rsplit(".", 1)[-1], mime_type=upload.mime_type,
        file_size=upload.size_bytes, object_key=upload.final_key,
        storage_type="hiking_oss", is_public=False,
    )
    upload.ready_at = timezone.now()
    upload.save(update_fields=["file", "ready_at"])
    return upload
