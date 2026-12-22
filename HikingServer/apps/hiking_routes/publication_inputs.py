from rest_framework import serializers

from hiking_records.activity_serializers import FiniteFloatField, UniqueUUIDList

from .publication_geometry import GPX_MAX_BYTES
from .serializers import ListInput, PublishRouteInput


class OwnedRouteInput(ListInput):
    activity_id = serializers.UUIDField(required=False)
    route_id = serializers.UUIDField(required=False)


class GPXUploadInput(serializers.Serializer):
    size_bytes = serializers.IntegerField(min_value=1, max_value=GPX_MAX_BYTES)
    sha256 = serializers.RegexField(r"^[0-9a-f]{64}$")


class PublicationSourceInput(PublishRouteInput):
    # The public geometry is derived exclusively from the selected source.
    segments = None
    reason = None
    confirmed_unlocated_photo_ids = UniqueUUIDList(max_length=1000, required=False)

    def validate_confirmed_unlocated_photo_ids(self, values):
        # The order of the confirmation is immaterial for replay and hashing.
        return sorted(str(value) for value in values)


class UserRoutePreviewInput(PublicationSourceInput):
    activity_id = serializers.UUIDField(required=False)
    snapshot_id = serializers.UUIDField(required=False)
    source_revision = serializers.IntegerField(min_value=1, max_value=2**31 - 1, required=False)
    replaces_preview_id = serializers.UUIDField(required=False)
    # Small, sanitised route exports can skip the signed upload round trip.
    inline_gpx = serializers.CharField(max_length=1048576, required=False, trim_whitespace=False, write_only=True)
    gpx_token = serializers.CharField(max_length=1024, required=False)
    include_gpx_waypoints = serializers.BooleanField(required=False)
    route_id = serializers.UUIDField(required=False)
    expected_version_id = serializers.UUIDField(required=False)
    trim_start_m = FiniteFloatField(min_value=0, max_value=1_000_000, default=0)
    trim_end_m = FiniteFloatField(min_value=0, max_value=1_000_000, default=0)

    def validate(self, attrs):
        activity = "activity_id" in attrs
        sources = int("source_revision" in attrs) + int("snapshot_id" in attrs)
        if sum(key in attrs for key in ("activity_id", "inline_gpx", "gpx_token")) != 1 or sources != int(activity):
            raise serializers.ValidationError("SELECT_ONE_ROUTE_SOURCE")
        if "inline_gpx" in attrs:
            if len(attrs["inline_gpx"].encode("utf-8")) > 1048576 or attrs.get("include_gpx_waypoints"):
                raise serializers.ValidationError("INVALID_INLINE_ROUTE")
            attrs["include_gpx_waypoints"] = False
        if not activity and attrs.get("confirmed_unlocated_photo_ids"):
            raise serializers.ValidationError("INVALID_PREVIEW_INPUT")
        if "snapshot_id" in attrs:
            for field in ("trim_start_m", "trim_end_m"):
                if attrs[field] != int(attrs[field]):
                    raise serializers.ValidationError("WHOLE_METRE_TRIM_REQUIRED")
                attrs[field] = int(attrs[field])
            if attrs["ascent_m"] is not None:
                raise serializers.ValidationError("INVALID_PUBLICATION_INPUT")
        if set(self.initial_data) - self.fields.keys() or (activity and "include_gpx_waypoints" in attrs):
            raise serializers.ValidationError("INVALID_PREVIEW_INPUT")
        if ("route_id" in attrs) != ("expected_version_id" in attrs):
            raise serializers.ValidationError("EXPECTED_VERSION_REQUIRED")
        return attrs


class UserRoutePublicationInput(serializers.Serializer):
    preview_id = serializers.UUIDField()

    def validate(self, attrs):
        # Never silently ignore an obsolete subset and publish the full preview.
        if set(self.initial_data) != {"preview_id"}:
            raise serializers.ValidationError("INVALID_PUBLICATION_INPUT")
        return attrs


class RouteWithdrawalInput(serializers.Serializer):
    expected_version_id = serializers.UUIDField(required=False)
    reason = serializers.CharField(max_length=300, required=False, allow_blank=True)


class VersionFileLinksInput(serializers.Serializer):
    file_ids = UniqueUUIDList(min_length=1, max_length=50)

    def validate(self, attrs):
        if set(self.initial_data) != {"file_ids"}:
            raise serializers.ValidationError("INVALID_FILE_CONTEXT")
        return attrs
