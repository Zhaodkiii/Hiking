import math

from rest_framework import serializers


MAX_REVISION = 2**63 - 1


class FiniteFloatField(serializers.FloatField):
    def to_internal_value(self, data):
        if isinstance(data, bool):
            self.fail("invalid")
        value = super().to_internal_value(data)
        if not math.isfinite(value):
            self.fail("invalid")
        return value


def revision_field(**kwargs):
    return serializers.IntegerField(min_value=0, max_value=MAX_REVISION, **kwargs)


class UniqueUUIDList(serializers.ListField):
    child = serializers.UUIDField()

    def to_internal_value(self, data):
        values = super().to_internal_value(data)
        if len(values) != len(set(values)):
            raise serializers.ValidationError("DUPLICATE_ID")
        return values


def labels_field():
    return serializers.ListField(
        child=serializers.CharField(max_length=64), max_length=64, default=list,
    )


class ActivityShellRequest(serializers.Serializer):
    started_at = serializers.DateTimeField()
    activity_type = serializers.CharField(max_length=32)
    reference_activity_uuid = serializers.UUIDField(required=False, allow_null=True)
    reference_version_id = serializers.UUIDField(required=False, allow_null=True)
    plan_uuid = serializers.UUIDField(required=False, allow_null=True)


class ActivityDeleteRequest(serializers.Serializer):
    base_revision = revision_field()


class ActivityDestinationRequest(serializers.Serializer):
    base_revision = revision_field()
    destination_id = serializers.UUIDField(allow_null=True)
    assignment = serializers.ChoiceField(choices=("manual", "skipped", "pending"))

    def validate(self, attrs):
        if (attrs["destination_id"] is not None) != (attrs["assignment"] == "manual"):
            raise serializers.ValidationError({"destination_id": "DESTINATION_ASSIGNMENT_MISMATCH"})
        return attrs


class EventRequest(serializers.Serializer):
    type = serializers.ChoiceField(choices=("start", "pause", "resume", "finish"))
    time = serializers.DateTimeField()


class ReviewRequest(serializers.Serializer):
    rating = serializers.IntegerField(min_value=1, max_value=5)
    reasons = labels_field()
    notes = serializers.CharField(max_length=4000, required=False, allow_blank=True, allow_null=True)
    difficulty = serializers.CharField(max_length=32, required=False, allow_null=True)
    conditions = labels_field()
    access = labels_field()
    parking_cost = serializers.CharField(max_length=32, required=False, allow_null=True)
    parking_size = serializers.CharField(max_length=32, required=False, allow_null=True)
    photo_attachment_ids = UniqueUUIDList(max_length=100, default=list)
    cover_attachment_id = serializers.UUIDField(required=False, allow_null=True)

    def validate(self, attrs):
        cover = attrs.get("cover_attachment_id")
        if cover is not None and cover not in attrs["photo_attachment_ids"]:
            raise serializers.ValidationError({"cover_attachment_id": "COVER_NOT_IN_REVIEW_PHOTOS"})
        return attrs


class RevisionRequest(serializers.Serializer):
    destination_assignment = serializers.ChoiceField(choices=("manual", "auto", "skipped"), required=False)
    destination_id = serializers.UUIDField(required=False, allow_null=True)
    track_endpoints = serializers.ListField(
        child=serializers.ListField(child=FiniteFloatField(), min_length=2, max_length=2),
        min_length=2, max_length=2, required=False,
    )
    snapshot_id = serializers.UUIDField()
    base_revision = revision_field()
    status = serializers.ChoiceField(choices=("recording", "paused", "finished"))
    started_at = serializers.DateTimeField()
    ended_at = serializers.DateTimeField(required=False, allow_null=True)
    active_s = FiniteFloatField(min_value=0)
    elapsed_s = FiniteFloatField(min_value=0)
    moving_s = FiniteFloatField(min_value=0, required=False, allow_null=True)
    distance_m = FiniteFloatField(min_value=0)
    ascent_m = FiniteFloatField(min_value=0, required=False, allow_null=True)
    descent_m = FiniteFloatField(min_value=0, required=False, allow_null=True)
    stats_algorithm_version = serializers.CharField(max_length=32)
    track_file_id = serializers.UUIDField(required=False, allow_null=True)
    events = EventRequest(many=True, max_length=5000, default=list)
    events_complete = serializers.BooleanField(required=False)
    waypoint_ids = UniqueUUIDList(max_length=1000, default=list)
    attachment_ids = UniqueUUIDList(max_length=1000, default=list)
    review = ReviewRequest(required=False, allow_null=True)

    def validate(self, attrs):
        if (attrs.get("destination_assignment") in ("manual", "auto")) != (attrs.get("destination_id") is not None):
            raise serializers.ValidationError({"destination_id": "DESTINATION_ASSIGNMENT_MISMATCH"})
        end = attrs.get("ended_at")
        if attrs["status"] == "finished":
            if end is None or end < attrs["started_at"]:
                raise serializers.ValidationError({"ended_at": "INVALID_END_TIME"})
        elif end is not None:
            raise serializers.ValidationError({"ended_at": "ACTIVITY_NOT_FINISHED"})
        moving = attrs.get("moving_s")
        if moving is not None and moving > attrs["active_s"]:
            raise serializers.ValidationError({"moving_s": "EXCEEDS_ACTIVE_TIME"})
        times = [event["time"] for event in attrs["events"]]
        if times != sorted(times):
            raise serializers.ValidationError({"events": "EVENT_TIME_OUT_OF_ORDER"})
        return attrs


class StagedObjectRequest(serializers.Serializer):
    snapshot_id = serializers.UUIDField()
    object_revision = revision_field(default=0)


class WaypointRequest(StagedObjectRequest):
    category = serializers.CharField(max_length=48)
    condition_codes = labels_field()
    geometry_kind = serializers.ChoiceField(choices=("point", "track_segment"))
    name = serializers.CharField(max_length=160, default="", allow_blank=True)
    description = serializers.CharField(max_length=4000, required=False, allow_blank=True, allow_null=True)
    lon = FiniteFloatField(min_value=-180, max_value=180)
    lat = FiniteFloatField(min_value=-90, max_value=90)
    altitude_m = FiniteFloatField(required=False, allow_null=True)
    location_source = serializers.CharField(max_length=32)
    observed_at = serializers.DateTimeField(required=False, allow_null=True)
    horizontal_accuracy_m = FiniteFloatField(min_value=0, required=False, allow_null=True)
    sequence = serializers.IntegerField(min_value=0, max_value=2**31 - 1, default=0)
    distance_from_start_m = FiniteFloatField(min_value=0, required=False, allow_null=True)
    segment_id = serializers.CharField(max_length=96, required=False)
    start_offset_m = FiniteFloatField(min_value=0, required=False)
    end_offset_m = FiniteFloatField(min_value=0, required=False)

    def validate(self, attrs):
        keys = {"segment_id", "start_offset_m", "end_offset_m"}
        if attrs["geometry_kind"] == "track_segment":
            if not keys <= attrs.keys() or attrs["start_offset_m"] >= attrs["end_offset_m"]:
                raise serializers.ValidationError({"segment_id": "INVALID_SEGMENT_OFFSETS"})
        elif keys & attrs.keys():
            raise serializers.ValidationError({"segment_id": "POINT_CANNOT_REFERENCE_SEGMENT_RANGE"})
        return attrs


class AttachmentRequest(StagedObjectRequest):
    file_id = serializers.UUIDField()
    role = serializers.ChoiceField(choices=("activity_photo", "waypoint_photo", "review_photo"))
    waypoint_id = serializers.UUIDField(required=False, allow_null=True)
    sort_order = serializers.IntegerField(min_value=0, max_value=2**31 - 1, default=0)
    captured_at = serializers.DateTimeField(required=False, allow_null=True)

    def validate(self, attrs):
        if (attrs["role"] == "waypoint_photo") != (attrs.get("waypoint_id") is not None):
            raise serializers.ValidationError({"waypoint_id": "WAYPOINT_ROLE_MISMATCH"})
        return attrs


class StagedObjectDeleteRequest(serializers.Serializer):
    snapshot_id = serializers.UUIDField()
    object_revision = revision_field()


class WaypointDeleteRequest(StagedObjectDeleteRequest):
    photos_action = serializers.ChoiceField(choices=("keep_in_album", "remove"))


class ActivityListRequest(serializers.Serializer):
    snapshot_cursor = revision_field(required=False)
    page_token = serializers.CharField(max_length=512, required=False)
    limit = serializers.IntegerField(min_value=1, max_value=100, default=20)

    def validate(self, attrs):
        if "page_token" in attrs and "snapshot_cursor" not in attrs:
            raise serializers.ValidationError({"snapshot_cursor": "SNAPSHOT_CURSOR_REQUIRED"})
        return attrs


class ChangeListRequest(serializers.Serializer):
    cursor = revision_field(default=0)
    limit = serializers.IntegerField(min_value=1, max_value=100, default=20)
