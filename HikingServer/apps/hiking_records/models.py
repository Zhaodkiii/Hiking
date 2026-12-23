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
    size_bytes = models.PositiveIntegerField()
    sha256 = models.CharField(max_length=64)
    bucket = models.CharField(max_length=63)
    content_md5 = models.CharField(max_length=24, blank=True)
    generation = models.UUIDField(null=True, blank=True)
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
    verification_due = models.DateTimeField(null=True, db_index=True)
    verification_error = models.CharField(max_length=64, blank=True)
    verification_token = models.UUIDField(null=True, blank=True)
    verification_expires_at = models.DateTimeField(null=True, blank=True)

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


class HikingPhotoAsset(models.Model):
    """One durable processing checkpoint per verified private photo."""

    upload = models.OneToOneField(HikingUploadSession, on_delete=models.CASCADE, related_name="photo_asset")
    state = models.CharField(max_length=16, default="queued")
    display = models.JSONField(null=True)
    thumbnail = models.JSONField(null=True)
    error_code = models.CharField(max_length=64, blank=True)
    attempts = models.PositiveIntegerField(default=0)
    next_at = models.DateTimeField()
    token = models.UUIDField(null=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        indexes = [models.Index(fields=["state", "next_at"], name="hike_photo_asset_due")]


class PendingActivitySnapshot(models.Model):
    """An immutable private manifest, hidden from the change feed until every file is verified."""

    owner = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    activity = models.ForeignKey(HikingActivity, on_delete=models.CASCADE, related_name="pending_snapshots")
    snapshot_uuid = models.UUIDField()
    base_revision = models.PositiveIntegerField()
    request_hash = models.CharField(max_length=64)
    manifest = models.JSONField()
    state = models.CharField(max_length=16, default="pending")
    revision = models.OneToOneField(HikingActivityRevision, null=True, on_delete=models.CASCADE)
    ready_count = models.PositiveIntegerField(default=0)
    total_count = models.PositiveIntegerField(default=0)
    probe_offset = models.PositiveIntegerField(default=0)
    error_code = models.CharField(max_length=64, blank=True)
    token = models.UUIDField(null=True)
    next_at = models.DateTimeField()
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(fields=["activity", "snapshot_uuid"], name="hike_pending_snapshot_unique"),
        ]
        indexes = [models.Index(fields=["state", "next_at"], name="hike_pending_due")]
