from uuid import uuid4

from django.conf import settings
from django.db import models


class PlanInvite(models.Model):
    uuid = models.UUIDField(default=uuid4, unique=True)
    plan = models.ForeignKey("hiking_plans.Plan", on_delete=models.CASCADE)
    issued_by = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    token_hash = models.CharField(max_length=64, unique=True)
    request_hash = models.CharField(max_length=64)
    key_digest = models.CharField(max_length=64)
    expires_at = models.DateTimeField()
    revoked_at = models.DateTimeField(null=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table = "hiking_plan_invite"
        constraints = [models.UniqueConstraint(fields=["plan", "issued_by", "key_digest"], name="hike_invite_request")]


class InviteRedemption(models.Model):
    invite = models.ForeignKey(PlanInvite, on_delete=models.CASCADE, related_name="redemptions")
    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    redeemed_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table = "hiking_plan_invite_redemption"
        constraints = [models.UniqueConstraint(fields=["invite", "user"], name="hike_invite_redemption")]


class PlanAnnouncement(models.Model):
    uuid = models.UUIDField(default=uuid4, unique=True)
    plan = models.ForeignKey("hiking_plans.Plan", on_delete=models.CASCADE)
    author = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    body = models.CharField(max_length=1000)
    key_digest = models.CharField(max_length=64)
    created_at = models.DateTimeField(auto_now_add=True)
    withdrawn_at = models.DateTimeField(null=True)

    class Meta:
        db_table = "hiking_plan_announcement"
        constraints = [models.UniqueConstraint(fields=["plan", "key_digest"], name="hike_announcement_request")]


class PlanNotification(models.Model):
    uuid = models.UUIDField(default=uuid4, unique=True)
    plan = models.ForeignKey("hiking_plans.Plan", on_delete=models.CASCADE)
    recipient = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    kind = models.CharField(max_length=40)
    subject = models.CharField(max_length=36, blank=True)
    plan_revision = models.PositiveIntegerField()
    created_at = models.DateTimeField(auto_now_add=True)
    read_at = models.DateTimeField(null=True)

    class Meta:
        db_table = "hiking_plan_notification"
        constraints = [models.UniqueConstraint(
            fields=["recipient", "plan", "kind", "subject", "plan_revision"], name="hike_plan_notice_event",
        )]
        indexes = [models.Index(fields=["recipient", "-id"], name="hike_plan_notice_recent")]


class PlanBlock(models.Model):
    blocker = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    blocked = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="+")
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table = "hiking_plan_block"
        constraints = [models.UniqueConstraint(fields=["blocker", "blocked"], name="hike_plan_block_pair")]


class PlanReport(models.Model):
    uuid = models.UUIDField(default=uuid4, unique=True)
    plan = models.ForeignKey("hiking_plans.Plan", on_delete=models.CASCADE)
    reporter = models.ForeignKey(settings.AUTH_USER_MODEL, null=True, on_delete=models.SET_NULL, related_name="+")
    category = models.CharField(max_length=32)
    detail = models.CharField(max_length=1000, blank=True)
    state = models.CharField(max_length=12, default="open")
    resolution = models.CharField(max_length=300, blank=True)
    handled_by = models.ForeignKey(settings.AUTH_USER_MODEL, null=True, on_delete=models.SET_NULL, related_name="+")
    handled_at = models.DateTimeField(null=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table = "hiking_plan_report"
        indexes = [models.Index(fields=["state", "-id"], name="hike_plan_report_queue")]
