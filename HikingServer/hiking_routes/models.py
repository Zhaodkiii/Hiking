from uuid import uuid4

from django.conf import settings
from django.db import models


class Destination(models.Model):
    class Status(models.TextChoices):
        DRAFT = "draft"
        PUBLISHED = "published"
        HIDDEN = "hidden"
        MERGED = "merged"

    uuid = models.UUIDField(default=uuid4, unique=True)
    name = models.CharField(max_length=120)
    region_code = models.CharField(max_length=32)
    summary = models.TextField(blank=True, default="")
    guide = models.JSONField(default=dict, blank=True)
    center_lon = models.FloatField(null=True)
    center_lat = models.FloatField(null=True)
    status = models.CharField(max_length=12, choices=Status.choices, default=Status.DRAFT)
    active_boundary = models.ForeignKey("DestinationBoundary", null=True, on_delete=models.PROTECT, related_name="+")
    merged_into = models.ForeignKey("self", null=True, on_delete=models.PROTECT, related_name="+")
    created_by = models.ForeignKey(settings.AUTH_USER_MODEL, null=True, on_delete=models.SET_NULL, related_name="+")
    revision = models.PositiveIntegerField(default=0)
    draft_revision = models.PositiveIntegerField(default=0)
    draft = models.JSONField(null=True, blank=True)
    seed_key = models.CharField(max_length=80, null=True, unique=True)
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        db_table = "hiking_destination"
        indexes = [models.Index(fields=["status", "region_code", "id"])]


class DestinationAlias(models.Model):
    destination = models.ForeignKey(Destination, on_delete=models.CASCADE, related_name="aliases")
    alias = models.CharField(max_length=120)
    normalized_alias = models.CharField(max_length=120)

    class Meta:
        db_table = "hiking_destination_alias"
        constraints = [models.UniqueConstraint(
            fields=["destination", "normalized_alias"], name="hiking_unique_destination_alias"
        )]


class DestinationBoundary(models.Model):
    uuid = models.UUIDField(default=uuid4, unique=True)
    destination = models.ForeignKey(Destination, on_delete=models.PROTECT, related_name="boundaries")
    revision = models.PositiveIntegerField()
    geometry = models.JSONField(null=True)
    quality = models.CharField(max_length=12, default="approximate")
    source_kind = models.CharField(max_length=24, default="manual")
    source_ref = models.CharField(max_length=300, blank=True, default="")
    reason = models.CharField(max_length=300)
    operator = models.ForeignKey(settings.AUTH_USER_MODEL, null=True, on_delete=models.SET_NULL)
    published_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table = "hiking_destination_boundary"
        constraints = [models.UniqueConstraint(
            fields=["destination", "revision"], name="hiking_unique_boundary_revision"
        )]


class DestinationPublication(models.Model):
    """Stores the audit and retry response for each preview that was published."""

    key = models.CharField(max_length=64, unique=True)
    request_hash = models.CharField(max_length=64)
    destination = models.ForeignKey(Destination, on_delete=models.PROTECT)
    operator = models.ForeignKey(settings.AUTH_USER_MODEL, null=True, on_delete=models.SET_NULL)
    reason = models.CharField(max_length=300)
    revision = models.PositiveIntegerField()
    response = models.JSONField()
    published_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table = "hiking_destination_publication"


class Route(models.Model):
    class Status(models.TextChoices):
        DRAFT = "draft"
        PUBLISHED = "published"
        WITHDRAWN = "withdrawn"

    uuid = models.UUIDField(default=uuid4, unique=True)
    owner = models.ForeignKey(settings.AUTH_USER_MODEL, null=True, on_delete=models.SET_NULL, related_name="+")
    destination = models.ForeignKey(Destination, null=True, on_delete=models.PROTECT, related_name="routes")
    published_version = models.ForeignKey("RouteVersion", null=True, on_delete=models.PROTECT, related_name="+")
    status = models.CharField(max_length=12, choices=Status.choices, default=Status.DRAFT)
    withdrawn_at = models.DateTimeField(null=True)
    withdrawal_reason = models.CharField(max_length=300, blank=True, default="")
    withdrawal_requires_operator = models.BooleanField(default=False)
    seed_key = models.CharField(max_length=80, null=True, unique=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        db_table = "hiking_route"
        indexes = [models.Index(fields=["destination", "status", "id"])]


class RouteVersion(models.Model):
    uuid = models.UUIDField(default=uuid4, unique=True)
    route = models.ForeignKey(Route, on_delete=models.PROTECT, related_name="versions")
    version_no = models.PositiveIntegerField()
    title = models.CharField(max_length=120)
    description = models.TextField(blank=True, default="")
    difficulty = models.CharField(max_length=12)
    route_type = models.CharField(max_length=16, default="out_and_back")
    distance_m = models.PositiveIntegerField()
    ascent_m = models.PositiveIntegerField(null=True)
    estimated_duration_s = models.PositiveIntegerField(null=True)
    coverage = models.CharField(max_length=8, default="complete")
    geometry = models.JSONField()
    elevation_profile = models.JSONField(default=list, blank=True)
    public_waypoints = models.JSONField(default=list, blank=True)
    public_photos = models.JSONField(default=list, blank=True)
    content_source = models.ForeignKey("self", null=True, on_delete=models.PROTECT, related_name="+")
    demo = models.BooleanField(default=False)
    primary_destination = models.ForeignKey(Destination, on_delete=models.PROTECT, related_name="+")
    assignment_boundary = models.ForeignKey(DestinationBoundary, null=True, on_delete=models.PROTECT)
    assignment_origin = models.CharField(max_length=12, default="manual")
    assignment_note = models.CharField(max_length=300, blank=True, default="")
    assignment_confirmed_by = models.ForeignKey(settings.AUTH_USER_MODEL, null=True, on_delete=models.SET_NULL)
    assignment_confirmed_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table = "hiking_route_version"
        constraints = [models.UniqueConstraint(
            fields=["route", "version_no"], name="hiking_unique_route_version"
        )]


class DestinationRegionGrant(models.Model):
    """When a staff user has grants, their hiking operations are region-scoped."""

    operator = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    region_code = models.CharField(max_length=32)

    class Meta:
        db_table = "hiking_destination_region_grant"
        constraints = [models.UniqueConstraint(
            fields=["operator", "region_code"], name="hiking_unique_operator_region"
        )]


class CatalogState(models.Model):
    """Serializes mutations of the publicly visible catalog for preview consistency."""

    id = models.PositiveSmallIntegerField(primary_key=True, default=1, editable=False)

    class Meta:
        db_table = "hiking_catalog_state"


class UserRoutePreview(models.Model):
    """An immutable, private publication draft awaiting explicit confirmation."""

    uuid = models.UUIDField(default=uuid4, unique=True)
    owner = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    destination = models.ForeignKey(Destination, on_delete=models.PROTECT)
    destination_revision = models.PositiveIntegerField()
    route_uuid = models.UUIDField()
    version_uuid = models.UUIDField(default=uuid4, unique=True)
    expected_version_uuid = models.UUIDField(null=True)
    source_revision = models.ForeignKey("hiking_records.HikingActivityRevision", null=True, on_delete=models.CASCADE)
    payload = models.JSONField()
    expires_at = models.DateTimeField()
    published_version = models.OneToOneField(RouteVersion, null=True, on_delete=models.PROTECT, related_name="+")
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table = "hiking_user_route_preview"
        indexes = [models.Index(fields=["owner", "expires_at"], name="hike_preview_owner_exp_idx")]


class RouteVersionFile(models.Model):
    """Server-generated files, authorized exclusively through their public version."""

    uuid = models.UUIDField(unique=True)
    version = models.ForeignKey(RouteVersion, on_delete=models.PROTECT, related_name="offline_files")
    bucket = models.CharField(max_length=63)
    final_key = models.CharField(max_length=340)
    path = models.CharField(max_length=120)
    role = models.CharField(max_length=16)
    size = models.PositiveIntegerField()
    sha256 = models.CharField(max_length=64)
    required = models.BooleanField()

    class Meta:
        db_table = "hiking_route_version_file"
        constraints = [models.UniqueConstraint(fields=["version", "path"], name="hiking_version_file_path")]


class RouteFavorite(models.Model):
    owner = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    route = models.ForeignKey(Route, on_delete=models.CASCADE)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table = "hiking_route_favorite"
        constraints = [models.UniqueConstraint(fields=["owner", "route"], name="hiking_unique_route_favorite")]
