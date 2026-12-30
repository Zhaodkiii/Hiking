"""One atomic commit of a client-prepared revision and its ready attachments."""
from collections import Counter

from django.db import transaction
from rest_framework import serializers

from common.exceptions import APIError

from . import activity_services as activity
from .activity_serializers import ActivityShellRequest, SnapshotWaypoint, RevisionRequest, revision_field


MAX_WAYPOINT_PHOTOS = 9


class SnapshotAttachment(serializers.Serializer):
    file_id = serializers.UUIDField()
    attachment_id = serializers.UUIDField()
    object_revision = revision_field(default=0)
    role = serializers.ChoiceField(choices=("activity_photo", "waypoint_photo", "review_photo"))
    waypoint_id = serializers.UUIDField(required=False, allow_null=True)
    sort_order = serializers.IntegerField(min_value=0, max_value=2**31 - 1, default=0)
    captured_at = serializers.DateTimeField(required=False, allow_null=True)
    segment_id = serializers.CharField(max_length=128, required=False, allow_null=True)
    offset_mm = serializers.IntegerField(min_value=0, max_value=2**63 - 1, required=False, allow_null=True)

    def validate(self, attrs):
        if (attrs.get("segment_id") is None) != (attrs.get("offset_mm") is None):
            raise serializers.ValidationError("INCOMPLETE_PHOTO_POSITION")
        if (attrs["role"] == "waypoint_photo") != (attrs.get("waypoint_id") is not None):
            raise serializers.ValidationError({"waypoint_id": "WAYPOINT_ROLE_MISMATCH"})
        return attrs


class SnapshotRequest(serializers.Serializer):
    revision = RevisionRequest()
    shell = ActivityShellRequest(required=False)
    waypoints = SnapshotWaypoint(many=True, max_length=1000)
    attachments = SnapshotAttachment(many=True, max_length=1000)

    def validate(self, attrs):
        revision = attrs["revision"]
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
    # Count the complete revision, including attachments inherited from the base.
    # Older oversized groups may be retained or reduced without blocking unrelated edits.
    def counts(items):
        return Counter(a["waypoint_id"] for a in items if a["role"] == "waypoint_photo")

    previous_counts = counts(base.get("attachments", []))
    for marker, count in counts(manifest["attachments"]).items():
        if count > max(MAX_WAYPOINT_PHOTOS, previous_counts[marker]):
            raise APIError("WAYPOINT_PHOTO_LIMIT", status_code=422)
    activity._validate_review(manifest["revision"].get("review"), manifest["attachments"])
    ids = set(manifest["revision"]["waypoint_ids"])
    if any(a.get("waypoint_id") and a["waypoint_id"] not in ids for a in manifest["attachments"]):
        raise APIError("ATTACHMENT_WAYPOINT_MISMATCH", status_code=422)


@transaction.atomic
def commit(owner, activity_id, snapshot_id, validated):
    payload = validated["revision"]
    if snapshot_id != payload["snapshot_id"]:
        raise APIError("SNAPSHOT_MISMATCH", status_code=400)
    digest = activity._digest([str(activity_id), validated])
    state = activity._lock_owner(owner)
    key = str(snapshot_id)
    replay = activity._fetch_receipt(owner, "activity.snapshot", key, digest)
    if replay is not None:
        return replay, False
    if "shell" in validated:
        activity.put_activity(owner, activity_id, validated["shell"])
    source = activity._activity(owner, activity_id, lock=True)
    if not source.started_at:
        raise APIError("ACTIVITY_METADATA_REQUIRED", status_code=422)
    activity._assert_version(source.sync_revision, payload["base_revision"])
    head = activity._head(source)
    manifest = activity._normalized(validated)
    _expand_objects(manifest, head.manifest if head else {})
    revision = activity.finalize_snapshot(state, source, payload, manifest["waypoints"], manifest["attachments"])
    if source.live_summary:
        type(source).objects.filter(pk=source.pk).update(live_session=None, live_team_session=None, live_summary={})
    data = {**activity._revision_response(revision), "track_file_id": revision.manifest.get("track_file_id")}
    activity._receipt(owner, "activity.snapshot", key, digest, data)
    return data, True
