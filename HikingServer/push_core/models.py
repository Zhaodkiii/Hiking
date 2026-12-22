"""HK-30. A durable event, its recipient projection, and one attempt history per installation."""

import secrets
import uuid

from django.conf import settings
from django.db import models
from django.utils.timezone import now


def opaque_ref():
    return secrets.token_urlsafe(24)


class Clock(models.Model):
    user = models.OneToOneField(
        settings.AUTH_USER_MODEL, on_delete=models.CASCADE, primary_key=True
    )
    seq = models.PositiveBigIntegerField(default=0)


class Intent(models.Model):
    id = models.UUIDField(default=uuid.uuid4, primary_key=True)
    key = models.CharField(max_length=191, unique=True)
    scene = models.CharField(max_length=64, db_index=True)
    source_type = models.CharField(max_length=32)
    source_id = models.CharField(max_length=80)
    revision = models.CharField(max_length=64)
    meta = models.JSONField(default=dict)
    created_at = models.DateTimeField(default=now, db_index=True)
    expires_at = models.DateTimeField(db_index=True)

    class Meta:
        indexes = [models.Index(fields=["source_type", "source_id"])]


class Notice(models.Model):
    id = models.UUIDField(default=uuid.uuid4, primary_key=True)
    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    intent = models.ForeignKey(Intent, on_delete=models.CASCADE)
    group = models.CharField(max_length=16)
    title = models.CharField(max_length=80)
    summary = models.CharField(max_length=200)
    route_ref = models.CharField(max_length=48, default=opaque_ref, unique=True)
    revision = models.PositiveBigIntegerField(default=1)
    seq = models.PositiveBigIntegerField()
    read_at = models.DateTimeField(null=True)
    hidden_at = models.DateTimeField(null=True)
    created_at = models.DateTimeField(default=now)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(fields=["user", "intent"], name="push_projection"),
            models.UniqueConstraint(fields=["user", "seq"], name="push_cursor"),
        ]
        indexes = [models.Index(fields=["user", "group", "created_at"])]


class Delivery(models.Model):
    id = models.UUIDField(default=uuid.uuid4, primary_key=True)
    notice = models.ForeignKey(Notice, on_delete=models.CASCADE)
    endpoint = models.ForeignKey(
        "push_mobile.Endpoint", null=True, on_delete=models.SET_NULL
    )
    binding_rev = models.PositiveBigIntegerField(default=0)
    token_generation = models.PositiveBigIntegerField(default=0)
    category = models.CharField(max_length=16, default="HK_OPEN")
    action_ref = models.CharField(max_length=48, default=opaque_ref, unique=True)
    claimed_at = models.DateTimeField(null=True)
    status = models.CharField(max_length=24, default="waiting")
    reason = models.CharField(max_length=100, blank=True)
    environment = models.CharField(max_length=12)
    lane = models.CharField(max_length=16, default="transactional")
    attempts = models.PositiveSmallIntegerField(default=0)
    next_at = models.DateTimeField(default=now)
    accepted_at = models.DateTimeField(null=True)
    created_at = models.DateTimeField(default=now)
    updated_at = models.DateTimeField(auto_now=True)
    lease_until = models.DateTimeField(null=True)
    lease_id = models.UUIDField(null=True)
    collapse = models.CharField(max_length=64, blank=True, db_index=True)
    silent = models.BooleanField(default=False)

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["notice", "endpoint", "binding_rev"], name="push_slot"
            )
        ]
        indexes = [
            models.Index(fields=["environment", "status", "next_at"]),
            models.Index(fields=["environment", "lane", "status", "next_at"]),
        ]


class Attempt(models.Model):
    id = models.UUIDField(default=uuid.uuid4, primary_key=True)
    delivery = models.ForeignKey(Delivery, on_delete=models.CASCADE)
    number = models.PositiveSmallIntegerField()
    apns_id = models.CharField(max_length=40)
    code = models.PositiveSmallIntegerField(default=0)
    reason = models.CharField(max_length=100, blank=True)
    created_at = models.DateTimeField(default=now)
    duration_ms = models.PositiveIntegerField(default=0)

    class Meta:
        constraints = [
            models.UniqueConstraint(fields=["delivery", "number"], name="push_attempt")
        ]


class PlaceFanout(models.Model):
    """Chunked expansion of place subscriptions, with insertion high-water mark."""

    message = models.OneToOneField(
        "map_chat.Message", primary_key=True, on_delete=models.CASCADE
    )
    upper = models.PositiveBigIntegerField()
    cursor = models.PositiveBigIntegerField(default=0)
    done = models.BooleanField(default=False, db_index=True)
    created_at = models.DateTimeField(default=now)


class RateSlot(models.Model):
    """Persistent account/campaign frequency ledger shared by every device."""

    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    intent = models.ForeignKey(Intent, on_delete=models.CASCADE)
    scope = models.CharField(max_length=80)
    created_at = models.DateTimeField(default=now)

    class Meta:
        constraints = [
            models.UniqueConstraint(fields=["user", "intent"], name="push_rate_slot")
        ]
        indexes = [models.Index(fields=["user", "scope", "created_at"])]


class ReminderJob(models.Model):
    """Each schedule revision has one remote slot per eligible member."""

    plan = models.ForeignKey("hiking_plans.Plan", on_delete=models.CASCADE)
    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    time_rev = models.PositiveBigIntegerField()
    slot = models.CharField(max_length=12, default="server_24h")
    trigger_utc = models.DateTimeField()
    expires_at = models.DateTimeField()
    state = models.CharField(max_length=16, default="pending")
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["plan", "user", "time_rev", "slot"], name="push_plan_slot"
            )
        ]
        indexes = [models.Index(fields=["state", "trigger_utc"])]
