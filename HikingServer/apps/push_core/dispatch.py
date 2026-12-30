"""Leased outbox. A crash across the network boundary cannot authorize a blind resend."""

from datetime import timedelta
from random import uniform
from time import monotonic
from uuid import uuid4

from django.conf import settings
from django.db import transaction
from django.db.models import F
from django.utils.timezone import now

from accounts.infrastructure.apns_provider import APNsProvider
from push_mobile import bridge

from .models import Attempt, Delivery, Intent
from .payload import build
from .policy import permitted, preference_reason, reserve_rate

PENDING = ("waiting", "retry_wait")


def outcome(result, number):
    reason = result.reason
    if result.code == 200:
        return "accepted", 0
    if reason == "ResponseUnknown":
        return "unknown", 0
    if number <= 3:
        if result.code >= 500:
            return "retry_wait", (900, 1800, 3600)[number - 1]
        if reason == "TooManyRequests":
            return "retry_wait", (30, 90, 270)[number - 1]
        if reason == "NotWritten":
            return "retry_wait", (2, 10, 30)[number - 1]
    return "failed", 0


def _stop(row, status, reason):
    row.status, row.reason, row.lease_until, row.lease_id = status, reason, None, None
    row.save(
        update_fields=["status", "reason", "updated_at", "lease_until", "lease_id"]
    )


@transaction.atomic
def _prepare(pk, lease):
    from push_admin.bridge import decision, lock_campaign

    # Read only the immutable event before acquiring locks. An operator stopping
    # a campaign already holds the campaign lock when cancelling its deliveries.
    # Revalidate the lease and load current recipient state after any wait.
    item = Intent.objects.filter(
        notice__delivery__pk=pk,
        notice__delivery__status="leased",
        notice__delivery__lease_id=lease,
    ).first()
    if not item:
        return
    if item.source_type == "campaign":
        lock_campaign(item)
    row = (
        Delivery.objects.select_for_update()
        .filter(pk=pk, status="leased", lease_id=lease)
        .first()
    )
    if not row:
        return
    if row.notice.intent_id != item.pk:
        return _stop(row, "cancelled", "event_replaced")
    row.notice.intent = item
    stamp = now()
    if item.expires_at <= stamp:
        return _stop(row, "expired", "expired")
    if not settings.PUSH_EXTERNAL_ENABLED:
        return _stop(row, "suppressed", "channel_disabled")
    if (
        not row.endpoint_id
        or not bridge.endpoints(row.notice.user_id)
        .filter(
            pk=row.endpoint_id,
            token_generation=row.token_generation,
            binding_rev=row.binding_rev,
        )
        .exists()
    ):
        return _stop(row, "cancelled", "binding_changed")
    if (
        row.endpoint.capabilities.get("alert") != "enabled"
        and row.endpoint.capabilities.get("notification_center") != "enabled"
    ):
        return _stop(row, "suppressed", "permission")
    if item.scene == "device.probe":
        # The provider may buffer the alert, but never beyond its test ticket.
        from push_admin.models import Probe

        ticket = Probe.objects.filter(
            notice=row.notice_id, endpoint=row.endpoint_id
        ).first()
        if not ticket or ticket.expires_at <= stamp:
            return _stop(row, "expired", "probe_expired")
    reason, action = permitted(row.notice)
    if reason:
        return _stop(row, "cancelled", reason)
    prefs = bridge.effective(
        row.notice.user_id, item.meta.get("room_id"), endpoint=row.endpoint
    )
    reason = preference_reason(item, prefs, stamp)
    if reason:
        return _stop(row, "suppressed", reason)
    try:
        token = bridge.decrypt_token(row.endpoint)
    except Exception:
        return _stop(row, "failed", "token_unavailable")
    if not reserve_rate(row.notice, prefs):
        return _stop(row, "suppressed", "rate_limit")
    rule = decision(row)
    if rule.get("deny"):
        return _stop(row, "suppressed", rule["deny"])
    counts = (
        bridge.counters(row.notice.user_id)
        if item.scene != "device.probe"
        and row.endpoint.capabilities.get("badge") == "enabled"
        else None
    )
    data = build(row, prefs, rule, counts, action)
    if item.scene == "device.probe":
        data["expires_at"] = min(data["expires_at"], int(ticket.expires_at.timestamp()))
    if rule.get("ttl"):
        data["expires_at"] = min(
            data["expires_at"], int(item.created_at.timestamp()) + int(rule["ttl"])
        )
    if data["expires_at"] <= int(now().timestamp()):
        return _stop(row, "expired", "expired")
    row.category = action
    row.attempts += 1
    row.status = "sending"
    row.save(update_fields=["category", "attempts", "status", "updated_at"])
    attempt = Attempt.objects.create(
        delivery=row, number=row.attempts, apns_id=str(uuid4())
    )
    return attempt, dict(
        device_token=token,
        payload=data,
        apns_id=attempt.apns_id,
        expiration=data["expires_at"],
        environment=row.environment,
        topic=row.endpoint.topic,
        priority=5 if row.notice.group in ("operation", "social") else 10,
        collapse=row.collapse,
    )


@transaction.atomic
def _record(attempt, lease, result, elapsed):
    Attempt.objects.filter(pk=attempt.pk).update(
        code=result.code, reason=result.reason, duration_ms=elapsed
    )
    row = (
        Delivery.objects.select_for_update()
        .filter(
            pk=attempt.delivery_id,
            lease_id=lease,
            attempts=attempt.number,
            status="sending",
        )
        .first()
    )
    if not row:
        return
    status, delay = outcome(result, attempt.number)
    if result.code != 200:
        from .health import record_failure

        record_failure(row, result)
    if (
        result.reason in ("Unregistered", "BadDeviceToken", "DeviceTokenNotForTopic")
        or result.code == 410
    ):
        bridge.invalidate(
            row.endpoint_id, row.token_generation, row.binding_rev, result.timestamp_ms
        )
    if delay:
        row.next_at = now() + timedelta(seconds=delay * uniform(1, 1.15))
        if row.next_at >= row.notice.intent.expires_at:
            status = "expired"
    if status == "accepted":
        row.accepted_at = now()
    row.status, row.reason, row.lease_until, row.lease_id = (
        status,
        result.reason,
        None,
        None,
    )
    row.save(
        update_fields=[
            "status",
            "reason",
            "next_at",
            "accepted_at",
            "lease_until",
            "lease_id",
            "updated_at",
        ]
    )


def process(pk):
    stamp = now()
    lease = uuid4()
    if not Delivery.objects.filter(
        pk=pk,
        environment=settings.PUSH_ENVIRONMENT,
        status__in=PENDING,
        next_at__lte=stamp,
    ).update(
        status="leased",
        lease_id=lease,
        lease_until=stamp + timedelta(seconds=45),
        updated_at=stamp,
    ):
        return False
    prepared = _prepare(pk, lease)
    if not prepared:
        return False
    attempt, request = prepared
    start = monotonic()
    if request["device_token"].startswith("fcm:"):
        from .fcm import FCMProvider

        request["device_token"] = request["device_token"][4:]
        result = FCMProvider.send(**request)
    else:
        result = APNsProvider.send(**request)
    _record(attempt, lease, result, int((monotonic() - start) * 1000))
    return True


def recover():
    stamp = now()
    stale = Delivery.objects.filter(
        environment=settings.PUSH_ENVIRONMENT, lease_until__lt=stamp
    )
    stale.filter(status="leased").update(
        status="waiting", lease_id=None, lease_until=None
    )
    stale.filter(status="sending").update(
        status="unknown", reason="worker_lost", lease_id=None, lease_until=None
    )


def retry(delivery_id):
    return bool(
        Delivery.objects.filter(
            pk=delivery_id,
            environment=settings.PUSH_ENVIRONMENT,
            status="failed",
            reason__in=[
                "NotWritten",
                "token_unavailable",
                "CredentialUnavailable",
                "ChannelDisabled",
            ],
            notice__intent__expires_at__gt=now(),
            notice__hidden_at=None,
            notice__read_at=None,
            endpoint__active=True,
            endpoint__binding_rev=F("binding_rev"),
            endpoint__token_generation=F("token_generation"),
        ).update(status="retry_wait", next_at=now(), updated_at=now(), reason="manual")
    )
