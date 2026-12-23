"""Database-backed, cancel-safe publication for an approved activity snapshot."""
import logging
from datetime import timedelta
from time import monotonic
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
EXECUTABLE = ("waiting_source", "waiting_media", "building", "retry_wait")
ACTIVE = (*EXECUTABLE, "blocked", "needs_review")


def _enqueue(pk):
    from .tasks import execute_publication
    transaction.on_commit(lambda: execute_publication.apply_async(args=(pk,), retry=False), robust=True)


def wake_activity(activity_id):
    for pk in RoutePublicationJob.objects.filter(
        activity_id=activity_id, state__in=("waiting_source", "waiting_media"),
    ).values_list("pk", flat=True):
        RoutePublicationJob.objects.filter(pk=pk, state__in=("waiting_source", "waiting_media")).update(next_at=timezone.now())
        _enqueue(pk)


def invalidate_activity(activity_id, *, deleted=False, snapshot_id=None):
    """Called while holding the activity lock, before the new revision becomes visible."""
    rows = RoutePublicationJob.objects.filter(activity_id=activity_id, state__in=ACTIVE)
    if snapshot_id is not None and not deleted:
        rows = rows.exclude(snapshot__snapshot_uuid=snapshot_id)
    rows.update(
        state="cancelled" if deleted else "needs_review",
        error_code="ACTIVITY_DELETED" if deleted else "ROUTE_SOURCE_CHANGED",
        token=None, seq=F("seq") + 1, updated_at=timezone.now(),
    )


def _error_data(job):
    if not job.error_code:
        return None
    changed = {
        "ROUTE_DESTINATION_CHANGED": "destination",
        "ROUTE_SOURCE_CHANGED": "activity",
        "SOURCE_CHANGED": "activity",
        "REVISION_CONFLICT": "version",
        "SCOPE_CHANGED": "scope",
        "ROUTE_WITHDRAWN_BY_OPERATOR": "permission",
        "FILE_VERIFICATION_FAILED": "file",
    }.get(job.error_code)
    return {"code": job.error_code, "requires_action": job.state in ("needs_review", "blocked"),
            "request_id": f"{job.uuid}-{job.seq}", "diff": [changed] if changed else []}


def job_data(job):
    # Geometry already lives in the immutable, validated GeoJSON object. Do not
    # duplicate a complete track in a SQL receipt or re-sign media on polling.
    confirmation = job.confirmation.get("input")
    retry = None
    if job.state in EXECUTABLE:
        retry = max(2, int((job.next_at - timezone.now()).total_seconds())) if job.state == "retry_wait" else 3
    return {
        "job_id": str(job.uuid),
        "preview_id": confirmation["snapshot_id"] if confirmation else str(job.preview.uuid),
        "activity_id": str(job.activity.uuid),
        "title": confirmation["title"] if confirmation else job.preview.__dict__["payload"]["title"],
        "seq": job.seq, "state": job.state, "progress": job.progress,
        "result": job.result,
        "error": _error_data(job),
        # A missed scheduling deadline is distinct from an incomplete upload.
        "processing_delayed": (
            job.state in ("waiting_source", "waiting_media", "building")
            and not job.error_code
            and job.progress.get("uploaded", 0) >= job.progress.get("total", 0)
            and job.next_at <= timezone.now() - timedelta(minutes=2)
        ),
        "retry_after_s": retry,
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
    from .models import RouteFileOperation
    _lock_owner(owner)
    digest = fingerprint(key)
    if RouteFileOperation.objects.filter(owner=owner, kind="publish", digest=digest).exists():
        raise APIError("IDEMPOTENCY_CONFLICT", status_code=409)
    keys = RoutePublicationRequest.objects.filter(owner=owner, key_digest=digest)
    if alias := keys.first():
        return _check_alias(alias, preview_uuid)
    if HikingIdempotencyReceipt.objects.filter(
        owner=owner, operation="route.user.publish", key_digest=digest,
    ).exists():
        raise APIError("IDEMPOTENCY_CONFLICT", status_code=409)

    candidate = get_object_or_404(
        UserRoutePreview.objects.values("source_revision__activity_id"), owner=owner, uuid=preview_uuid,
    )
    if not candidate["source_revision__activity_id"]:
        raise APIError("INVALID_ROUTE_SOURCE", status_code=400)
    activity = HikingActivity.objects.select_for_update().get(pk=candidate["source_revision__activity_id"])
    preview = get_object_or_404(UserRoutePreview.objects.select_for_update(), owner=owner, uuid=preview_uuid)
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
        uploads = _ensure_assets(preview)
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
        raise APIError("ALREADY_PUBLISHED", status_code=409, details={"result": job.result})
    if job.state != "cancelled":
        _transition(jobs.filter(pk=job.pk), "cancelled")
        job.refresh_from_db()
    return job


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
    result = pub._store_publication(job.owner, job.preview.uuid, None, None, package, accepted=job.preview)
    _transition(RoutePublicationJob.objects.filter(pk=job.pk), "published", result=result)


def _ensure_assets(preview):
    uploads = pub.photo_uploads(preview)
    missing = [item for item in uploads.values() if not hasattr(item, "photo_asset")]
    for item in missing:
        schedule_photo(item)
    # A concurrent upload completion can win get_or_create. Refresh the cached
    # reverse OneToOne in that case too, without fetching any image bytes.
    return pub.photo_uploads(preview) if missing else uploads


def _build(job, claimed):
    if not job.preview_id:
        from .snapshot_publication import resolve_snapshot
        if not resolve_snapshot(job, claimed):
            return
    preview = job.preview
    pub._validate_preview(preview, preview.destination, accepted=True)
    if pub.scope_hash(preview) != job.scope_hash:
        raise APIError("SCOPE_CHANGED", status_code=409)
    uploads = _ensure_assets(preview)
    progress = _progress(preview, uploads)
    number = 1
    if preview.expected_version_uuid:
        _, number = pub._check_update(job.owner, preview.route_uuid, preview.expected_version_uuid,
                                     preview.destination, status=preview.__dict__["payload"].get("expected_status"))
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
    if not claimed.update(progress=progress, seq=F("seq") + 1, updated_at=timezone.now()):
        return
    package = pub._prepare_assets(preview, number, uploads)
    _finish(job, package)


def process_job(pk):
    started = monotonic()
    now, token = timezone.now(), uuid4()
    rows = RoutePublicationJob.objects.filter(pk=pk)
    if not _transition(rows.filter(state__in=EXECUTABLE, next_at__lte=now), "building",
                       token=token, next_at=now + timedelta(minutes=5)):
        return
    claimed = rows.filter(token=token, state="building")
    job = claimed.select_related("owner", "snapshot__revision", "preview__source_revision__activity", "preview__destination").first()
    if job is None:
        return
    try:
        _build(job, claimed)
    except Exception as exc:  # noqa: BLE001 - persist a redacted retry outcome at the worker boundary
        code = exc.msg if isinstance(exc, APIError) else "PUBLICATION_FAILED"
        if isinstance(exc, Http404) or isinstance(exc, APIError) and exc.status_code < 500 and exc.status_code not in (408, 429):
            _transition(claimed, "needs_review", error_code=code)
        else:
            delay = min(900, 5 * 2 ** min(job.attempts, 8))
            _transition(claimed, "retry_wait", error_code=code, attempts=F("attempts") + 1,
                        next_at=timezone.now() + timedelta(seconds=delay))
        root = exc.__cause__ or exc
        logger.warning("publication=%s code=%s exception=%s status=%s oss_code=%s oss_request_id=%s",
                       job.uuid, code, type(root).__name__, getattr(root, "status", None),
                       getattr(root, "code", None), getattr(root, "request_id", None))
    finally:
        current = rows.values("seq", "state", "attempts", "error_code").first()
        if current:
            logger.info("publication=%s request_id=%s-%s snapshot=%s seq=%s stage=%s retries=%s elapsed_ms=%s error=%s",
                        job.uuid, job.uuid, current["seq"], job.snapshot.snapshot_uuid if job.snapshot_id else
                        job.preview.source_revision.snapshot_uuid, current["seq"], current["state"],
                        current["attempts"], round((monotonic() - started) * 1000), current["error_code"])
