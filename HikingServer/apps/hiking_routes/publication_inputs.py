from rest_framework import serializers

from hiking_records.activity_serializers import FiniteFloatField, UniqueUUIDList

from .serializers import ListInput, PublishRouteInput


class OwnedRouteInput(ListInput):
    activity_id = serializers.UUIDField(required=False)
    route_id = serializers.UUIDField(required=False)


class RouteWithdrawalInput(serializers.Serializer):
    expected_version_id = serializers.UUIDField(required=False)
    reason = serializers.CharField(max_length=300, required=False, allow_blank=True)


class VersionFileLinksInput(serializers.Serializer):
    file_ids = UniqueUUIDList(min_length=1, max_length=50)

    def validate(self, attrs):
        if set(self.initial_data) != {"file_ids"}:
            raise serializers.ValidationError("INVALID_FILE_CONTEXT")
        return attrs


class StrictInput(serializers.Serializer):
    def to_internal_value(self, data):
        if not isinstance(data, dict) or data.keys() - self.fields.keys():
            raise serializers.ValidationError({"non_field_errors": ["INVALID_PUBLICATION_INPUT"]})
        return super().to_internal_value(data)


class FavoriteStatusInput(StrictInput):
    route_ids = UniqueUUIDList(min_length=1, max_length=50)


class FileInput(StrictInput):
    file_id = serializers.UUIDField()
    path = serializers.CharField(max_length=120, trim_whitespace=False)
    size = serializers.IntegerField(min_value=1, max_value=2**63 - 1)
    sha256 = serializers.RegexField(r"\A[a-f0-9]{64}\Z")
    content_md5 = serializers.RegexField(r"\A[A-Za-z0-9+/]{21}[AQgw]==\Z", trim_whitespace=False)


class FileBatch(StrictInput):
    route_id = serializers.UUIDField()
    version_id = serializers.UUIDField()
    files = FileInput(many=True, min_length=1, max_length=50)

    def validate_files(self, rows):
        if any(len({r[key] for r in rows}) != len(rows) for key in ("path", "file_id")):
            raise serializers.ValidationError("DUPLICATE_ROUTE_FILE")
        return rows


class Photo(StrictInput):
    file_id = serializers.UUIDField()
    thumbnail_file_id = serializers.UUIDField()
    sort_order = serializers.IntegerField(min_value=1, max_value=1000)


class Waypoint(StrictInput):
    id = serializers.UUIDField()
    name = serializers.CharField(max_length=160, allow_blank=True)
    description = serializers.CharField(max_length=4000, allow_blank=True, default="")
    lon = FiniteFloatField(min_value=-180, max_value=180)
    lat = FiniteFloatField(min_value=-90, max_value=90)
    category = serializers.CharField(max_length=64, default="note")
    geometry_kind = serializers.ChoiceField(["point", "track_segment"], default="point")
    segment_id = serializers.CharField(max_length=64, required=False)
    start_offset_m = FiniteFloatField(min_value=0, required=False)
    end_offset_m = FiniteFloatField(min_value=0, required=False)
    distance_from_start_m = FiniteFloatField(min_value=0, required=False)
    photos = Photo(many=True, default=list, max_length=1000)


class Elevation(StrictInput):
    distance_m = FiniteFloatField(min_value=0)
    altitude_m = FiniteFloatField()


class Publication(PublishRouteInput, StrictInput):
    reason = None
    route_id = serializers.UUIDField()
    version_id = serializers.UUIDField()
    version_no = serializers.IntegerField(min_value=1, max_value=2**31 - 1)
    expected_version_id = serializers.UUIDField(required=False)
    destination_id = serializers.UUIDField(required=False)
    activity_id = serializers.UUIDField(required=False)
    source_revision = serializers.IntegerField(min_value=1, required=False)
    trim_start_m = FiniteFloatField(min_value=0, max_value=1_000_000, default=0)
    trim_end_m = FiniteFloatField(min_value=0, max_value=1_000_000, default=0)
    distance_m = serializers.IntegerField(min_value=1, max_value=10_000_000)
    elevation_profile = serializers.ListField(child=Elevation(many=True, min_length=1, max_length=512),
                                               max_length=512, default=list)
    waypoints = Waypoint(many=True, default=list, max_length=1000)
    photos = Photo(many=True, default=list, max_length=1000)
    files = serializers.ListField(child=serializers.CharField(max_length=1024), min_length=3, max_length=2003)

    def validate(self, attrs):
        if ("expected_version_id" in attrs) != (attrs["version_no"] > 1):
            raise serializers.ValidationError("EXPECTED_VERSION_REQUIRED")
        if "destination_id" not in attrs and not {"activity_id", "source_revision"} <= attrs.keys():
            raise serializers.ValidationError("MISSING_DESTINATION")
        if "source_revision" in attrs and "activity_id" not in attrs:
            raise serializers.ValidationError("MISSING_ACTIVITY")
        if sum(map(len, attrs["segments"])) > 2048 or any(len(s) < 2 for s in attrs["segments"]):
            raise serializers.ValidationError("INVALID_PUBLIC_TRACE")
        if sum(map(len, attrs["elevation_profile"])) > 512:
            raise serializers.ValidationError("INVALID_ELEVATION_PROFILE")
        if len({row["id"] for row in attrs["waypoints"]}) != len(attrs["waypoints"]):
            raise serializers.ValidationError("DUPLICATE_WAYPOINT")
        return attrs


class RouteVisibilityInput(StrictInput):
    expected_version_id = serializers.UUIDField()
    activity_id = serializers.UUIDField()
    visibility = serializers.ChoiceField(choices=["public", "private"])
