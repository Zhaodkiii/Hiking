"""Isolated notification control plane. Never persist tokens, raw payloads or PII here."""

import uuid
from django.db import models
from django.conf import settings


class Entry(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    environment = models.CharField(max_length=12, db_index=True)
    creator = models.ForeignKey(
        settings.AUTH_USER_MODEL, null=True, on_delete=models.SET_NULL, related_name="+"
    )
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)
    revision = models.PositiveIntegerField(default=1)

    class Meta:
        abstract = True


class Change(Entry):
    """Immutable once submitted. Campaign counters never enter the signed document."""

    kind = models.CharField(max_length=20)
    scope = models.CharField(max_length=150)
    document = models.JSONField(default=dict)
    editors = models.JSONField(default=list)
    digest = models.CharField(max_length=64)
    status = models.CharField(max_length=24, default="draft")
    expires_at = models.DateTimeField(null=True)
    scheduled_at = models.DateTimeField(null=True)
    processed = models.PositiveIntegerField(default=0)
    dispatched = models.PositiveIntegerField(default=0)
    request_count = models.PositiveIntegerField(default=0)
    batches = models.PositiveIntegerField(default=0)
    last_batch = models.DateTimeField(null=True)
    download_hash = models.CharField(max_length=64, blank=True)
    download_until = models.DateTimeField(null=True)

    class Meta:
        indexes = [
            models.Index(fields=["environment", "kind", "status", "scheduled_at"]),
            models.Index(fields=["environment", "kind", "scope", "created_at"]),
        ]


class Review(Entry):
    target = models.ForeignKey(Change, on_delete=models.PROTECT, related_name="reviews")
    digest = models.CharField(max_length=64)
    reason = models.CharField(max_length=300)
    comment = models.CharField(max_length=300, blank=True)
    reviewer = models.ForeignKey(
        settings.AUTH_USER_MODEL, null=True, on_delete=models.SET_NULL, related_name="+"
    )
    expires_at = models.DateTimeField()
    status = models.CharField(max_length=16, default="pending", db_index=True)
    consumed_at = models.DateTimeField(null=True)


class ActiveRule(Entry):
    scope = models.CharField(max_length=150)
    change = models.ForeignKey(Change, on_delete=models.PROTECT, null=True)
    previous = models.ForeignKey(
        Change, on_delete=models.PROTECT, null=True, related_name="+"
    )
    rollout = models.PositiveSmallIntegerField(default=100)
    enabled = models.BooleanField(default=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["environment", "scope"], name="push_admin_rule"
            )
        ]


class Probe(Entry):
    endpoint = models.UUIDField()
    notice = models.UUIDField(null=True)
    nonce = models.UUIDField(unique=True)
    expires_at = models.DateTimeField()
    observation = models.JSONField(default=dict)

    class Meta:
        indexes = [models.Index(fields=["endpoint", "created_at"])]


class Suppression(Entry):
    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    channel = models.CharField(max_length=16)
    reason = models.CharField(max_length=200)
    until = models.DateTimeField()
    released_at = models.DateTimeField(null=True)

    class Meta:
        indexes = [models.Index(fields=["user", "environment", "channel", "until"])]


class Audience(Entry):
    topic = models.CharField(max_length=30)
    filters = models.JSONField(default=dict)
    schedule = models.DateTimeField()
    digest = models.CharField(max_length=64)
    expires_at = models.DateTimeField()
    frozen = models.BooleanField(default=False)


class Member(models.Model):
    audience = models.ForeignKey(
        Audience, on_delete=models.CASCADE, related_name="members"
    )
    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["audience", "user"], name="push_admin_member"
            )
        ]


class RecordRef(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid.uuid4)
    message = models.OneToOneField(
        "notification_center.NotificationMessage",
        on_delete=models.CASCADE,
        related_name="admin_ref",
    )


class WriteReceipt(Entry):
    key = models.UUIDField()
    digest = models.CharField(max_length=64)
    result = models.JSONField(default=dict)

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["environment", "creator", "key"], name="push_admin_receipt"
            )
        ]


class Audit(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid.uuid4)
    environment = models.CharField(max_length=12)
    actor = models.CharField(max_length=32)
    request_id = models.UUIDField(db_index=True)
    action = models.CharField(max_length=60)
    target = models.CharField(max_length=150, blank=True)
    reason = models.CharField(max_length=300, blank=True)
    ticket = models.CharField(max_length=60, blank=True)
    result = models.PositiveSmallIntegerField()
    before = models.CharField(max_length=64, blank=True)
    after = models.CharField(max_length=64, blank=True)
    created_at = models.DateTimeField(auto_now_add=True, db_index=True)
