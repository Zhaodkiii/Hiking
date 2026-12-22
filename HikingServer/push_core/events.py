"""Transactional projection and outbox. Only opaque identifiers cross the live channel."""

from datetime import timedelta

from django.conf import settings
from django.db import transaction
from django.utils.timezone import now

from .catalog import HEADLINES, SCENES
from .models import Clock, Delivery, Intent, Notice
from .payload import digest

GROUPS = {
    "im": "chat",
    "plan": "trip",
    "trail": "trip",
    "outing": "trip",
    "account": "system",
    "system": "system",
    "social": "social",
    "operation": "operation",
    "device": "probe",
}
TITLES = {
    "chat": "新消息",
    "requests": "陌生人消息",
    "trip": "队伍与行程",
    "system": "服务通知",
    "social": "互动",
    "operation": "订阅动态",
    "probe": "推送测试",
}
ACTIVE = ("waiting", "retry_wait", "leased")
URGENT = {"E24", "E26", "E29", "E31", "E46", "E47", "E52"}


def watermark(user_id):
    return (
        Clock.objects.filter(user_id=user_id).values_list("seq", flat=True).first() or 0
    )


def _next(user_id):
    clock, _ = Clock.objects.select_for_update().get_or_create(user_id=user_id)
    clock.seq += 1
    clock.save(update_fields=["seq"])
    return clock.seq


def frame(user_id, kind, **data):
    from map_chat.core import send_group

    transaction.on_commit(
        lambda: send_group(f"u.{user_id}", dict(type=kind, **data)), robust=True
    )


@transaction.atomic
def touch(notice, fields):
    row = Notice.objects.select_for_update().get(pk=notice.pk)
    values = (
        fields
        if isinstance(fields, dict)
        else {key: getattr(notice, key) for key in fields}
    )
    if not set(values) <= {"read_at", "hidden_at", "summary", "title", "group"}:
        raise ValueError("unknown projection field")
    for name, value in values.items():
        setattr(row, name, value)
        setattr(notice, name, value)
    row.revision += 1
    row.seq = _next(row.user_id)
    row.save(update_fields=[*values, "revision", "seq", "updated_at"])
    notice.seq, notice.revision = row.seq, row.revision
    if row.read_at or row.hidden_at:
        Delivery.objects.filter(notice=row, status__in=ACTIVE).update(
            status="cancelled", reason="already_handled"
        )
    frame(
        row.user_id,
        "notice.removed" if row.hidden_at else "counter.changed",
        event_ref=str(row.id),
        change_rev=str(row.seq),
    )
    return row


def lane_for(notice):
    if SCENES[notice.intent.scene].code in URGENT:
        return "urgent"
    if notice.group in ("chat", "requests"):
        return "chat"
    if notice.group in ("operation", "social"):
        return "bulk"
    return "transactional"


def _schedule(notice, endpoint):
    item = notice.intent
    rule = SCENES[item.scene]
    due = item.created_at
    bucket = ""
    silent = False
    window = {
        "im.direct": 15,
        "im.team": 30,
        "im.place": 120,
        "im.reply": 30,
        "im.request": 30,
        "social.followed": 600,
        "social.mutual": 600,
    }.get(item.scene, 30 if rule.mode == "合并" else 0)
    if window:
        scope = item.meta.get("room_id") or item.source_id
        bucket = digest(endpoint.id, endpoint.binding_rev, item.scene, scope)
        preceding = Delivery.objects.filter(
            endpoint=endpoint,
            collapse=bucket,
            created_at__gte=due - timedelta(seconds=window),
        ).exclude(status__in=("cancelled", "suppressed", "expired"))
        pending = preceding.filter(status="waiting")
        if item.scene == "im.direct":
            first = preceding.filter(silent=False).order_by("-created_at").first()
            if first:
                silent = True
                due = first.created_at + timedelta(seconds=window)
                pending = pending.filter(silent=True)
            else:
                pending = pending.none()
        else:
            due = pending.order_by("next_at").values_list(
                "next_at", flat=True
            ).first() or due + timedelta(seconds=window)
        pending.update(status="superseded", reason="merged")
    if notice.group in ("chat", "requests"):
        due = max(due, item.created_at + timedelta(milliseconds=800))
    due = min(due, item.expires_at - timedelta(seconds=1))
    return Delivery.objects.create(
        notice=notice,
        endpoint=endpoint,
        lane=lane_for(notice),
        binding_rev=endpoint.binding_rev,
        token_generation=endpoint.token_generation,
        environment=endpoint.environment,
        next_at=due,
        collapse=bucket,
        silent=silent,
    )


@transaction.atomic
def emit(
    scene,
    *,
    key,
    user_id,
    source_type,
    source_id,
    revision="1",
    meta=None,
    title="",
    summary="",
    endpoint_id=None,
    expires_at=None,
):
    """key identifies one semantic occurrence. Source text, locations and tokens stay in the source."""
    from push_mobile.bridge import effective
    from push_mobile.models import Consent, Endpoint

    from .policy import preference_reason

    spec = SCENES[scene]
    if spec.mode not in ("即时", "合并", "仅站内", "需订阅") or scene in (
        "membership.lifecycle",
        "social.interaction",
    ):
        raise ValueError("inactive_scene")
    meta = dict(meta or {})
    if scene.startswith("operation."):
        topic = scene.split(".")[1]
        if not Consent.objects.filter(
            user_id=user_id, topic=topic, granted=True
        ).exists():
            return None
        meta["topic"] = topic
    if scene == "device.probe" and not endpoint_id:
        raise ValueError("single_endpoint_required")
    group = "requests" if scene == "im.request" else GROUPS[scene.split(".")[0]]
    stamp = now()
    deadline = stamp + timedelta(seconds=spec.ttl)
    if expires_at:
        deadline = min(deadline, expires_at)
    # Opaque references only. The worker never needs source message contents.
    if any(
        k
        not in {
            "room_id",
            "room_type",
            "publish_seq",
            "membership_epoch",
            "plan_notice_id",
            "decision_actor_id",
            "time_rev",
            "subject",
            "state",
            "request_id",
            "route_rev",
            "follow_id",
            "campaign_id",
            "topic",
            "route_id",
            "route_kind",
            "action",
            "public_id",
            "plan_id",
        }
        for k in meta
    ):
        raise ValueError("unregistered metadata")
    # Recipient metadata (permission epoch, primary reason) must never be shared.
    intent, _ = Intent.objects.get_or_create(
        key=digest(scene, key, user_id),
        defaults={
            "source_type": source_type,
            "source_id": str(source_id),
            "scene": scene,
            "revision": str(revision),
            "meta": meta,
            "created_at": stamp,
            "expires_at": deadline,
        },
    )
    existing = Notice.objects.filter(intent=intent, user_id=user_id).first()
    if existing:
        return existing
    notice = Notice.objects.create(
        user_id=user_id,
        intent=intent,
        group=group,
        seq=_next(user_id),
        title=(title or HEADLINES.get(scene, TITLES[group]))[:80],
        summary=(summary or spec.copy)[:200],
    )
    targets = Endpoint.objects.filter(
        user_id=user_id,
        active=True,
        disabled=False,
        lease_until__gt=stamp,
        environment=settings.PUSH_ENVIRONMENT,
        topic=settings.APNS_TOPIC,
        session__status="active",
        session__user_id=user_id,
        user__is_active=True,
    )
    if endpoint_id:
        targets = targets.filter(pk=endpoint_id)
    remote = spec.ttl and (
        spec.mode != "仅站内"
        or scene in ("im.request", "im.place", "system.announcement")
    )
    # Never release an event that happened during quiet hours after the window ends.
    reason = (
        preference_reason(intent, effective(user_id, meta.get("room_id")), stamp)
        if remote
        else "in_app_only"
    )
    devices = list(targets) if not reason else []
    if not devices:
        Delivery.objects.create(
            notice=notice,
            environment=settings.PUSH_ENVIRONMENT,
            status="suppressed",
            reason=reason or "no_endpoint",
        )
    for endpoint in devices:
        _schedule(notice, endpoint)
    if group != "probe":
        data = dict(
            event_ref=str(notice.pk),
            route_ref=notice.route_ref,
            scene=scene,
            group=group,
            change_rev=str(notice.seq),
        )
        if meta.get("room_id"):
            data["room_id"] = str(meta["room_id"])
        frame(user_id, "counter.changed" if reason else "notice.changed", **data)
    return notice


@transaction.atomic
def cancel(source_type, source_id, *, scene=None, user_id=None, reason="superseded"):
    rows = Delivery.objects.filter(
        status__in=(*ACTIVE, "superseded") if source_type == "chat" else ACTIVE,
        notice__intent__source_type=source_type,
        notice__intent__source_id=str(source_id),
    )
    if scene:
        rows = rows.filter(notice__intent__scene=scene)
    if user_id:
        rows = rows.filter(notice__user_id=user_id)
    if source_type != "chat":
        rows.update(status="cancelled", reason=reason)
        return
    # A superseded item is still a fallback while its summary window is open.
    # Withdrawals and reads remove that item from the candidate set as well.
    for row in rows.select_for_update().order_by("pk"):
        if row.status == "waiting" and row.collapse and not row.attempts:
            previous = (
                Delivery.objects.select_for_update()
                .filter(
                    endpoint_id=row.endpoint_id,
                    binding_rev=row.binding_rev,
                    token_generation=row.token_generation,
                    collapse=row.collapse,
                    silent=row.silent,
                    next_at=row.next_at,
                    status="superseded",
                    reason="merged",
                    attempts=0,
                    notice__read_at=None,
                    notice__hidden_at=None,
                    notice__intent__expires_at__gt=now(),
                )
                .order_by("-created_at", "-pk")
                .first()
            )
            if previous:
                previous.status, previous.reason = "waiting", ""
                previous.save(update_fields=["status", "reason", "updated_at"])
        row.status, row.reason, row.lease_id, row.lease_until = (
            "cancelled",
            reason,
            None,
            None,
        )
        row.save(
            update_fields=["status", "reason", "lease_id", "lease_until", "updated_at"]
        )
