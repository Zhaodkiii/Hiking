"""No endpoint, token, payload or user data in the alert channel."""

import logging
from datetime import timedelta
from uuid import uuid4

from django.conf import settings
from django.db import transaction
from django.db.models import Q
from django.utils.timezone import now

from .models import Attempt, Delivery

log = logging.getLogger("push_core.health")


@transaction.atomic
def stop_if_unhealthy(environment, scope, reason):
    from push_admin.common import digest
    from push_admin.models import ActiveRule, Audit

    gate, _ = ActiveRule.objects.select_for_update().get_or_create(
        environment=environment, scope="gate:" + scope
    )
    if not gate.enabled:
        return
    before = digest([scope, True, gate.revision])
    gate.enabled = False
    gate.revision += 1
    gate.save(update_fields=["enabled", "revision", "updated_at"])
    Audit.objects.create(
        environment=environment,
        actor="system",
        request_id=uuid4(),
        action="automatic_stop",
        target=scope,
        reason=reason,
        result=200,
        before=before,
        after=digest([scope, False, gate.revision]),
    )
    log.error("push stopped env=%s scope=%s reason=%s", environment, scope, reason)


def record_failure(delivery, result):
    if result.code == 413 or result.reason in ("BadPayload", "PayloadTooLarge"):
        stop_if_unhealthy(
            delivery.environment, delivery.notice.intent.scene, "invalid_template"
        )
    if result.code == 403 or result.reason in (
        "CredentialUnavailable",
        "ScopeMismatch",
    ):
        recent = Attempt.objects.filter(
            created_at__gte=now() - timedelta(minutes=1),
            delivery__environment=delivery.environment,
        )
        if (
            recent.filter(
                Q(code=403) | Q(reason__in=["CredentialUnavailable", "ScopeMismatch"])
            ).count()
            >= 3
        ):
            stop_if_unhealthy(delivery.environment, "apns", "authentication_failure")


def observe():
    env = settings.PUSH_ENVIRONMENT
    cutoff = now() - timedelta(minutes=5)
    recent = Attempt.objects.filter(created_at__gte=cutoff, delivery__environment=env)
    total = recent.count()
    if (
        total >= 100
        and recent.filter(Q(code__gte=500) | Q(reason="ResponseUnknown")).count()
        / total
        > 0.02
    ):
        log.warning("push provider errors above 2%% env=%s", env)
        for scene in ("operation.campaign", "operation.route"):
            stop_if_unhealthy(env, scene, "provider_degraded")
    if Delivery.objects.filter(
        environment=env, status="waiting", next_at__lte=now() - timedelta(minutes=1)
    ).exists():
        log.warning("push queue overdue env=%s", env)
