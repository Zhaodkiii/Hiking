from uuid import uuid4

from django.conf import settings
from django.db import models, router, transaction

from .geo_store import GeoJSONField
from .nicknames import random_nickname


class SpatialBounds(models.Model):
    min_lon = models.FloatField(null=True, db_index=True)
    min_lat = models.FloatField(null=True, db_index=True)
    max_lon = models.FloatField(null=True, db_index=True)
    max_lat = models.FloatField(null=True, db_index=True)

    class Meta:
        abstract = True


class CatalogObject(models.Model):
    class Meta:
        abstract = True

    def save(self, *args, **kwargs):
        # The outbox signal must commit with this change even for admin saves.
        using = kwargs.get("using") or router.db_for_write(type(self), instance=self)
        with transaction.atomic(using=using, savepoint=False):
            return super().save(*args, **kwargs)


class Destination(CatalogObject):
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
    draft = GeoJSONField(kind="boundary", nested=True, null=True, blank=True)
    seed_key = models.CharField(max_length=80, null=True, unique=True)
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        db_table = "hiking_destination"
        indexes = [
            models.Index(fields=["status", "region_code", "id"]),
            models.Index(fields=["center_lon", "center_lat"], name="hike_dest_center"),
        ]


class DestinationAlias(models.Model):
    destination = models.ForeignKey(Destination, on_delete=models.CASCADE, related_name="aliases")
    alias = models.CharField(max_length=120)
    normalized_alias = models.CharField(max_length=120)

    class Meta:
        db_table = "hiking_destination_alias"
        constraints = [models.UniqueConstraint(
            fields=["destination", "normalized_alias"], name="hiking_unique_destination_alias"
        )]


class DestinationBoundary(SpatialBounds):
    def save(self, *args, **kwargs):
        from shapely.geometry import shape
        fields = kwargs.get("update_fields")
        if fields is None or "geometry" in fields:
            bounds = shape(self.geometry).bounds if self.geometry else (None,) * 4
            self.min_lon, self.min_lat, self.max_lon, self.max_lat = bounds
            if fields is not None:
                kwargs["update_fields"] = set(fields) | {"min_lon", "min_lat", "max_lon", "max_lat"}
        super().save(*args, **kwargs)

    uuid = models.UUIDField(default=uuid4, unique=True)
    destination = models.ForeignKey(Destination, on_delete=models.PROTECT, related_name="boundaries")
    revision = models.PositiveIntegerField()
    geometry = GeoJSONField(kind="boundary", null=True)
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
    response = GeoJSONField(kind="boundary", nested=True)
    published_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table = "hiking_destination_publication"


class Route(CatalogObject):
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
    geometry = GeoJSONField(kind="route")
    elevation_profile = models.JSONField(default=list, blank=True)
    public_waypoints = models.JSONField(default=list, blank=True)
    public_photos = models.JSONField(default=list, blank=True)
    source_activity = models.ForeignKey("hiking_records.HikingActivity", null=True, on_delete=models.SET_NULL, related_name="+")
    source_trim = models.JSONField(default=list, blank=True)
    content_source = models.ForeignKey("self", null=True, on_delete=models.PROTECT, related_name="+")
    demo = models.BooleanField(default=False)
    primary_destination = models.ForeignKey(Destination, null=True, on_delete=models.PROTECT, related_name="+")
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


class RouteVersionFile(models.Model):
    """Immutable files, authorized exclusively through their public version."""

    uuid = models.UUIDField(unique=True)
    version = models.ForeignKey(RouteVersion, on_delete=models.PROTECT, related_name="offline_files")
    bucket = models.CharField(max_length=63)
    final_key = models.CharField(max_length=340)
    path = models.CharField(max_length=120)
    role = models.CharField(max_length=16)
    size = models.PositiveBigIntegerField()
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


class SpatialJob(models.Model):
    kind = models.CharField(max_length=16)
    object_id = models.PositiveBigIntegerField()
    cursor = models.PositiveBigIntegerField(default=0)
    due = models.DateTimeField(db_index=True)
    attempts = models.PositiveIntegerField(default=0)

    class Meta:
        constraints = [models.UniqueConstraint(fields=["kind", "object_id"], name="spatial_job_source")]


class TrackIndex(SpatialBounds):
    """An indexed private revision or public route version, including tracks with zero hits."""
    activity = models.OneToOneField("hiking_records.HikingActivity", null=True, on_delete=models.CASCADE)
    version = models.OneToOneField(RouteVersion, null=True, on_delete=models.CASCADE)
    revision = models.PositiveIntegerField()
    source_hash = models.CharField(max_length=64)
    start_lon = models.FloatField(null=True, db_index=True)
    start_lat = models.FloatField(null=True, db_index=True)
    end_lon = models.FloatField(null=True, db_index=True)
    end_lat = models.FloatField(null=True, db_index=True)
    samples = models.JSONField(default=list)
    assigned = models.UUIDField(null=True, db_index=True)
    infer_primary = models.BooleanField(default=False)
    summary = models.JSONField(default=dict)

    class Meta:
        constraints = [models.CheckConstraint(
            condition=(models.Q(activity__isnull=False, version__isnull=True)
                       | models.Q(activity__isnull=True, version__isnull=False)),
            name="track_index_one_source",
        )]


class TrackPlace(models.Model):
    source = models.ForeignKey(TrackIndex, on_delete=models.CASCADE, related_name="places")
    destination = models.ForeignKey(Destination, on_delete=models.CASCADE)
    boundary = models.ForeignKey(DestinationBoundary, null=True, on_delete=models.CASCADE)
    boundary_revision = models.PositiveIntegerField(null=True)
    start_hit = models.BooleanField()
    end_hit = models.BooleanField()
    via = models.BooleanField()
    primary = models.BooleanField()
    inside_m = models.FloatField()
    coverage_ratio = models.FloatField(null=True)

    class Meta:
        constraints = [models.UniqueConstraint(fields=["source", "destination"], name="one_place_per_track")]


class HikingProfile(models.Model):
    plaza_look = models.JSONField(default=dict, blank=True)
    revision = models.PositiveIntegerField(default=1)
    verified = models.BooleanField(default=False)
    recommended = models.BooleanField(default=False)
    user = models.OneToOneField(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    public_id = models.UUIDField(default=uuid4, unique=True, editable=False)
    nickname = models.CharField(max_length=24, default=random_nickname)
    bio = models.CharField(max_length=120, blank=True)
    is_public = models.BooleanField(default=True)


class HikingFollow(models.Model):
    created_at = models.DateTimeField(auto_now_add=True)
    follower = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    target = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")

    class Meta:
        constraints = [
            models.UniqueConstraint(fields=["follower", "target"], name="unique_hiking_follow"),
            models.CheckConstraint(condition=~models.Q(follower=models.F("target")), name="no_self_hiking_follow"),
        ]


class CommunityAction(models.Model):
    subject = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    actor = models.ForeignKey(settings.AUTH_USER_MODEL, null=True, on_delete=models.SET_NULL, related_name="+")
    kind = models.CharField(max_length=24)
    reason = models.CharField(max_length=500)
    created_at = models.DateTimeField(auto_now_add=True)
    expires = models.DateTimeField(null=True)
    revoked = models.DateTimeField(null=True)

    class Meta:
        indexes = [models.Index(fields=["subject", "kind", "expires"])]


class CommunityReport(models.Model):
    reporter = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    subject = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    category = models.CharField(max_length=20)
    resource = models.CharField(max_length=80)
    reason = models.CharField(max_length=500)
    status = models.CharField(max_length=16, default="pending", db_index=True)
    resolution = models.CharField(max_length=500, blank=True)
    reviewer = models.ForeignKey(settings.AUTH_USER_MODEL, null=True, on_delete=models.SET_NULL, related_name="+")
    created_at = models.DateTimeField(auto_now_add=True)
    closed_at = models.DateTimeField(null=True)


class HikingMedal(models.Model):
    slot = models.PositiveSmallIntegerField(primary_key=True)
    title = models.CharField(max_length=12)
    threshold = models.PositiveIntegerField()
    enabled = models.BooleanField(default=True)


class CatalogStreamPartition(models.Model):
    """Order commits per stripe without serializing unrelated catalog changes."""
    id = models.PositiveSmallIntegerField(primary_key=True)
    # A cursor older than this checkpoint must restart and re-check local IDs.
    floor = models.PositiveBigIntegerField(default=0)
    head = models.PositiveBigIntegerField(default=0)


class CatalogChange(models.Model):
    """Durable public outbox. Never store private data or signed URLs."""
    partition = models.PositiveSmallIntegerField()
    kind = models.CharField(max_length=16)
    target = models.UUIDField()
    operation = models.CharField(max_length=12)
    occurred_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        indexes = [
            models.Index(fields=["partition", "id"], name="hike_catalog_page"),
            models.Index(fields=["kind", "target", "id"], name="hike_catalog_target"),
        ]


class CatalogDelivery(models.Model):
    """One idempotent dispatch record per optional deployment integration."""
    event = models.ForeignKey(CatalogChange, on_delete=models.PROTECT, related_name="deliveries")
    consumer = models.CharField(max_length=64)
    state = models.CharField(max_length=12, default="queued")
    attempts = models.PositiveSmallIntegerField(default=0)
    next_at = models.DateTimeField()
    lease = models.UUIDField(null=True)
    error_code = models.CharField(max_length=64, blank=True)

    class Meta:
        constraints = [models.UniqueConstraint(fields=["event", "consumer"], name="hike_change_consumer")]
        indexes = [models.Index(fields=["state", "next_at"], name="hike_delivery_ready")]


class CatalogRefreshRequest(models.Model):
    request_id = models.UUIDField(unique=True)
    source = models.ForeignKey(CatalogChange, on_delete=models.PROTECT, related_name="refresh_requests")
    issued = models.OneToOneField(CatalogChange, on_delete=models.PROTECT, null=True, related_name="+")
    submitted_by = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.SET_NULL, null=True, related_name="+")
    reviewed_by = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.SET_NULL, null=True, related_name="+")
    state = models.CharField(max_length=12, default="pending")
    created_at = models.DateTimeField(auto_now_add=True)
    reviewed_at = models.DateTimeField(null=True)


class FieldSimulation(models.Model):
    destination = models.OneToOneField(Destination, on_delete=models.CASCADE, related_name="simulation")
    enabled = models.BooleanField(default=False)
    visitors = models.PositiveSmallIntegerField(default=10)
    hikers = models.PositiveSmallIntegerField(default=12)
    teams = models.PositiveSmallIntegerField(default=3)
    anonymous = models.PositiveSmallIntegerField(default=20)
    generation = models.UUIDField(default=uuid4)
    changed_by = models.ForeignKey(settings.AUTH_USER_MODEL, null=True, on_delete=models.SET_NULL)
    heartbeat = models.DateTimeField(null=True)
    message = models.CharField(max_length=250, blank=True)
    # Recovery journal. Only the independent worker writes this field.
    sessions = models.JSONField(default=list)


class FieldActor(models.Model):
    scene = models.ForeignKey(FieldSimulation, on_delete=models.CASCADE)
    slot = models.CharField(max_length=32)
    user = models.OneToOneField(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)

    class Meta:
        constraints = [models.UniqueConstraint(fields=["scene", "slot"], name="unique_field_actor_slot")]


class TeamSimulation(models.Model):
    plan = models.OneToOneField("hiking_plans.Plan", on_delete=models.CASCADE, related_name="simulation")
    enabled = models.BooleanField(default=False)
    mode = models.CharField(max_length=10, default="follow")
    count = models.PositiveSmallIntegerField(default=6)
    speed = models.FloatField(default=1.0)
    dropout = models.BooleanField(default=True)
    generation = models.UUIDField(default=uuid4)
    changed_by = models.ForeignKey(settings.AUTH_USER_MODEL, null=True, on_delete=models.SET_NULL)
    heartbeat = models.DateTimeField(null=True)
    message = models.CharField(max_length=250, blank=True)
    sessions = models.JSONField(default=list)
    # Slots actually enrolled by this run, including members later removed by the leader.
    enrolled = models.JSONField(default=list)


class TeamActor(models.Model):
    scene = models.ForeignKey(TeamSimulation, on_delete=models.CASCADE, related_name="fieldactor_set")
    slot = models.CharField(max_length=32)
    user = models.OneToOneField(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)

    class Meta:
        constraints = [models.UniqueConstraint(fields=["scene", "slot"], name="unique_team_actor_slot")]


class HomeRating(models.Model):
    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    destination = models.ForeignKey(Destination, null=True, on_delete=models.CASCADE)
    route = models.ForeignKey(Route, null=True, on_delete=models.CASCADE)
    stars = models.PositiveSmallIntegerField()
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table = "hiking_home_rating"
        constraints = [
            models.CheckConstraint(condition=models.Q(stars__range=(1, 5)), name="home_rating_stars"),
            models.CheckConstraint(condition=(
                models.Q(destination__isnull=False, route__isnull=True)
                | models.Q(destination__isnull=True, route__isnull=False)
            ), name="home_rating_one_target"),
            models.UniqueConstraint(fields=["destination", "user"], name="home_place_rating_once"),
            models.UniqueConstraint(fields=["route", "user"], name="home_route_rating_once"),
        ]
