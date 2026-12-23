import uuid
from datetime import timedelta

from django.conf import settings
from django.db import transaction
from django.db.models import Q
from django.shortcuts import get_object_or_404
from django.utils import timezone

from common.exceptions import APIError
from file_manager.models import ManagedFile

from .models import HikingActivity, HikingUploadSession
from .storage import original_key, verify_upload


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


def lookup_upload(owner, upload_id):
    return get_object_or_404(
        HikingUploadSession.objects.select_related("activity", "file"),
        uuid=upload_id, owner=owner, activity__owner=owner, activity__deleted_at__isnull=True,
    )


def ensure_file_visible(upload):
    if upload.file_id and (upload.file.is_deleted or upload.file.user_id != upload.owner_id):
        raise APIError("FILE_NOT_FOUND", status_code=404)


def complete_upload(owner, upload_id):
    upload = lookup_upload(owner, upload_id)
    ensure_file_visible(upload)
    if upload.file_id:
        return upload

    # Keep the database lock short. A separate lease serializes the OSS operations.
    token = uuid.uuid4()
    now = timezone.now()
    pending = HikingUploadSession.objects.filter(pk=upload.pk, file__isnull=True, final_key=upload.final_key)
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
        metadata = verify_upload(upload) or {}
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
            current.verification_error = ""
            current.verification_due = None
            current.processed_metadata = metadata
            current.verification_token = None
            current.verification_expires_at = None
            current.save(update_fields=[
                "file", "ready_at", "processed_metadata", "verification_token", "verification_expires_at",
                "verification_error", "verification_due",
            ])
            from .pending_snapshots import notify_file
            notify_file(current)
        return current
    except APIError as exc:
        if exc.status_code == 422:
            pending.filter(verification_token=token).update(verification_error=exc.msg, verification_due=None)
        raise
    finally:
        HikingUploadSession.objects.filter(pk=upload.pk, verification_token=token).update(
            verification_token=None, verification_expires_at=None,
        )


@transaction.atomic
def request_verification(owner, upload_id):
    """Idempotent acceptance only. Network I/O runs on a worker after commit."""
    from .tasks import verify_activity_file
    upload = get_object_or_404(
        HikingUploadSession.objects.select_for_update(),
        owner=owner, uuid=upload_id, activity__owner=owner, activity__deleted_at__isnull=True,
    )
    ensure_file_visible(upload)
    if upload.file_id:
        return upload
    now = timezone.now()
    if upload.verification_due or (upload.verification_expires_at and upload.verification_expires_at > now):
        return upload
    upload.verification_due = now
    upload.verification_error = ""
    upload.save(update_fields=["verification_due", "verification_error"])
    transaction.on_commit(lambda: verify_activity_file.apply_async(args=(upload.pk,), retry=False), robust=True)
    return upload


def verify_pending(pk):
    """Recover unacknowledged work via the same lease as pending snapshot reconciliation."""
    from django.http import Http404
    now = timezone.now()
    due = HikingUploadSession.objects.filter(pk=pk, file__isnull=True, verification_due__lte=now)
    lease = now + timedelta(minutes=5)
    if not due.update(verification_due=lease):
        return
    claimed = HikingUploadSession.objects.filter(pk=pk, file__isnull=True, verification_due=lease)
    upload = claimed.select_related("owner").first()
    if not upload:
        return
    try:
        if not upload.owner.is_active:
            raise Http404
        complete_upload(upload.owner, upload.uuid)
    except Http404:
        claimed.update(verification_due=None)
    except APIError as exc:
        if exc.status_code >= 500 or exc.msg == "UPLOAD_VERIFICATION_IN_PROGRESS":
            claimed.update(verification_due=timezone.now() + timedelta(seconds=15))
        elif exc.msg == "OBJECT_NOT_UPLOADED":
            claimed.update(verification_due=None)
        else:
            claimed.update(verification_due=None, verification_error=exc.msg)
    except Exception as exc:
        import logging
        logging.getLogger(__name__).warning("Activity verification failed pk=%s class=%s", pk, type(exc).__name__)
        claimed.update(verification_due=timezone.now() + timedelta(seconds=30))


@transaction.atomic
def renew_upload(owner, upload_id):
    # A rejected object cannot be replaced using its write-once grant.
    upload = get_object_or_404(
        HikingUploadSession.objects.select_for_update(),
        owner=owner, uuid=upload_id, activity__owner=owner, activity__deleted_at__isnull=True,
    )
    if (not upload.file_id and upload.verification_error and not upload.verification_due
            and (not upload.verification_expires_at or upload.verification_expires_at <= timezone.now())):
        upload.generation = uuid.uuid4()
        upload.final_key = original_key(upload.activity.uuid, upload.purpose, upload.mime_type, upload.file_uuid,
                                        upload.client_file_uuid, upload.generation)
        upload.verification_error = ""
        upload.save(update_fields=["generation", "final_key", "verification_error"])
    return upload
