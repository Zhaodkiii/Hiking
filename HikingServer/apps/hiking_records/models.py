from uuid import uuid4

from django.conf import settings
from django.db import models

from hiking_routes.geo_store import GeoJSONField


class HikingActivity(models.Model):
    """Owner and current head of a private activity history."""

    uuid = models.UUIDField(unique=True)
    owner = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    activity_type = models.CharField(max_length=32, blank=True, default="")
    started_at = models.DateTimeField(null=True, blank=True)
    ended_at = models.DateTimeField(null=True, blank=True)
    reference_activity_uuid = models.UUIDField(null=True, blank=True)
    reference_version_id = models.UUIDField(null=True, blank=True)
    plan_uuid = models.UUIDField(null=True, blank=True)
    destination_id = models.UUIDField(null=True, blank=True)
    assignment_boundary_id = models.UUIDField(null=True, blank=True)
    destination_assignment = models.CharField(max_length=12, default="pending")
    status = models.CharField(max_length=16, default="draft")
    sync_revision = models.PositiveIntegerField(default=0)
    live_session = models.UUIDField(null=True, blank=True, db_index=True)
    live_team_session = models.UUIDField(null=True, blank=True, db_index=True)
    live_summary = models.JSONField(default=dict, blank=True)
    live_at = models.DateTimeField(null=True, blank=True, db_index=True)
    deleted_at = models.DateTimeField(null=True, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        db_table = "hiking_activity"
        indexes = [models.Index(fields=["owner", "started_at", "id"], name="hike_owner_started_idx")]


class HikingUploadSession(models.Model):
    class Purpose(models.TextChoices):
        TRACK = "activity_track"
        PHOTO = "activity_photo"

    uuid = models.UUIDField(default=uuid4, unique=True)
    owner = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    activity = models.ForeignKey(HikingActivity, on_delete=models.CASCADE, related_name="uploads")
    client_file_uuid = models.UUIDField()
    file_uuid = models.UUIDField(default=uuid4, unique=True)
    purpose = models.CharField(max_length=24, choices=Purpose.choices)
    mime_type = models.CharField(max_length=32)
    size_bytes = models.PositiveBigIntegerField()
    sha256 = models.CharField(max_length=64)
    bucket = models.CharField(max_length=63)
    content_md5 = models.CharField(max_length=24, blank=True)
    final_key = models.CharField(max_length=255, unique=True)
    file = models.OneToOneField(
        "file_manager.ManagedFile",
        on_delete=models.RESTRICT,
        null=True,
        blank=True,
        related_name="hiking_upload",
    )
    created_at = models.DateTimeField(auto_now_add=True)
    ready_at = models.DateTimeField(null=True, blank=True)
    processed_metadata = models.JSONField(default=dict, blank=True)

    class Meta:
        db_table = "hiking_upload_session"
        constraints = [
            models.UniqueConstraint(
                fields=["owner", "client_file_uuid"], name="hiking_unique_client_file"
            ),
        ]


class HikingSyncState(models.Model):
    owner = models.OneToOneField(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, primary_key=True)
    change_cursor = models.PositiveBigIntegerField(default=0)

    class Meta:
        db_table = "hiking_sync_state"


class HikingActivityRevision(models.Model):
    activity = models.ForeignKey(HikingActivity, on_delete=models.CASCADE, related_name="revisions")
    owner = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    revision = models.PositiveIntegerField()
    base_revision = models.PositiveIntegerField()
    snapshot_uuid = models.UUIDField(null=True, blank=True)
    change_cursor = models.PositiveBigIntegerField()
    kind = models.CharField(max_length=8, choices=[("upsert", "Upsert"), ("delete", "Delete")])
    manifest = models.JSONField()
    manifest_hash = models.CharField(max_length=64)
    track_upload = models.ForeignKey(HikingUploadSession, on_delete=models.RESTRICT, null=True, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table = "hiking_activity_revision"
        constraints = [
            models.UniqueConstraint(fields=["activity", "revision"], name="hiking_unique_activity_revision"),
            models.UniqueConstraint(fields=["activity", "snapshot_uuid"], name="hiking_unique_activity_snapshot"),
            models.UniqueConstraint(fields=["owner", "change_cursor"], name="hiking_unique_owner_cursor"),
        ]
        indexes = [
            models.Index(fields=["activity", "change_cursor"], name="hiking_activity_cursor_idx"),
        ]


class HikingRevisionFile(models.Model):
    revision = models.ForeignKey(HikingActivityRevision, on_delete=models.CASCADE, related_name="revision_files")
    upload = models.ForeignKey(HikingUploadSession, on_delete=models.RESTRICT)

    class Meta:
        db_table = "hiking_revision_file"
        constraints = [
            models.UniqueConstraint(fields=["revision", "upload"], name="hiking_unique_revision_file"),
        ]


class HikingIdempotencyReceipt(models.Model):
    owner = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    operation = models.CharField(max_length=25)
    key_digest = models.CharField(max_length=64)
    request_hash = models.CharField(max_length=64)
    response = GeoJSONField(kind="route", nested=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table = "hiking_idempotency_receipt"
        constraints = [
            models.UniqueConstraint(fields=["owner", "operation", "key_digest"], name="hiking_unique_idempotency_key"),
        ]


class CrewReplay(models.Model):
    """Opt-in, short lived playback copy. One immutable grant per recording."""
    direct = models.JSONField(default=dict, db_default={})
    sample_count = models.PositiveIntegerField(default=0, db_default=0)
    last_stamp = models.FloatField(default=0, db_default=0)
    finished_at = models.DateTimeField(null=True, db_index=True)
    archived = models.BooleanField(default=False, db_default=False)
    activity = models.OneToOneField(HikingActivity, on_delete=models.CASCADE, related_name="crew_replay")
    member = models.ForeignKey("map_chat.TeamMember", on_delete=models.CASCADE)
    epoch = models.BigIntegerField()
    itinerary = models.BigIntegerField()
    grant = models.UUIDField()
    nickname = models.CharField(max_length=120)
    look = models.JSONField(default=dict)
    samples = models.BinaryField(default=bytes)
    markers = models.JSONField(default=list)
    version = models.PositiveIntegerField(default=0)
    finished = models.BooleanField(default=False)
    revoked = models.BooleanField(default=False)
    expires = models.DateTimeField(db_index=True)


class CrewChunk(models.Model):
    replay = models.ForeignKey(CrewReplay, related_name="chunks", on_delete=models.CASCADE)
    end = models.FloatField()
    samples = models.BinaryField()

    class Meta:
        constraints = [models.UniqueConstraint(fields=["replay", "end"], name="crew_unique_end")]
