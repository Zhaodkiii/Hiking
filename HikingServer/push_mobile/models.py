"""Account-installation scoped push state. Private tokens never live on a device profile."""

from uuid import uuid4

from django.conf import settings
from django.db import models

USER = settings.AUTH_USER_MODEL


class Endpoint(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid4, editable=False)
    user = models.ForeignKey(USER, on_delete=models.CASCADE)
    session = models.OneToOneField(
        "accounts.AccountDeviceSession", on_delete=models.CASCADE
    )
    session_version = models.PositiveIntegerField(default=1)
    installation_id = models.UUIDField()
    environment = models.CharField(max_length=16)
    topic = models.CharField(max_length=255)
    token_cipher = models.TextField(blank=True)
    revoke_hash = models.CharField(max_length=64, blank=True, db_index=True)
    token_hmac = models.CharField(max_length=64, null=True)
    token_generation = models.PositiveBigIntegerField(default=0)
    binding_rev = models.PositiveBigIntegerField(default=0)
    registration_rev = models.PositiveBigIntegerField(default=0)
    permission = models.CharField(max_length=32, default="unknown")
    capabilities = models.JSONField(default=dict)
    client_build = models.CharField(max_length=64, blank=True)
    active = models.BooleanField(default=False)
    disabled = models.BooleanField(default=False)
    state = models.CharField(max_length=32, default="unregistered")
    lease_until = models.DateTimeField(null=True)
    observed_at = models.DateTimeField(null=True)
    registered_at = models.DateTimeField(null=True)
    revoked_at = models.DateTimeField(null=True)
    last_seen = models.DateTimeField(auto_now=True)

    class Meta:
        constraints = (
            models.UniqueConstraint(
                fields=["environment", "topic", "token_hmac"], name="push_token_slot"
            ),
        )
        indexes = (
            models.Index(fields=["user", "active", "lease_until"]),
            models.Index(fields=["installation_id", "environment", "active"]),
        )


class Preference(models.Model):
    user = models.OneToOneField(USER, on_delete=models.CASCADE)
    values = models.JSONField(default=dict)
    revision = models.PositiveBigIntegerField(default=0)


class Consent(models.Model):
    user = models.ForeignKey(USER, on_delete=models.CASCADE)
    topic = models.CharField(max_length=32)
    granted = models.BooleanField(default=False)
    revision = models.PositiveBigIntegerField(default=0)
    effective_at = models.DateTimeField(auto_now=True)

    class Meta:
        constraints = (
            models.UniqueConstraint(
                fields=["user", "topic"], name="push_consent_topic"
            ),
        )


class ConsentEvent(models.Model):
    consent = models.ForeignKey(Consent, on_delete=models.CASCADE)
    granted = models.BooleanField()
    revision = models.PositiveBigIntegerField()
    copy_rev = models.CharField(max_length=32)
    source = models.CharField(max_length=64)
    created_at = models.DateTimeField(auto_now_add=True, db_index=True)


class Counter(models.Model):
    user = models.OneToOneField(USER, on_delete=models.CASCADE)
    values = models.JSONField(default=dict)
    revision = models.PositiveBigIntegerField(default=0)
    verified_at = models.DateTimeField(auto_now=True)


class Command(models.Model):
    key = models.CharField(max_length=64, primary_key=True)
    user = models.ForeignKey(USER, on_delete=models.CASCADE)
    digest = models.CharField(max_length=64)
    result = models.JSONField(default=dict)
    expires_at = models.DateTimeField(db_index=True)


class Observation(models.Model):
    event_id = models.UUIDField(primary_key=True, editable=False)
    user = models.ForeignKey(USER, on_delete=models.CASCADE)
    endpoint = models.ForeignKey(Endpoint, null=True, on_delete=models.SET_NULL)
    notice = models.ForeignKey("push_core.Notice", on_delete=models.CASCADE)
    kind = models.CharField(max_length=32)
    at = models.DateTimeField()
    created_at = models.DateTimeField(auto_now_add=True, db_index=True)
    late = models.BooleanField(default=False)


class ActionReceipt(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid4, editable=False)
    delivery = models.ForeignKey("push_core.Delivery", on_delete=models.CASCADE)
    action = models.CharField(max_length=12)
    digest = models.CharField(max_length=64)
    receipt_ref = models.CharField(max_length=64)
    created_at = models.DateTimeField(auto_now_add=True, db_index=True)

    class Meta:
        constraints = (
            models.UniqueConstraint(
                fields=["delivery", "action"], name="push_action_once"
            ),
        )
