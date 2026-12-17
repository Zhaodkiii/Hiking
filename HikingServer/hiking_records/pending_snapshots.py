"""Register a complete, immutable inventory before the phone has sent every photograph."""
from datetime import timedelta
from uuid import UUID, uuid4

from django.db import transaction
from django.db.models import Q
from django.shortcuts import get_object_or_404
from django.utils import timezone
from rest_framework import serializers

from common.exceptions import APIError

from . import activity_services as activity
from .activity_serializers import PendingWaypoint, RevisionRequest, revision_field
from .models import (
    HikingUploadSession,
    PendingActivitySnapshot,
)
from .serializers import PHOTO_EXTENSIONS
from .services import complete_upload

PHOTO = HikingUploadSession.Purpose.PHOTO
TRACK = HikingUploadSession.Purpose.TRACK
IDENTITY = ("client_file_uuid", "size_bytes", "sha256", "mime_type")


class FileExpectation(serializers.Serializer):
    file_id = serializers.UUIDField(required=False, allow_null=True)
    client_file_uuid = serializers.UUIDField(required=False, allow_null=True)
    sha256 = serializers.RegexField(r"\A[0-9a-f]{64}\Z", required=False, allow_null=True)
    size_bytes = serializers.IntegerField(min_value=1, max_value=50 * 1024 * 1024, required=False, allow_null=True)
    mime_type = serializers.CharField(max_length=80, required=False, allow_null=True)

    def validate(self, attrs):
        if not attrs.get("file_id") and not all(attrs.get(k) for k in IDENTITY):
            raise serializers.ValidationError("FILE_MANIFEST_REQUIRED")
        return attrs


class PendingAttachment(FileExpectation):
    attachment_id = serializers.UUIDField()
    object_revision = revision_field(default=0)
    role = serializers.ChoiceField(choices=("activity_photo", "waypoint_photo", "review_photo"))
    waypoint_id = serializers.UUIDField(required=False, allow_null=True)
    sort_order = serializers.IntegerField(min_value=0, max_value=2**31 - 1, default=0)
    captured_at = serializers.DateTimeField(required=False, allow_null=True)
    segment_id = serializers.CharField(max_length=128, required=False, allow_null=True)
    offset_mm = serializers.IntegerField(min_value=0, max_value=2**63 - 1, required=False, allow_null=True)

    def validate(self, attrs):
        super().validate(attrs)
        if (attrs.get("segment_id") is None) != (attrs.get("offset_mm") is None):
            raise serializers.ValidationError("INCOMPLETE_PHOTO_POSITION")
        if (attrs["role"] == "waypoint_photo") != (attrs.get("waypoint_id") is not None):
            raise serializers.ValidationError({"waypoint_id": "WAYPOINT_ROLE_MISMATCH"})
        return attrs


class PendingRequest(serializers.Serializer):
    revision = RevisionRequest()
    track = FileExpectation(required=False, allow_null=True)
    waypoints = PendingWaypoint(many=True, max_length=1000)
    attachments = PendingAttachment(many=True, max_length=1000)

    def validate(self, attrs):
        revision = attrs["revision"]
        track = attrs.get("track")
        if revision.get("track_file_id"):
            if track and track.get("file_id") not in (None, revision["track_file_id"]):
                raise serializers.ValidationError("TRACK_FILE_MISMATCH")
            attrs["track"] = {**(track or {}), "file_id": revision["track_file_id"]}
        attrs.setdefault("track", None)
        for kind in ("waypoint", "attachment"):
            ids = set(revision[kind + "_ids"])
            items = attrs[kind + "s"]
            supplied = {item[kind + "_id"] for item in items}
            if len(supplied) != len(items) or not supplied <= ids:
                raise serializers.ValidationError("INVALID_SNAPSHOT_INVENTORY")
        point_ids = set(revision["waypoint_ids"])
        for item in attrs["attachments"]:
            if item.get("waypoint_id") and item["waypoint_id"] not in point_ids:
                raise serializers.ValidationError("ATTACHMENT_WAYPOINT_MISMATCH")
        return attrs


def _expand_objects(manifest, base):
    """Re-use untouched entries from the exact base, validating explicit edits in bulk."""
    for kind in ("waypoint", "attachment"):
        identifier = kind + "_id"
        previous = {item[identifier]: item for item in base.get(kind + "s", [])}
        changes = {item[identifier]: item for item in manifest[kind + "s"]}
        objects = []
        for uid in manifest["revision"][identifier + "s"]:
            old = previous.get(uid, {})
            if uid not in changes:
                if not old:
                    raise APIError("SNAPSHOT_OBJECT_NOT_FOUND", status_code=422)
                item = old.copy()
            else:
                item = changes[uid]
                activity._assert_version(old.get("object_revision", 0), item["object_revision"])
                item["object_revision"] += 1
            objects.append(item)
        manifest[kind + "s"] = objects
    activity._validate_review(manifest["revision"].get("review"), manifest["attachments"])
    ids = set(manifest["revision"]["waypoint_ids"])
    if any(a.get("waypoint_id") and a["waypoint_id"] not in ids for a in manifest["attachments"]):
        raise APIError("ATTACHMENT_WAYPOINT_MISMATCH", status_code=422)


def _files(owner_id, activity_id, manifest):
    """Only server-issued upload sessions can be verified. Never accept storage keys from a phone."""
    specs = [(item, PHOTO) for item in manifest["attachments"]]
    if manifest.get("track"):
        specs.append((manifest["track"], TRACK))
    client_ids = [item["client_file_uuid"] for item, _ in specs if item.get("client_file_uuid")]
    ids = [item["file_id"] for item, _ in specs if item.get("file_id")]
    uploads = HikingUploadSession.objects.filter(
        Q(file_uuid__in=ids) | Q(client_file_uuid__in=client_ids), owner_id=owner_id,
    ).select_related("file")
    by_client = {str(row.client_file_uuid): row for row in uploads}
    by_file = {str(row.file_uuid): row for row in uploads}
    missing, unverified, ready = [], [], {}
    lengths = {} if not manifest.get("track") else None
    for item, purpose in specs:
        upload = by_file.get(item.get("file_id")) if item.get("file_id") else by_client.get(item["client_file_uuid"])
        if (item.get("file_id") and not upload) or upload and (
            upload.activity_id != activity_id or upload.purpose != purpose or
            upload.file_id and (upload.file.is_deleted or upload.file.user_id != owner_id)
        ):
            raise APIError("FILE_NOT_FOUND", status_code=404)
        if upload:
            for key in IDENTITY:
                value = str(upload.client_file_uuid) if key == "client_file_uuid" else getattr(upload, key)
                if item.get(key) is not None and item[key] != value:
                    raise APIError("FILE_MISMATCH", status_code=422)
                item[key] = value
        if purpose == PHOTO and (item["mime_type"] not in PHOTO_EXTENSIONS or item["size_bytes"] > 15 * 1024 * 1024):
            raise APIError("INVALID_PHOTO_METADATA", status_code=422)
        if purpose == TRACK and item["mime_type"] != "application/gzip":
            raise APIError("INVALID_TRACK_METADATA", status_code=422)
        if upload and upload.file_id:
            ready[item["client_file_uuid"]] = str(upload.file_uuid)
            if purpose == TRACK:
                lengths = upload.processed_metadata.get("segment_lengths_m", {})
        else:
            missing.append(item["client_file_uuid"])
            if upload:
                unverified.append(upload)
    # A track that is still uploading must be checked again during promotion.
    # Never trust photo offsets measured against an older or unrelated track.
    if lengths is not None:
        for photo in manifest["attachments"]:
            if photo.get("segment_id") is None:
                continue
            length = lengths.get(photo["segment_id"])
            if length is None or photo["offset_mm"] > round(length * 1000):
                raise APIError("INVALID_PHOTO_POSITION", status_code=422)
    return ready, missing, unverified


def _ready_photos(manifest, ready):
    return sum(item["client_file_uuid"] in ready for item in manifest["attachments"])


def _wake(activity_id):
    from hiking_routes.publication_jobs import wake_activity
    transaction.on_commit(lambda: wake_activity(activity_id), robust=True)


def _enqueue(pk):
    from .tasks import process_pending_snapshot
    transaction.on_commit(lambda: process_pending_snapshot.apply_async(args=(pk,), retry=False), robust=True)


def notify_file(upload):
    rows = PendingActivitySnapshot.objects.filter(activity_id=upload.activity_id, owner_id=upload.owner_id, token=None)
    # A damaged staging object can be replaced by the exact bytes of the same
    # upload. Never reopen a superseded snapshot or a different validation error.
    blocked = rows.filter(state="blocked", error_code="FILE_VERIFICATION_FAILED")
    for row in blocked.only("id", "manifest"):
        entries = [*row.manifest["attachments"], row.manifest["track"]]
        if not any(item and item.get("client_file_uuid") == str(upload.client_file_uuid)
                   and item.get("sha256") == upload.sha256 for item in entries):
            continue
        # A renewed PUT may not be followed by a phone callback. Give the
        # upload time to arrive before the periodic recovery task checks OSS.
        now = timezone.now()
        if blocked.filter(pk=row.pk).update(state="pending", error_code="", updated_at=now,
                                             next_at=now + timedelta(seconds=60)):
            _wake(upload.activity_id)
    if not upload.file_id:
        return
    rows = rows.filter(state="pending")
    for pk in rows.values_list("pk", flat=True):
        if rows.filter(pk=pk).update(next_at=timezone.now()):
            _enqueue(pk)


def _commit(state, source, row, ready):
    data = row.manifest
    revision = RevisionRequest(data=data["revision"])
    revision.is_valid(raise_exception=True)
    body = revision.validated_data
    if data["track"]:
        body["track_file_id"] = UUID(ready[data["track"]["client_file_uuid"]])
    attachments = []
    for entry in data["attachments"]:
        item = {key: value for key, value in entry.items() if key not in IDENTITY}
        item["file_id"] = ready[entry["client_file_uuid"]]
        attachments.append(item)
    row.revision = activity.finalize_snapshot(state, source, row, body, attachments)
    row.state, row.error_code, row.token = "ready", "", None
    row.ready_count = row.total_count
    row.save(update_fields=["revision", "state", "error_code", "token", "ready_count", "updated_at"])
    _wake(row.activity_id)


@transaction.atomic
def register(owner, activity_id, snapshot_id, validated):
    payload = validated["revision"]
    if snapshot_id != payload["snapshot_id"]:
        raise APIError("SNAPSHOT_MISMATCH", status_code=400)
    digest = activity._digest(validated)
    state = activity._lock_owner(owner)
    source = activity._activity(owner, activity_id, lock=True)
    existing = source.pending_snapshots.filter(snapshot_uuid=snapshot_id).first()
    if existing:
        if existing.request_hash != digest:
            raise APIError("SNAPSHOT_CONFLICT", status_code=409)
        return existing, False
    if not source.started_at:
        raise APIError("ACTIVITY_METADATA_REQUIRED", status_code=422)
    if source.revisions.filter(snapshot_uuid=snapshot_id).exists():
        raise APIError("SNAPSHOT_FINALIZED", status_code=409)
    activity._assert_version(source.sync_revision, payload["base_revision"])
    activity._validate_body(source, payload)
    head = activity._head(source)
    manifest = activity._normalized(validated)
    _expand_objects(manifest, head.manifest if head else {})
    ready, missing, _ = _files(owner.pk, source.pk, manifest)
    source.pending_snapshots.filter(state__in=("pending", "blocked")).update(
        state="conflict", token=None, error_code="SOURCE_CHANGED", updated_at=timezone.now(),
    )
    row = PendingActivitySnapshot.objects.create(
        owner=owner, activity=source, snapshot_uuid=snapshot_id, manifest=manifest,
        base_revision=source.sync_revision, request_hash=digest,
        next_at=timezone.now(), total_count=len(manifest["attachments"]), ready_count=_ready_photos(manifest, ready),
    )
    if not missing:
        _commit(state, source, row, ready)
    else:
        _enqueue(row.pk)
        _wake(source.pk)
    return row, True


def get_snapshot(owner, activity_id, snapshot_id):
    return get_object_or_404(
        PendingActivitySnapshot.objects.select_related("revision", "activity"),
        owner=owner, activity__owner=owner, activity__uuid=activity_id, activity__deleted_at=None, snapshot_uuid=snapshot_id,
    )


def status(row, offset=0, limit=50):
    track = row.manifest["track"]
    missing, ready = [], {}
    if row.state == "pending":
        ready, missing, _ = _files(row.owner_id, row.activity_id, row.manifest)
    data = {
        "activity_id": str(row.activity.uuid), "snapshot_id": str(row.snapshot_uuid),
        "state": row.state, "error_code": row.error_code or None,
        "revision": row.revision.revision if row.revision_id else None,
        "ready_count": _ready_photos(row.manifest, ready) if row.state == "pending" else row.ready_count,
        "total_count": row.total_count, "missing": missing[offset:offset + limit],
        "next_offset": offset + limit if len(missing) > offset + limit else None,
        "track_ready": not track or row.state == "ready" or track["client_file_uuid"] in ready,
        "track_sha256": track["sha256"] if track else None,
        "track_file_id": track.get("file_id") if track else None,
        "photo_hashes": {x["attachment_id"]: x["sha256"] for x in row.manifest["attachments"]},
    }
    if row.revision_id:
        data.update(activity._revision_response(row.revision))
        data["photo_file_ids"] = {
            item["attachment_id"]: item["file_id"] for item in row.revision.manifest["attachments"]
        }
        data["track_file_id"] = str(row.revision.track_upload.file_uuid) if row.revision.track_upload_id else None
    return data


def _advance(pk, owner, activity_id, token):
    with transaction.atomic():
        state = activity._lock_owner(owner)
        source = activity._activity(owner, activity_id, lock=True)
        row = source.pending_snapshots.select_for_update().filter(pk=pk, state="pending", token=token).first()
        if not row:
            return
        activity._assert_version(source.sync_revision, row.base_revision)
        ready, missing, _ = _files(row.owner_id, source.pk, row.manifest)
        if missing:
            row.ready_count = _ready_photos(row.manifest, ready)
            row.next_at = timezone.now() + timedelta(seconds=30)
            row.token = None
            row.save(update_fields=["ready_count", "next_at", "token", "updated_at"])
            _wake(source.pk)
        else:
            _commit(state, source, row, ready)


def process(pk):
    now, token = timezone.now(), uuid4()
    rows = PendingActivitySnapshot.objects.filter(pk=pk, state="pending")
    if not rows.filter(next_at__lte=now).update(token=token, next_at=now + timedelta(minutes=4)):
        return
    claimed = rows.filter(token=token)
    row = claimed.select_related("owner", "activity").first()
    if not row:
        return
    try:
        activity._assert_version(row.activity.sync_revision, row.base_revision)
        _, _, unverified = _files(row.owner_id, row.activity_id, row.manifest)
        if unverified:
            start = row.probe_offset % len(unverified)
            # Bound OSS work per turn. Rotating through the list prevents a phone
            # with one permanently offline file from starving subsequent arrivals.
            batch = (unverified[start:] + unverified[:start])[:4]
            claimed.update(probe_offset=start + len(batch))
            for upload in batch:
                if not claimed.exists():
                    return
                try:
                    complete_upload(row.owner, upload.uuid)
                except APIError as exc:
                    if exc.msg not in {"OBJECT_NOT_UPLOADED", "UPLOAD_VERIFICATION_IN_PROGRESS",
                                       "UPLOADED_OBJECT_CHANGED"} and exc.status_code < 500:
                        raise
        _advance(pk, row.owner, row.activity.uuid, token)
    except APIError as exc:
        state = "conflict" if exc.status_code == 409 else "blocked"
        if exc.status_code >= 500:
            state = "pending"
        if claimed.update(state=state, token=None, error_code=exc.msg,
                          next_at=timezone.now() + timedelta(seconds=30), updated_at=timezone.now()):
            _wake(row.activity_id)
