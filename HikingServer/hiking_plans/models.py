from uuid import uuid4

from django.conf import settings
from django.db import models


class Plan(models.Model):
    class Visibility(models.TextChoices):
        PRIVATE = "private"
        PUBLIC = "public"
        INVITE = "invite"

    class Lifecycle(models.TextChoices):
        DRAFT = "draft"
        SCHEDULED = "scheduled"
        CONFIRMED = "confirmed"
        CANCELLED = "cancelled"
        COMPLETED = "completed"
        EXPIRED = "expired"

    class JoinState(models.TextChoices):
        OPEN = "open"
        CLOSED = "closed"
        LOCKED = "locked"

    uuid = models.UUIDField(default=uuid4, unique=True)
    code = models.CharField(max_length=6, null=True, unique=True)
    code_expires_at = models.DateTimeField(null=True)
    transfer_to = models.ForeignKey(settings.AUTH_USER_MODEL, null=True, on_delete=models.SET_NULL)
    route_revision = models.PositiveIntegerField(default=0)
    adopted = models.JSONField(default=list)
    attendance = models.JSONField(default=dict)
    map_consent = models.UUIDField(null=True, db_index=True)
    client_uuid = models.UUIDField()
    organizer = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="organized_hikes")
    destination = models.ForeignKey("hiking_routes.Destination", null=True, on_delete=models.PROTECT)
    route_version = models.ForeignKey("hiking_routes.RouteVersion", null=True, on_delete=models.PROTECT)
    title = models.CharField(max_length=60, default="", blank=True)
    intro = models.CharField(max_length=1000, default="", blank=True)
    visibility = models.CharField(max_length=10, choices=Visibility.choices, default=Visibility.PRIVATE)
    lifecycle = models.CharField(max_length=10, choices=Lifecycle.choices, default=Lifecycle.DRAFT)
    join_state = models.CharField(max_length=8, choices=JoinState.choices, default=JoinState.LOCKED)
    revision = models.PositiveBigIntegerField(default=1)
    itinerary_revision = models.PositiveBigIntegerField(default=1)
    starts_at = models.DateTimeField(null=True)
    meet_at = models.DateTimeField(null=True)
    ends_eta = models.DateTimeField(null=True)
    signup_ends_at = models.DateTimeField(null=True)
    timezone = models.CharField(max_length=64, default="Asia/Shanghai")
    min_people = models.PositiveSmallIntegerField(default=1)
    max_people = models.PositiveSmallIntegerField(default=1)
    public_meet_area = models.CharField(max_length=160, default="", blank=True)
    requirements = models.CharField(max_length=1000, default="", blank=True)
    equipment = models.CharField(max_length=1000, default="", blank=True)
    transport_note = models.CharField(max_length=1000, default="", blank=True)
    cancellation_note = models.CharField(max_length=1000, default="", blank=True)
    cost_low_minor = models.PositiveBigIntegerField(null=True)
    cost_high_minor = models.PositiveBigIntegerField(null=True)
    currency = models.CharField(max_length=3, default="", blank=True)
    destination_name_snapshot = models.CharField(max_length=120, default="", blank=True)
    route_title_snapshot = models.CharField(max_length=120, default="", blank=True)
    published_at = models.DateTimeField(null=True)
    confirmed_at = models.DateTimeField(null=True)
    cancelled_at = models.DateTimeField(null=True)
    cancel_reason = models.CharField(max_length=300, default="", blank=True)
    hidden_at = models.DateTimeField(null=True)
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        db_table = "hiking_departure_plan"
        indexes = [
            models.Index(fields=["destination", "starts_at", "id"], name="hike_plan_dest_start_idx"),
            models.Index(fields=["organizer", "updated_at"], name="hike_plan_owner_idx"),
            models.Index(fields=["lifecycle", "meet_at"], name="hike_plan_state_meet_idx"),
            models.Index(fields=["visibility", "lifecycle", "starts_at"], name="hike_plan_discovery_idx"),
        ]
        constraints = [
            models.UniqueConstraint(fields=["organizer", "client_uuid"], name="hike_plan_client_dedup"),
            models.CheckConstraint(
                condition=models.Q(min_people__gte=1, max_people__gte=models.F("min_people")),
                name="hike_plan_headcount_range",
            ),
        ]


class PlanMeeting(models.Model):
    plan = models.OneToOneField(Plan, on_delete=models.CASCADE, related_name="meeting_details")
    lon = models.FloatField(null=True)
    lat = models.FloatField(null=True)
    address = models.CharField(max_length=200, default="", blank=True)
    instructions = models.CharField(max_length=1000, default="", blank=True)
    emergency_guidance = models.CharField(max_length=1000, default="", blank=True)

    class Meta:
        db_table = "hiking_plan_meeting"
        constraints = [
            models.CheckConstraint(
                condition=(models.Q(lon__isnull=True, lat__isnull=True) |
                           models.Q(lon__isnull=False, lon__gte=-180, lon__lte=180,
                                    lat__isnull=False, lat__gte=-90, lat__lte=90)),
                name="hike_plan_valid_meeting",
            ),
        ]


class Participant(models.Model):
    class Status(models.TextChoices):
        PENDING = "pending"
        ACCEPTED = "accepted"
        RECONFIRM = "reconfirm"
        REJECTED = "rejected"
        WITHDRAWN = "withdrawn"
        REMOVED = "removed"
        EXPIRED = "expired"

    uuid = models.UUIDField(default=uuid4, unique=True)
    plan = models.ForeignKey(Plan, on_delete=models.CASCADE, related_name="participants")
    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="hiking_participations")
    status = models.CharField(max_length=12, choices=Status.choices, default=Status.PENDING)
    application_source = models.CharField(max_length=12, default="plan")
    application_expires_at = models.DateTimeField(null=True)
    application_note = models.CharField(max_length=300, default="", blank=True)
    application_revision = models.PositiveBigIntegerField(default=1)
    confirmed_revision = models.PositiveBigIntegerField(null=True)
    decision_reason = models.CharField(max_length=300, default="", blank=True)
    requested_at = models.DateTimeField()
    joined_at = models.DateTimeField(null=True)
    reconfirm_due_at = models.DateTimeField(null=True)
    departed_at = models.DateTimeField(null=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        db_table = "hiking_plan_participant"
        indexes = [
            models.Index(fields=["plan", "status", "reconfirm_due_at"], name="hike_plan_member_state_idx"),
            models.Index(fields=["user", "status", "updated_at"], name="hike_plan_member_user_idx"),
        ]
        constraints = [models.UniqueConstraint(fields=["plan", "user"], name="hike_plan_member_unique")]


class PlanRevision(models.Model):
    plan = models.ForeignKey(Plan, on_delete=models.CASCADE, related_name="revisions")
    revision = models.PositiveBigIntegerField()
    itinerary_revision = models.PositiveBigIntegerField()
    changed_by = models.ForeignKey(settings.AUTH_USER_MODEL, null=True, on_delete=models.SET_NULL)
    changed_at = models.DateTimeField(auto_now_add=True)
    change_reason = models.CharField(max_length=300, default="", blank=True)
    public_diff = models.JSONField(default=dict)
    restricted_diff = models.JSONField(default=dict)

    class Meta:
        db_table = "hiking_plan_revision"
        constraints = [models.UniqueConstraint(fields=["plan", "revision"], name="hike_plan_revision_unique")]


# Register the invitation, moderation, and notification models with Django.
from .extras_models import (  # noqa: E402,F401
    InviteRedemption, PlanAnnouncement, PlanBlock, PlanInvite, PlanNotification, PlanReport,
)


class Outing(models.Model):
    """A solo intention for one destination-local departure day."""
    uuid = models.UUIDField(default=uuid4, unique=True)
    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    destination = models.ForeignKey("hiking_routes.Destination", on_delete=models.CASCADE)
    day = models.DateField()
    departure = models.TimeField(null=True)
    route_version = models.ForeignKey("hiking_routes.RouteVersion", null=True, on_delete=models.SET_NULL)
    note = models.CharField(max_length=200, blank=True)
    visible = models.BooleanField(default=False)
    invites = models.BooleanField(default=False)
    revision = models.PositiveIntegerField(default=1)

    class Meta:
        constraints = [models.UniqueConstraint(fields=["user", "destination", "day"], name="unique_solo_day")]
        indexes = [models.Index(fields=["destination", "day"])]


class OutingInvite(models.Model):
    uuid = models.UUIDField(default=uuid4, unique=True)
    sender = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    recipient = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    target = models.ForeignKey(Outing, null=True, on_delete=models.SET_NULL)
    destination = models.ForeignKey("hiking_routes.Destination", on_delete=models.CASCADE)
    day = models.DateField()
    departure = models.TimeField(null=True)
    room = models.ForeignKey("map_chat.Room", null=True, on_delete=models.CASCADE)
    state = models.CharField(max_length=12, default="pending")
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        indexes = [
            models.Index(fields=["recipient", "state", "day"]),
            models.Index(fields=["destination", "state", "day"], name="outing_dest_state_day"),
            models.Index(fields=["sender", "state", "day"], name="outing_sender_state_day"),
        ]
