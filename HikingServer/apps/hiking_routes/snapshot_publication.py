"""Confirmation of a fixed activity snapshot, including files still in flight."""
import hashlib
import hmac
import unicodedata
from decimal import ROUND_HALF_UP, Decimal

from django.db import transaction
from django.shortcuts import get_object_or_404
from django.utils import timezone
from rest_framework import serializers

from common.exceptions import APIError
from hiking_records.activity_services import _lock_owner
from hiking_records.models import (
    HikingActivity,
    HikingIdempotencyReceipt,
    PendingActivitySnapshot,
)

from . import publication as pub
from . import publication_jobs as jobs
from .geo_store import PreparedRouteGeometry
from .models import RoutePublicationJob, RoutePublicationRequest
from .publication_inputs import PublicationSourceInput
from .services import fingerprint, visible_destinations


class SnapshotPublicationInput(PublicationSourceInput):
    activity_id = serializers.UUIDField()
    snapshot_id = serializers.UUIDField()
    destination_revision = serializers.IntegerField(min_value=0, required=False)
    scope_schema = serializers.ChoiceField(choices=[1])
    scope_hash = serializers.RegexField(r"^[a-f0-9]{64}$")
    trim_start_m = serializers.IntegerField(min_value=0, max_value=1_000_000, default=0)
    trim_end_m = serializers.IntegerField(min_value=0, max_value=1_000_000, default=0)
    route_id = serializers.UUIDField(required=False)
    expected_version_id = serializers.UUIDField(required=False)

    def validate(self, attrs):
        if ("route_id" in attrs) != ("expected_version_id" in attrs):
            raise serializers.ValidationError("EXPECTED_VERSION_REQUIRED")
        if set(self.initial_data) - self.fields.keys() or attrs["ascent_m"] is not None:
            raise serializers.ValidationError("INVALID_PUBLICATION_INPUT")
        return attrs


def _microdegrees(value):
    return int((Decimal(str(value)) * 1_000_000).to_integral_value(rounding=ROUND_HALF_UP))


def confirmation_hash(values, manifest, payload):
    """Length-prefixed NFC prevents delimiter ambiguity across Swift and Python."""
    fields = [1, values["activity_id"], values["snapshot_id"], manifest["track"]["sha256"]]
    fields.extend(values.get(k) for k in (
        "destination_id", "destination_revision", "title", "description", "difficulty",
        "route_type", "coverage", "estimated_duration_s", "trim_start_m", "trim_end_m",
        "route_id", "expected_version_id",
    ))
    fields.append(len(payload["waypoints"]))
    for item in sorted(payload["waypoints"], key=lambda row: row["id"].lower()):
        fields.extend((item["id"].lower(), item["name"], item.get("description") or "",
                       _microdegrees(item["lat"]), _microdegrees(item["lon"])))
    hashes = {item["attachment_id"].lower(): item["sha256"] for item in manifest["attachments"]}
    fields.append(len(payload["photos"]))
    for item in sorted(payload["photos"], key=lambda row: row["id"].lower()):
        uid = item["id"].lower()
        fields.extend((uid, (item.get("waypoint_id") or "").lower(), hashes[uid]))
    if approved := values.get("confirmed_unlocated_photo_ids"):
        fields.extend(("unlocated", len(approved), *sorted(str(uid).lower() for uid in approved)))
    result = hashlib.sha256()
    for item in fields:
        data = unicodedata.normalize("NFC", str(item) if item is not None else "").encode()
        result.update(str(len(data)).encode() + b":" + data)
    return result.hexdigest()


@transaction.atomic
def accept_snapshot(owner, values, key):
    from .models import RouteFileOperation
    _lock_owner(owner)
    digest = fingerprint(key)
    if RouteFileOperation.objects.filter(owner=owner, kind="publish", digest=digest).exists():
        raise APIError("IDEMPOTENCY_CONFLICT", status_code=409)
    body = {k: str(v) if k.endswith("_id") else v for k, v in values.items()}
    if not body.get("confirmed_unlocated_photo_ids"):
        body.pop("confirmed_unlocated_photo_ids", None)
    request_hash = fingerprint(body)
    alias = RoutePublicationRequest.objects.filter(owner=owner, key_digest=digest).first()
    if alias:
        job = jobs._check_alias(alias, values["snapshot_id"])
        if job.confirmation.get("request_hash") != request_hash:
            raise APIError("IDEMPOTENCY_CONFLICT", status_code=409)
        return job
    if HikingIdempotencyReceipt.objects.filter(owner=owner, operation="route.user.publish", key_digest=digest).exists():
        raise APIError("IDEMPOTENCY_CONFLICT", status_code=409)
    activity = get_object_or_404(HikingActivity.objects.select_for_update(), owner=owner,
                                 uuid=values["activity_id"], deleted_at__isnull=True)
    snapshot = PendingActivitySnapshot.objects.filter(
        activity=activity, owner=owner, snapshot_uuid=values["snapshot_id"],
    ).first()
    if not snapshot:
        raise APIError("SNAPSHOT_NOT_FOUND", status_code=404)
    if not snapshot.manifest.get("track") or snapshot.manifest["revision"]["status"] != "finished":
        raise APIError("FINISHED_TRACK_REQUIRED", status_code=422)
    pub.validate_photo_confirmation(snapshot.manifest, values)
    previous = RoutePublicationJob.objects.filter(owner=owner, activity=activity)
    for job in previous.filter(snapshot=snapshot).exclude(state__in=["needs_review", "cancelled"]):
        if job.confirmation.get("request_hash") == request_hash:
            RoutePublicationRequest.objects.create(owner=owner, key_digest=digest, job=job,
                                                   preview_uuid=snapshot.snapshot_uuid)
            return job
    if snapshot.state in ("blocked", "conflict") or activity.sync_revision != (
        snapshot.revision.revision if snapshot.revision_id else snapshot.base_revision
    ):
        raise APIError("ROUTE_SOURCE_CHANGED", status_code=409)
    destination = get_object_or_404(visible_destinations(), uuid=values["destination_id"])
    if values.get("destination_revision", destination.revision) != destination.revision:
        raise APIError("ROUTE_DESTINATION_CHANGED", status_code=409)
    expected_status = None
    if values.get("route_id"):
        route, _ = pub._check_update(owner, values["route_id"], values["expected_version_id"], destination)
        expected_status = route.status
    elif previous.filter(state="published").exists():
        raise APIError("ROUTE_ALREADY_PUBLISHED", status_code=409)
    if previous.filter(state__in=(*jobs.EXECUTABLE, "blocked")).exists():
        raise APIError("PUBLICATION_IN_PROGRESS", status_code=409)
    jobs._transition(previous.filter(state="needs_review"), "cancelled")
    job = RoutePublicationJob.objects.create(
        owner=owner, activity=activity, snapshot=snapshot, state="waiting_source",
        scope_hash=values["scope_hash"], next_at=timezone.now(),
        confirmation={"input": body, "destination_revision": destination.revision,
                      "expected_status": expected_status, "request_hash": request_hash},
        progress=source_progress(snapshot),
    )
    RoutePublicationRequest.objects.create(owner=owner, key_digest=digest, job=job, preview_uuid=snapshot.snapshot_uuid)
    jobs._enqueue(job.pk)
    return job


def source_progress(snapshot):
    # Before scope validation only private upload totals are authoritative.
    return {"uploaded": snapshot.ready_count, "total": snapshot.total_count,
            "public_photos": 0, "public_waypoints": 0, "ready_public_photos": 0}


def resolve_snapshot(job, claimed):
    from datetime import timedelta
    from uuid import UUID

    snapshot = job.snapshot
    values = {k: UUID(v) if k.endswith("_id") else v for k, v in job.confirmation["input"].items()}
    if snapshot.state != "ready":
        destination = visible_destinations().filter(uuid=values["destination_id"]).first()
        if not destination or destination.revision != job.confirmation["destination_revision"]:
            raise APIError("ROUTE_DESTINATION_CHANGED", status_code=409)
        if values.get("route_id"):
            pub._check_update(job.owner, values["route_id"], values["expected_version_id"], destination,
                              status=job.confirmation["expected_status"])
    if snapshot.state == "blocked" and snapshot.error_code == "FILE_VERIFICATION_FAILED":
        # The same immutable upload can be repaired without changing the approved scope.
        jobs._transition(claimed, "waiting_source", progress=source_progress(snapshot),
                         error_code=snapshot.error_code, next_at=timezone.now() + timedelta(seconds=30))
        return False
    if snapshot.state in ("conflict", "blocked"):
        raise APIError(snapshot.error_code or "ROUTE_SOURCE_CHANGED", status_code=409)
    if snapshot.state != "ready" or not snapshot.revision_id:
        jobs._transition(claimed, "waiting_source", progress=source_progress(snapshot),
                         next_at=timezone.now() + timedelta(seconds=15))
        if PendingActivitySnapshot.objects.filter(pk=snapshot.pk, state="ready").exists():
            jobs.wake_activity(job.activity_id)
        return False
    values["source_revision"] = snapshot.revision.revision
    # Track IO happens before taking any lock. A cancelled worker must not leave
    # a publishable orphan preview in the owner's library.
    fields = pub.preview_fields(job.owner, values)
    if fields["destination_revision"] != job.confirmation["destination_revision"]:
        raise APIError("ROUTE_DESTINATION_CHANGED", status_code=409)
    if fields["payload"]["expected_status"] != job.confirmation["expected_status"]:
        raise APIError("REVISION_CONFLICT", status_code=409)
    if not hmac.compare_digest(job.scope_hash, confirmation_hash(values, snapshot.manifest, fields["payload"])):
        raise APIError("SCOPE_CHANGED", status_code=409)
    fields["payload"]["geometry"] = PreparedRouteGeometry.prepare(fields["payload"]["geometry"])
    with transaction.atomic():
        if not claimed.select_for_update().first():
            return False
        preview = pub.UserRoutePreview.objects.create(**fields)
        preview = pub.UserRoutePreview.objects.select_related("source_revision__activity", "destination").get(pk=preview.pk)
        job.preview = preview
        job.scope_hash = pub.scope_hash(preview)
        claimed.update(preview=preview, scope_hash=job.scope_hash)
    return True
