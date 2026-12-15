from rest_framework import serializers

from hiking_records.activity_serializers import FiniteFloatField, UniqueUUIDList

from .serializers import ListInput, PublishRouteInput


class OwnedRouteInput(ListInput):
    activity_id = serializers.UUIDField(required=False)
    route_id = serializers.UUIDField(required=False)


class GPXUploadInput(serializers.Serializer):
    size_bytes = serializers.IntegerField(min_value=1, max_value=2 * 1024 * 1024)
    sha256 = serializers.RegexField(r"^[0-9a-f]{64}$")


class UserRoutePreviewInput(PublishRouteInput):
    # The public geometry is derived exclusively from the selected source.
    segments = None
    reason = None
    activity_id = serializers.UUIDField(required=False)
    snapshot_id = serializers.UUIDField(required=False)
    source_revision = serializers.IntegerField(min_value=1, max_value=2**31 - 1, required=False)
    replaces_preview_id = serializers.UUIDField(required=False)
    gpx_token = serializers.CharField(max_length=1024, required=False)
    include_gpx_waypoints = serializers.BooleanField(required=False)
    route_id = serializers.UUIDField(required=False)
    expected_version_id = serializers.UUIDField(required=False)
    trim_start_m = FiniteFloatField(min_value=0, max_value=1_000_000, default=0)
    trim_end_m = FiniteFloatField(min_value=0, max_value=1_000_000, default=0)

    def validate(self, attrs):
        activity = "activity_id" in attrs
        sources = int("source_revision" in attrs) + int("snapshot_id" in attrs)
        if activity == ("gpx_token" in attrs) or sources != int(activity):
            raise serializers.ValidationError("SELECT_ONE_ROUTE_SOURCE")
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
