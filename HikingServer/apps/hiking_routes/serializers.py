from rest_framework import serializers

from .guide import GuideInput
from .geometry import normalize_geometry, normalize_segments


class GeometryLinksInput(serializers.Serializer):
    version_ids = serializers.ListField(child=serializers.UUIDField(), default=list, max_length=20)
    destination_ids = serializers.ListField(child=serializers.UUIDField(), default=list, max_length=20)

    def validate(self, attrs):
        if set(self.initial_data) - set(self.fields):
            raise serializers.ValidationError("仅支持线路版本和目的地 ID")
        if not 1 <= sum(len(ids) for ids in attrs.values()) <= 20:
            raise serializers.ValidationError("每批需要 1 至 20 个 ID")
        return {field: list(dict.fromkeys(ids)) for field, ids in attrs.items()}


class DestinationInput(serializers.Serializer):
    name = serializers.CharField(max_length=120)
    region_code = serializers.RegexField(r"^[A-Za-z0-9_-]+$", max_length=32)
    summary = serializers.CharField(max_length=4000, allow_blank=True, allow_null=True, required=False)
    center_lon = serializers.FloatField(min_value=-180, max_value=180, required=False, allow_null=True)
    center_lat = serializers.FloatField(min_value=-90, max_value=90, required=False, allow_null=True)
    aliases = serializers.ListField(
        child=serializers.CharField(max_length=120), max_length=30, required=False,
    )


class DestinationProposalInput(DestinationInput):
    geometry = serializers.JSONField(allow_null=True, required=False)

    def validate_geometry(self, value):
        return normalize_geometry(value)


class AdminDestinationInput(DestinationInput):
    guide = GuideInput(required=False)


class DraftInput(AdminDestinationInput):
    expected_revision = serializers.IntegerField(min_value=0, required=True)
    name = serializers.CharField(max_length=120, required=False)
    region_code = serializers.RegexField(r"^[A-Za-z0-9_-]+$", max_length=32, required=False)


class BoundaryInput(serializers.Serializer):
    draft_revision = serializers.IntegerField(min_value=0)
    geometry = serializers.JSONField(allow_null=True)
    quality = serializers.ChoiceField(["approximate", "verified"], default="approximate")
    source_kind = serializers.RegexField(r"^[a-z][a-z0-9_]*$", max_length=24, default="manual")
    source_ref = serializers.CharField(max_length=300, allow_blank=True, allow_null=True, default="")

    def validate_geometry(self, value):
        return normalize_geometry(value)


class PreviewInput(serializers.Serializer):
    draft_revision = serializers.IntegerField(min_value=0)


class PublishInput(PreviewInput):
    preview_id = serializers.CharField(max_length=2048)
    base_revision = serializers.IntegerField(min_value=0)
    reason = serializers.CharField(max_length=300)


class RestoreInput(serializers.Serializer):
    boundary_revision_id = serializers.UUIDField()
    expected_revision = serializers.IntegerField(min_value=0)
    reason = serializers.CharField(max_length=300)


class ReassignInput(serializers.Serializer):
    destination_id = serializers.UUIDField()
    version_id = serializers.UUIDField()
    reason = serializers.CharField(max_length=300)


class DestinationStatusInput(serializers.Serializer):
    expected_revision = serializers.IntegerField(min_value=1)
    reason = serializers.CharField(max_length=300)


class DestinationMergeInput(DestinationStatusInput):
    target_destination_id = serializers.UUIDField()


class PublishRouteInput(serializers.Serializer):
    destination_id = serializers.UUIDField(allow_null=True)
    title = serializers.CharField(max_length=120)
    description = serializers.CharField(max_length=4000, allow_blank=True, default="")
    difficulty = serializers.ChoiceField(["easy", "moderate", "hard", "expert"])
    route_type = serializers.ChoiceField(["loop", "out_and_back", "point_to_point"], default="out_and_back")
    ascent_m = serializers.IntegerField(min_value=0, max_value=20000, allow_null=True, default=None)
    estimated_duration_s = serializers.IntegerField(min_value=1, max_value=604800, allow_null=True, default=None)
    coverage = serializers.ChoiceField(["complete", "partial"], default="complete")
    segments = serializers.JSONField()
    reason = serializers.CharField(max_length=300)

    def validate_segments(self, value):
        segments = normalize_segments(value)
        if not any(len(set(segment)) >= 2 for segment in segments):
            raise serializers.ValidationError("线路至少需要一条可绘制的轨迹段")
        return segments


class NearbyInput(serializers.Serializer):
    lon = serializers.FloatField(min_value=-180, max_value=180)
    lat = serializers.FloatField(min_value=-90, max_value=90)
    radius_m = serializers.IntegerField(min_value=100, max_value=100000, default=20000)


class ListInput(serializers.Serializer):
    q = serializers.CharField(max_length=120, allow_blank=True, default="")
    region = serializers.CharField(max_length=32, allow_blank=True, default="")
    limit = serializers.IntegerField(min_value=1, max_value=100, default=20)
    cursor = serializers.CharField(max_length=1024, required=False)


class RouteListInput(ListInput):
    gallery = serializers.BooleanField(required=False)
    explore = serializers.BooleanField(required=False)
    include_destinations = serializers.BooleanField(required=False)
    relation = serializers.ChoiceField(["all", "start", "via", "end"], required=False)
    difficulty = serializers.ChoiceField(["easy", "moderate", "hard", "expert"], required=False)
    min_distance_m = serializers.IntegerField(min_value=0, max_value=1000000, required=False)
    max_distance_m = serializers.IntegerField(min_value=0, max_value=1000000, required=False)
    max_duration_s = serializers.IntegerField(min_value=0, max_value=604800, required=False)
    max_ascent_m = serializers.IntegerField(min_value=0, max_value=20000, required=False)
    purpose = serializers.ChoiceField(["planning", "browse"], default="browse")


class AdminListInput(ListInput):
    simulated = serializers.BooleanField(default=None, allow_null=True)
    simulation_only = serializers.BooleanField(required=False)
    status = serializers.ChoiceField(["draft", "published", "hidden", "merged"], required=False)
    has_boundary = serializers.BooleanField(default=None, allow_null=True)


class GroupInput(ListInput):
    group = serializers.ChoiceField(["assigned", "matched", "review"], default="assigned")
    status = serializers.ChoiceField(["draft", "published", "withdrawn"], required=False)


class NewRouteVersionInput(PublishRouteInput):
    version_id = serializers.UUIDField()


class PlaceActivityInput(ListInput):
    destination_id = serializers.UUIDField(required=False)
    activity_id = serializers.UUIDField(required=False)
    relation = serializers.ChoiceField(["all", "start", "via", "end"], default="all")

    def validate(self, attrs):
        if ("destination_id" in attrs) == ("activity_id" in attrs):
            raise serializers.ValidationError("请选择一个地点或一条活动")
        return attrs


class BoundarySearchInput(serializers.Serializer):
    q = serializers.CharField(min_length=2, max_length=120)
    online = serializers.BooleanField(default=False)


class SimulationInput(serializers.Serializer):
    enabled = serializers.BooleanField()
    visitors = serializers.IntegerField(min_value=0, max_value=50, default=10)
    hikers = serializers.IntegerField(min_value=0, max_value=50, default=12)
    teams = serializers.IntegerField(min_value=0, max_value=8, default=3)
    anonymous = serializers.IntegerField(min_value=0, max_value=80, default=20)

    def validate(self, data):
        if data["enabled"] and not any(data[key] for key in ("visitors", "hikers", "teams", "anonymous")):
            raise serializers.ValidationError("请至少开启一种模拟场景")
        return data
