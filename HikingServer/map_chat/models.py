from uuid import uuid4

from django.conf import settings
from django.db import models
from django.utils.timezone import now


class Pair(models.Model):
    uuid = models.UUIDField(unique=True, default=uuid4)
    user_low = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    user_high = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    dialogue_opened_at = models.DateTimeField(null=True)
    revision = models.BigIntegerField(default=1)

    class Meta:
        db_table = "map_chat_pair"
        unique_together = [["user_low", "user_high"]]
        indexes = [
            models.Index(fields=["user_high", "id"], name="im_pair_high_id"),
            models.Index(fields=["user_low", "id"], name="im_pair_low_id"),
        ]
        constraints = [
            models.CheckConstraint(
                condition=models.Q(user_low__lt=models.F("user_high")), name="im_pair_valid"
            )
        ]


class Room(models.Model):
    uuid = models.UUIDField(unique=True, default=uuid4)
    type = models.CharField(max_length=16)
    destination = models.OneToOneField(
        "hiking_routes.Destination", on_delete=models.PROTECT, related_name="+", null=True
    )
    plan = models.OneToOneField("hiking_plans.Plan", on_delete=models.PROTECT, related_name="+", null=True)
    pair = models.OneToOneField("Pair", on_delete=models.CASCADE, related_name="+", null=True)
    state = models.CharField(max_length=16)
    timezone = models.CharField(max_length=64)
    revision = models.BigIntegerField(default=1)
    last_seq = models.BigIntegerField(default=0)
    min_after = models.BigIntegerField(default=0)
    member_revision = models.BigIntegerField(default=1)
    image_enabled = models.BooleanField(default=True)
    presence_enabled = models.BooleanField(default=True)
    avatar_enabled = models.BooleanField(default=True)
    operator_disabled = models.BooleanField(default=False)
    reason = models.CharField(max_length=255, null=True)
    until_at = models.DateTimeField(null=True)
    archive_target = models.ForeignKey("Room", on_delete=models.SET_NULL, related_name="+", null=True)
    created_at = models.DateTimeField(default=now)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        db_table = "map_chat_room"
        indexes = [
            models.Index(fields=["state", "updated_at", "id"]),
        ]
        constraints = [
            models.CheckConstraint(
                condition=models.Q(
                    type="destination", destination__isnull=False, plan__isnull=True, pair__isnull=True
                )
                | models.Q(type="team", destination__isnull=True, plan__isnull=False, pair__isnull=True)
                | models.Q(type="direct", destination__isnull=True, plan__isnull=True, pair__isnull=False),
                name="im_room_valid",
            )
        ]


class Author(models.Model):
    public_uuid = models.UUIDField(unique=True, default=uuid4)
    room = models.ForeignKey("Room", on_delete=models.CASCADE, related_name="+")
    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.SET_NULL, related_name="+", null=True)
    privacy_revision = models.BigIntegerField(default=1)
    disabled_at = models.DateTimeField(null=True)

    class Meta:
        db_table = "map_chat_author"
        unique_together = [["room", "user"]]
        indexes = [
            models.Index(fields=["user", "room"]),
        ]


class TeamMember(models.Model):
    room = models.ForeignKey("Room", on_delete=models.CASCADE, related_name="+")
    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    membership_epoch = models.BigIntegerField()
    visible_from_seq = models.BigIntegerField()
    itinerary_revision = models.BigIntegerField()
    joined_at = models.DateTimeField(default=now)
    revoked_at = models.DateTimeField(null=True)
    terminal_readable = models.BooleanField(default=False)

    class Meta:
        db_table = "map_chat_team_member"
        unique_together = [["room", "user"]]
        indexes = [
            models.Index(fields=["user", "revoked_at"]),
        ]


class Inbox(models.Model):
    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    room = models.ForeignKey("Room", on_delete=models.CASCADE, related_name="+")
    last_read_seq = models.BigIntegerField(default=0)
    hidden_until_seq = models.BigIntegerField(null=True)
    muted = models.BooleanField(default=False)
    mute_preference = models.CharField(max_length=8, default="default")
    pinned = models.BooleanField(default=False)
    followed = models.BooleanField(default=False)
    # A delayed place expansion must not replay messages from before subscription.
    subscription_after_seq = models.PositiveBigIntegerField(default=0)
    folder = models.CharField(max_length=16)
    revision = models.BigIntegerField(default=1)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        db_table = "map_chat_inbox"
        unique_together = [["user", "room"]]
        indexes = [
            models.Index(fields=["user", "folder", "pinned", "updated_at", "id"]),
            models.Index(fields=["room", "mute_preference", "id"]),
            models.Index(fields=["room", "followed", "id"]),
        ]


class Place(models.Model):
    uuid = models.UUIDField(unique=True, default=uuid4)
    room = models.ForeignKey("Room", on_delete=models.CASCADE, related_name="+")
    name = models.CharField(max_length=120)
    public_lon = models.FloatField()
    public_lat = models.FloatField()
    state = models.CharField(max_length=16)
    revision = models.BigIntegerField(default=1)
    sort_order = models.IntegerField()

    class Meta:
        db_table = "map_chat_place"
        indexes = [
            models.Index(fields=["room", "state", "sort_order", "id"]),
        ]


class Area(models.Model):
    room = models.ForeignKey("Room", on_delete=models.CASCADE, related_name="+")
    boundary = models.ForeignKey(
        "hiking_routes.DestinationBoundary",
        on_delete=models.PROTECT,
        related_name="+",
    )
    area_key = models.CharField(max_length=64)
    name = models.CharField(max_length=120)
    public_geometry = models.JSONField()
    grid_version = models.IntegerField()
    state = models.CharField(max_length=16)

    class Meta:
        db_table = "map_chat_area"
        unique_together = [["room", "boundary", "area_key"]]


class AreaPlace(models.Model):
    area = models.ForeignKey("Area", on_delete=models.CASCADE, related_name="+")
    place = models.ForeignKey("Place", on_delete=models.CASCADE, related_name="+")

    class Meta:
        db_table = "map_chat_area_place"
        unique_together = [["area", "place"]]


class Message(models.Model):
    uuid = models.UUIDField(unique=True, default=uuid4)
    room = models.ForeignKey("Room", on_delete=models.CASCADE, related_name="+")
    author = models.ForeignKey("Author", on_delete=models.SET_NULL, related_name="+", null=True)
    client_message_id = models.UUIDField()
    request_hash = models.CharField(max_length=64)
    kind = models.CharField(max_length=24)
    schema_version = models.SmallIntegerField(default=1)
    entry_kind = models.CharField(max_length=16)
    body = models.TextField(null=True)
    reply_to = models.ForeignKey("Message", on_delete=models.SET_NULL, related_name="+", null=True)
    topic_place = models.ForeignKey("Place", on_delete=models.SET_NULL, related_name="+", null=True)
    topic_name_snapshot = models.CharField(max_length=120, null=True)
    room_name_snapshot = models.CharField(max_length=160, null=True)
    nickname_snapshot = models.CharField(max_length=128, null=True)
    avatar_asset = models.ForeignKey(
        "file_manager.ManagedFile", on_delete=models.SET_NULL, related_name="+", null=True
    )
    extension = models.JSONField(null=True)
    state = models.CharField(max_length=16)
    version = models.BigIntegerField(default=1)
    publish_seq = models.BigIntegerField(null=True)
    submitted_at = models.DateTimeField(default=now)
    observed_at = models.DateTimeField(null=True)
    published_at = models.DateTimeField(null=True)
    expires_at = models.DateTimeField(null=True)
    removed_at = models.DateTimeField(null=True)
    reason_code = models.CharField(max_length=64, null=True)

    class Meta:
        db_table = "map_chat_message"
        unique_together = [["author", "client_message_id"], ["room", "publish_seq"]]
        indexes = [
            models.Index(fields=["room", "state", "publish_seq"]),
            models.Index(fields=["room", "topic_place", "publish_seq"]),
            models.Index(fields=["room", "kind", "publish_seq"]),
            models.Index(fields=["author", "publish_seq"]),
            models.Index(fields=["reply_to", "publish_seq"]),
            models.Index(fields=["state", "expires_at", "id"]),
            models.Index(fields=["state", "submitted_at", "id"]),
        ]
        constraints = [
            models.CheckConstraint(
                condition=(models.Q(kind="system") | models.Q(author__isnull=False))
                & (
                    ~models.Q(state="published")
                    | models.Q(
                        publish_seq__isnull=False, published_at__isnull=False, expires_at__isnull=False
                    )
                ),
                name="im_message_valid",
            )
        ]


class MessageLocation(models.Model):
    message = models.OneToOneField("Message", on_delete=models.CASCADE, related_name="+")
    state = models.CharField(max_length=20)
    level = models.CharField(max_length=16, null=True)
    area = models.ForeignKey("Area", on_delete=models.SET_NULL, related_name="+", null=True)
    label = models.CharField(max_length=128, null=True)
    boundary = models.ForeignKey(
        "hiking_routes.DestinationBoundary", on_delete=models.PROTECT, related_name="+", null=True
    )
    sampled_at = models.DateTimeField(null=True)
    consent_at = models.DateTimeField(null=True)
    policy_version = models.IntegerField(null=True)

    class Meta:
        db_table = "map_chat_message_location"


class PresenceSnapshot(models.Model):
    message = models.OneToOneField("Message", on_delete=models.CASCADE, related_name="+")
    identity_label = models.CharField(max_length=12)
    sampled_at = models.DateTimeField(null=True)
    boundary = models.ForeignKey(
        "hiking_routes.DestinationBoundary", on_delete=models.PROTECT, related_name="+", null=True
    )
    consent_version = models.IntegerField(null=True)

    class Meta:
        db_table = "map_chat_presence_snapshot"


class TeamPin(models.Model):
    message = models.OneToOneField("Message", on_delete=models.CASCADE, related_name="+")
    source = models.CharField(max_length=16)
    point_cipher = models.BinaryField(null=True)
    key_version = models.IntegerField(null=True)
    label = models.CharField(max_length=128, null=True)
    sampled_at = models.DateTimeField(null=True)
    route_version = models.ForeignKey(
        "hiking_routes.RouteVersion", on_delete=models.PROTECT, related_name="+", null=True
    )
    removed_at = models.DateTimeField(null=True)

    class Meta:
        db_table = "map_chat_team_pin"


class Media(models.Model):
    uuid = models.UUIDField(unique=True, default=uuid4)
    owner = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    room = models.ForeignKey("Room", on_delete=models.CASCADE, related_name="+")
    client_media_id = models.UUIDField()
    message = models.OneToOneField("Message", on_delete=models.CASCADE, related_name="+", null=True)
    source = models.CharField(max_length=16)
    source_file = models.ForeignKey(
        "file_manager.ManagedFile", on_delete=models.SET_NULL, related_name="+", null=True
    )
    display_file = models.ForeignKey(
        "file_manager.ManagedFile", on_delete=models.SET_NULL, related_name="+", null=True
    )
    thumb_file = models.ForeignKey(
        "file_manager.ManagedFile", on_delete=models.SET_NULL, related_name="+", null=True
    )
    object_version = models.CharField(max_length=256, null=True)
    etag = models.CharField(max_length=128, null=True)
    mime = models.CharField(max_length=80)
    width = models.IntegerField(null=True)
    height = models.IntegerField(null=True)
    byte_count = models.BigIntegerField()
    sha256 = models.CharField(max_length=64)
    state = models.CharField(max_length=16)
    phase = models.CharField(max_length=32)
    generation = models.IntegerField(default=1)
    failure_code = models.CharField(max_length=64, null=True)
    expires_at = models.DateTimeField()
    updated_at = models.DateTimeField(auto_now=True)
    source_key = models.CharField(max_length=240)
    display_key = models.CharField(max_length=240)
    thumb_key = models.CharField(max_length=240)

    class Meta:
        db_table = "map_chat_media"
        unique_together = [["owner", "client_media_id"]]
        indexes = [
            models.Index(fields=["state", "expires_at", "id"]),
            models.Index(fields=["phase", "updated_at", "id"]),
        ]


class Event(models.Model):
    room = models.ForeignKey("Room", on_delete=models.CASCADE, related_name="+")
    seq = models.BigIntegerField()
    kind = models.CharField(max_length=48)
    subject_uuid = models.UUIDField()
    subject_version = models.BigIntegerField()
    created_at = models.DateTimeField(default=now)
    dispatch_state = models.CharField(max_length=16)
    attempts = models.IntegerField(default=0)
    next_attempt_at = models.DateTimeField(default=now)
    lease_token = models.UUIDField(null=True)
    lease_until = models.DateTimeField(null=True)

    class Meta:
        db_table = "map_chat_event"
        unique_together = [["room", "seq"]]
        indexes = [
            models.Index(fields=["dispatch_state", "next_attempt_at", "id"]),
            models.Index(fields=["dispatch_state", "lease_until", "id"]),
            models.Index(fields=["created_at", "id"]),
        ]


class Receipt(models.Model):
    result = models.JSONField(null=True)
    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    operation = models.CharField(max_length=80)
    request_uuid = models.UUIDField()
    digest = models.CharField(max_length=64)
    resource_uuid = models.UUIDField(null=True)
    state = models.CharField(max_length=24)
    expires_at = models.DateTimeField()

    class Meta:
        db_table = "map_chat_receipt"
        unique_together = [["user", "operation", "request_uuid"]]
        indexes = [
            models.Index(fields=["expires_at", "id"]),
        ]


class Reaction(models.Model):
    message = models.ForeignKey("Message", on_delete=models.CASCADE, related_name="+")
    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    reaction_key = models.CharField(max_length=32)

    class Meta:
        db_table = "map_chat_reaction"
        unique_together = [["message", "user", "reaction_key"]]


class DmQuota(models.Model):
    pair = models.ForeignKey("Pair", on_delete=models.CASCADE, related_name="+")
    sender = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    used = models.SmallIntegerField(default=0)
    sent_ordinary = models.BooleanField(default=False)
    reserved = models.SmallIntegerField(default=0)
    version = models.BigIntegerField(default=1)

    class Meta:
        db_table = "map_chat_dm_quota"
        unique_together = [["pair", "sender"]]
        constraints = [
            models.CheckConstraint(
                condition=models.Q(used__gte=0, reserved__gte=0, used__lte=3 - models.F("reserved")),
                name="im_dm_quota_valid",
            )
        ]


class DmReservation(models.Model):
    message = models.OneToOneField("Message", on_delete=models.CASCADE, related_name="+")
    pair = models.ForeignKey("Pair", on_delete=models.CASCADE, related_name="+")
    sender = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    state = models.CharField(max_length=12)
    generation = models.BigIntegerField(default=1)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        db_table = "map_chat_dm_reservation"
        indexes = [
            models.Index(fields=["pair", "sender", "state"]),
        ]


class Preferences(models.Model):
    user = models.OneToOneField(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    visibility_revision = models.BigIntegerField(default=1)
    allow_stranger_dm = models.BooleanField(default=True)
    revision = models.BigIntegerField(default=1)
    location_cutoff = models.DateTimeField(null=True)

    class Meta:
        db_table = "map_chat_preferences"


class Block(models.Model):
    uuid = models.UUIDField(unique=True, default=uuid4)
    actor = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    target = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    created_at = models.DateTimeField(default=now)

    class Meta:
        db_table = "map_chat_block"
        unique_together = [["actor", "target"]]
        indexes = [
            models.Index(fields=["target", "actor"]),
        ]
        constraints = [
            models.CheckConstraint(condition=~models.Q(actor=models.F("target")), name="im_block_valid")
        ]


class Deny(models.Model):
    uuid = models.UUIDField(unique=True, default=uuid4)
    actor = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    target = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    created_at = models.DateTimeField(default=now)

    class Meta:
        db_table = "map_chat_deny"
        unique_together = [["actor", "target"]]
        indexes = [
            models.Index(fields=["target", "actor"]),
        ]
        constraints = [
            models.CheckConstraint(condition=~models.Q(actor=models.F("target")), name="im_deny_valid")
        ]


class LocationCleanup(models.Model):
    uuid = models.UUIDField(unique=True, default=uuid4)
    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    room = models.ForeignKey("Room", on_delete=models.CASCADE, related_name="+", null=True)
    cutoff = models.DateTimeField()
    state = models.CharField(max_length=16)
    affected_count = models.IntegerField()
    completed_at = models.DateTimeField(null=True)

    class Meta:
        db_table = "map_chat_location_cleanup"
        indexes = [
            models.Index(fields=["user", "room", "cutoff"]),
        ]


class Report(models.Model):
    uuid = models.UUIDField(unique=True, default=uuid4)
    reporter = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    message_uuid = models.UUIDField()
    category = models.CharField(max_length=32)
    detail = models.TextField(null=True)
    state = models.CharField(max_length=20)
    assigned_to = models.BigIntegerField(null=True)
    resolution = models.CharField(max_length=255, null=True)
    revision = models.BigIntegerField(default=1)
    created_at = models.DateTimeField(default=now)
    handled_at = models.DateTimeField(null=True)

    class Meta:
        db_table = "map_chat_report"
        indexes = [
            models.Index(fields=["reporter", "message_uuid", "category", "state"]),
            models.Index(fields=["state", "created_at", "id"]),
        ]


class Appeal(models.Model):
    uuid = models.UUIDField(unique=True, default=uuid4)
    case = models.ForeignKey("Report", on_delete=models.CASCADE, related_name="+")
    actor = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    reason = models.TextField()
    state = models.CharField(max_length=20)
    created_at = models.DateTimeField(default=now)

    class Meta:
        db_table = "map_chat_appeal"


class Restriction(models.Model):
    uuid = models.UUIDField(unique=True, default=uuid4)
    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    room = models.ForeignKey("Room", on_delete=models.CASCADE, related_name="+", null=True)
    kind = models.CharField(max_length=24)
    starts_at = models.DateTimeField(default=now)
    ends_at = models.DateTimeField(null=True)
    reason = models.CharField(max_length=255)
    operator_id = models.BigIntegerField()
    revision = models.BigIntegerField(default=1)
    revoked_at = models.DateTimeField(null=True)

    class Meta:
        db_table = "map_chat_restriction"
        indexes = [
            models.Index(fields=["user", "room", "kind", "ends_at"]),
        ]


class Audit(models.Model):
    uuid = models.UUIDField(unique=True, default=uuid4)
    actor = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    action = models.CharField(max_length=40)
    subject_uuid = models.UUIDField()
    prior_state = models.CharField(max_length=64, null=True)
    next_state = models.CharField(max_length=64, null=True)
    reason = models.CharField(max_length=255)
    request_id = models.UUIDField()
    created_at = models.DateTimeField(default=now)

    class Meta:
        db_table = "map_chat_audit"
        indexes = [
            models.Index(fields=["subject_uuid", "id"]),
            models.Index(fields=["request_id"]),
        ]


class TrailTeam(models.Model):
    """Optional schedule and live state for the same team shown on the map and calendar."""
    plan = models.OneToOneField("hiking_plans.Plan", on_delete=models.CASCADE, related_name="trail_session")
    day = models.DateField(null=True)
    departure = models.TimeField(null=True)
    expires_at = models.DateTimeField(db_index=True)
    code = models.CharField(max_length=6, null=True, unique=True)
    code_expires_at = models.DateTimeField(null=True)
    transfer_to = models.ForeignKey(settings.AUTH_USER_MODEL, null=True, on_delete=models.SET_NULL)
    route_revision = models.PositiveIntegerField(default=0)
    adopted = models.JSONField(default=list)
    attendance = models.JSONField(default=dict)
    map_consent = models.UUIDField(null=True, db_index=True)


class TrailRequest(models.Model):
    via_map = models.BooleanField(default=False)
    public = models.BooleanField(default=False)
    uuid = models.UUIDField(default=uuid4, unique=True)
    team = models.ForeignKey(TrailTeam, on_delete=models.CASCADE, related_name="applications")
    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    state = models.CharField(max_length=16, default="pending")
    expires_at = models.DateTimeField()

    class Meta:
        unique_together = [["team", "user"]]


class AccountInboxClock(models.Model):
    user = models.OneToOneField(settings.AUTH_USER_MODEL, primary_key=True, on_delete=models.CASCADE, related_name="+")
    revision = models.PositiveBigIntegerField(default=0)
    min_retained = models.PositiveBigIntegerField(default=0)
    counter_rev = models.PositiveBigIntegerField(default=0)

    class Meta:
        db_table = "map_chat_inbox_clock"
        constraints = [
            models.CheckConstraint(
                condition=models.Q(min_retained__lte=models.F("revision")),
                name="im_clock_retention_valid",
            ),
        ]


class InboxChange(models.Model):
    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+", db_index=False)
    revision = models.PositiveBigIntegerField()
    ordinal = models.PositiveIntegerField()
    kind = models.CharField(max_length=16)
    object_id = models.UUIDField(null=True)
    op = models.CharField(max_length=16)
    created_at = models.DateTimeField(default=now)

    class Meta:
        db_table = "map_chat_inbox_change"
        constraints = [
            models.UniqueConstraint(fields=["user","revision","ordinal"],name="im_unique_inbox_change"),
        ]
        indexes = [models.Index(fields=["created_at","id"],name="im_change_expiry")]
