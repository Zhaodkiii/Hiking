"""Database-backed, cancel-safe publication for an approved activity snapshot."""
from datetime import timedelta
import logging
from uuid import uuid4

from django.db import transaction
from django.db.models import F
from django.http import Http404
from django.shortcuts import get_object_or_404
from django.utils import timezone

from common.exceptions import APIError
from hiking_records.activity_services import _lock_owner
from hiking_records.models import HikingActivity, HikingIdempotencyReceipt
from hiking_records.photo_assets import schedule_photo
from . import publication as pub
from .models import RoutePublicationJob, RoutePublicationRequest, UserRoutePreview
from .services import fingerprint, lock_catalog

logger = logging.getLogger(__name__)
EXECUTABLE = ("waiting_media", "building", "retry_wait")
ACTIVE = (*EXECUTABLE, "blocked", "needs_review")


def _enqueue(pk):
    from .tasks import execute_publication
    transaction.on_commit(lambda: execute_publication.apply_async(args=(pk,), retry=False), robust=True)


def wake_activity(activity_id):
    for pk in RoutePublicationJob.objects.filter(
        activity_id=activity_id, state="waiting_media",
    ).values_list("pk", flat=True):
        RoutePublicationJob.objects.filter(pk=pk, state="waiting_media").update(next_at=timezone.now())
        _enqueue(pk)


def invalidate_activity(activity_id, *, deleted=False):
    """Called while holding the activity lock, before the new revision becomes visible."""
    RoutePublicationJob.objects.filter(activity_id=activity_id, state__in=ACTIVE).update(
        state="cancelled" if deleted else "needs_review",
        error_code="ACTIVITY_DELETED" if deleted else "ROUTE_SOURCE_CHANGED",
        token=None, seq=F("seq") + 1, updated_at=timezone.now(),
    )


def job_data(job):
    return {
        "job_id": str(job.uuid), "preview_id": str(job.preview.uuid),
        "activity_id": str(job.activity.uuid), "title": job.preview.__dict__["payload"]["title"],
        "seq": job.seq, "state": job.state, "progress": job.progress,
        "result": job.result, "error": {"code": job.error_code} if job.error_code else None,
        "retry_after_s": 3 if job.state in EXECUTABLE else 0,
    }


def _progress(preview, uploads):
    payload = preview.__dict__["payload"]
    photos = payload["photos"]
    total = len(preview.source_revision.manifest.get("attachments", []))
    ready = sum(getattr(getattr(uploads[item["source_file_id"]], "photo_asset", None), "state", "") == "ready"
                for item in photos)
    return {"uploaded": total, "total": total, "public_photos": len(photos),
            "public_waypoints": len(payload["waypoints"]), "ready_public_photos": ready}


def _check_alias(alias, preview_uuid=None):
    if not alias.job_id:
        raise APIError("PUBLICATION_CANCELLED", status_code=409)
    if preview_uuid and alias.preview_uuid != preview_uuid:
        raise APIError("IDEMPOTENCY_CONFLICT", status_code=409)
    return alias.job


def by_key(owner, key):
    return _check_alias(get_object_or_404(
        RoutePublicationRequest.objects.select_related("job__activity", "job__preview"),
        owner=owner, key_digest=fingerprint(key),
    ))


@transaction.atomic
def accept(owner, preview_uuid, key):
    _lock_owner(owner)
    digest = fingerprint(key)
    keys = RoutePublicationRequest.objects.filter(owner=owner, key_digest=digest)
    if alias := keys.first():
        return _check_alias(alias, preview_uuid)
    if HikingIdempotencyReceipt.objects.filter(
        owner=owner, operation="route.user.publish", key_digest=digest,
    ).exists():
        raise APIError("IDEMPOTENCY_CONFLICT", status_code=409)

    preview = get_object_or_404(UserRoutePreview.objects.select_for_update(), owner=owner, uuid=preview_uuid)
    if not preview.source_revision_id:
        raise APIError("INVALID_ROUTE_SOURCE", status_code=400)
    activity = HikingActivity.objects.select_for_update().get(pk=preview.source_revision.activity_id)
    preview.source_revision.activity = activity
    scope = pub.scope_hash(preview)
    jobs = RoutePublicationJob.objects.filter(owner=owner, activity=activity)
    job = jobs.filter(scope_hash=scope).exclude(state__in=("needs_review", "cancelled")).first()
    if not job:
        pub._validate_preview(preview, preview.destination)
        if preview.expected_version_uuid:
            pub._check_update(owner, preview.route_uuid, preview.expected_version_uuid, preview.destination,
                              status=preview.__dict__["payload"].get("expected_status"))
        elif jobs.filter(state="published").exists():
            raise APIError("ROUTE_ALREADY_PUBLISHED", status_code=409)
        if jobs.filter(state__in=(*EXECUTABLE, "blocked")).exists():
            raise APIError("PUBLICATION_IN_PROGRESS", status_code=409)
        jobs.filter(state="needs_review").update(
            state="cancelled", token=None, seq=F("seq") + 1, updated_at=timezone.now(),
        )
        uploads = pub.photo_uploads(preview)
        for upload in uploads.values():
            if not hasattr(upload, "photo_asset"):
                schedule_photo(upload)
        job = RoutePublicationJob.objects.create(
            owner=owner, activity=activity, preview=preview, scope_hash=scope,
            next_at=timezone.now(), progress=_progress(preview, uploads),
        )
        _enqueue(job.pk)
    RoutePublicationRequest.objects.create(owner=owner, key_digest=digest, job=job, preview_uuid=preview_uuid)
    return job


@transaction.atomic
def cancel(owner, *, job_id=None, key=None):
    _lock_owner(owner)
    jobs = RoutePublicationJob.objects.select_for_update().filter(owner=owner)
    if key is not None:
        alias, _ = RoutePublicationRequest.objects.get_or_create(owner=owner, key_digest=fingerprint(key))
        if not alias.job_id:
            return
        job = jobs.get(pk=alias.job_id)
    else:
        job = get_object_or_404(jobs, uuid=job_id)
    if job.state == "published":
        raise APIError("ALREADY_PUBLISHED", status_code=409)
    if job.state != "cancelled":
        _transition(jobs.filter(pk=job.pk), "cancelled")


def _transition(rows, state, **fields):
    fields.setdefault("error_code", "")
    fields.setdefault("token", None)
    fields.setdefault("next_at", timezone.now())
    return rows.update(state=state, seq=F("seq") + 1, updated_at=timezone.now(), **fields)


@transaction.atomic
def _finish(job, package):
    # Lock the same objects in the same order as the writer; all OSS work is done.
    lock_catalog()
    activity = HikingActivity.objects.select_for_update().get(pk=job.activity_id)
    current = RoutePublicationJob.objects.select_for_update().filter(
        pk=job.pk, state="building", token=job.token,
    ).first()
    if current is None:
        return
    if activity.deleted_at is not None:
        invalidate_activity(activity.pk, deleted=True)
        return
    job.preview.source_revision.activity = activity
    pub._check_source(job.preview.source_revision)
    uploads = pub.photo_uploads(job.preview)
    if any(upload.photo_asset.state != "ready" for upload in uploads.values()):
        raise APIError("PHOTO_NOT_READY", status_code=409)
    result = pub._store_publication(job.owner, job.preview.uuid, None, None, package, accepted=True)
    _transition(RoutePublicationJob.objects.filter(pk=job.pk), "published", result=result)


def _build(job, claimed):
    preview = job.preview
    pub._validate_preview(preview, preview.destination, accepted=True)
    if pub.scope_hash(preview) != job.scope_hash:
        raise APIError("SCOPE_CHANGED", status_code=409)
    uploads = pub.photo_uploads(preview)
    progress = _progress(preview, uploads)
    if any(upload.photo_asset.state == "blocked" for upload in uploads.values()):
        _transition(claimed, "blocked", error_code="PHOTO_PROCESSING_FAILED", progress=progress)
        return
    if progress["ready_public_photos"] != progress["public_photos"]:
        _transition(claimed, "waiting_media", progress=progress,
                    next_at=timezone.now() + timedelta(seconds=15))
        # Close the race with the last photo finishing while the job was claimed.
        if all(item.photo_asset.state == "ready" for item in pub.photo_uploads(preview).values()):
            wake_activity(job.activity_id)
        return
    claimed.update(progress=progress, seq=F("seq") + 1)
    number = 1
    if preview.expected_version_uuid:
        _, number = pub._check_update(job.owner, preview.route_uuid, preview.expected_version_uuid,
                                     preview.destination, status=preview.payload.get("expected_status"))
    package = pub._prepare_assets(preview, number, uploads)
    _finish(job, package)


def process_job(pk):
    now, token = timezone.now(), uuid4()
    rows = RoutePublicationJob.objects.filter(pk=pk)
    if not _transition(rows.filter(state__in=EXECUTABLE, next_at__lte=now), "building",
                       token=token, next_at=now + timedelta(minutes=5)):
        return
    claimed = rows.filter(token=token, state="building")
    job = claimed.select_related("owner", "preview__source_revision__activity", "preview__destination").first()
    if job is None:
        return
    try:
        _build(job, claimed)
    except Exception as exc:
        code = exc.msg if isinstance(exc, APIError) else "PUBLICATION_FAILED"
        if isinstance(exc, Http404) or isinstance(exc, APIError) and exc.status_code < 500:
            _transition(claimed, "needs_review", error_code=code)
        else:
            delay = min(900, 5 * 2 ** min(job.attempts, 8))
            _transition(claimed, "retry_wait", error_code=code, attempts=F("attempts") + 1,
                        next_at=timezone.now() + timedelta(seconds=delay))
        root = exc.__cause__ or exc
        logger.warning("publication=%s seq=%s code=%s exception=%s status=%s oss_code=%s oss_request_id=%s",
                       job.uuid, job.seq, code, type(root).__name__, getattr(root, "status", None),
                       getattr(root, "code", None), getattr(root, "request_id", None))
