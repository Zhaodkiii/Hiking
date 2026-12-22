"""Small public boundary used by publishers, delivery workers and reporting."""

from datetime import timedelta

from cryptography.fernet import Fernet
from django.conf import settings
from django.contrib.auth import get_user_model
from django.db import transaction
from django.db.models import Count, Exists, F, OuterRef, Q, Subquery
from django.utils.timezone import now

from .models import Consent, Counter, Endpoint, Preference

PERMITTED = ("authorized", "provisional", "ephemeral")
TOPICS = {
    "chat": True,
    "team": True,
    "trip": True,
    "place": False,
    "requests": False,
    "social": False,
    "system": False,
}
ROOM_MODES = {
    "default": "inherit",
    "mute": "mute",
    "notify": "all",
    "mentions": "mentions",
}


def endpoints(user_id=None):
    rows = Endpoint.objects.filter(
        active=True,
        disabled=False,
        user__is_active=True,
        session__status="active",
        session__user_id=F("user_id"),
        session__session_version=F("session_version"),
        session__trusted_device__is_revoked=False,
        environment=settings.PUSH_ENVIRONMENT,
        topic=settings.APNS_TOPIC,
        permission__in=PERMITTED,
        lease_until__gt=now(),
        token_hmac__isnull=False,
    ).exclude(token_cipher="")
    return rows if user_id is None else rows.filter(user_id=user_id)


def decrypt_token(endpoint):
    return (
        Fernet(settings.PUSH_ENDPOINT_KEY)
        .decrypt(endpoint.token_cipher.encode())
        .decode()
    )


@transaction.atomic
def revoke_bindings(*, state="revoked", **scope):
    from push_core.models import Delivery

    if not scope:
        raise ValueError("Revocation scope required")
    rows = Endpoint.objects.select_for_update().filter(**scope)
    targets = list(rows.values_list("pk", flat=True))
    if targets:
        Endpoint.objects.filter(pk__in=targets).update(
            active=False,
            state=state,
            token_hmac=None,
            token_cipher="",
            revoked_at=now(),
        )
        Delivery.objects.filter(
            endpoint_id__in=targets,
            status__in=["waiting", "ready", "retry_wait", "leased"],
        ).update(status="cancelled", reason="binding_revoked")


@transaction.atomic
def invalidate(endpoint_id, generation, binding_rev, timestamp_ms=None):
    ep = (
        Endpoint.objects.select_for_update()
        .filter(
            pk=endpoint_id,
            active=True,
            token_generation=generation,
            binding_rev=binding_rev,
        )
        .first()
    )
    if not ep:
        return False
    if (
        timestamp_ms
        and ep.registered_at
        and int(ep.registered_at.timestamp() * 1000) > int(timestamp_ms)
    ):
        return False
    revoke_bindings(pk=ep.pk, state="invalid" if timestamp_ms else "quarantined")
    return True


def effective(user_id, room_id=None, *, endpoint=None, device_id=None):
    from map_chat.models import Inbox

    values = (
        Preference.objects.filter(user_id=user_id)
        .values_list("values", flat=True)
        .first()
        or {}
    )
    result = {
        "push_enabled": True,
        "badge_enabled": True,
        "sound": True,
        "preview": "generic",
        "in_app_banner": True,
        "in_app_sound": False,
        "in_app_haptic": False,
        "in_app_detail": False,
        "quiet": {
            "enabled": False,
            "start": "22:00",
            "end": "08:00",
            "zone": "Asia/Shanghai",
        },
    }
    # Installation switches cannot change behaviour on other devices.
    from .http import digest

    overrides = values.pop("_devices", {})
    if endpoint:
        device_id = endpoint.installation_id
    result.update(values)
    if device_id:
        result.update(overrides.get(digest("device", str(device_id).lower()), {}))
    result["topics"] = {**TOPICS, **values.get("topics", {})}
    result["timezone"] = result["quiet"]["zone"]
    result["consent_topics"] = list(
        Consent.objects.filter(user_id=user_id, granted=True).values_list(
            "topic", flat=True
        )
    )
    result["room_mode"] = "all"
    if room_id:
        row = (
            Inbox.objects.filter(user_id=user_id, room__uuid=room_id)
            .select_related("room", "room__destination")
            .first()
        )
        if row:
            mode = ROOM_MODES.get(row.mute_preference, "mute")
            result["room_mode"] = (
                ("mute" if row.muted else "all") if mode == "inherit" else mode
            )
            if (
                row.folder == "requests"
                and mode == "inherit"
                and result["topics"]["requests"]
            ):
                result["room_mode"] = "all"
            if (
                row.room.destination_id
                and mode in {"all", "mentions"}
                and "place" not in values.get("topics", {})
            ):
                result["topics"]["place"] = True
    return result


def _chat_totals(user):
    """Count indexed visible ranges instead of rendering previews, profiles and images."""
    from hiking_plans.models import Participant
    from map_chat.core import blocked_ids
    from map_chat.models import Deny, Inbox, Message, TeamMember

    # Match map_chat.core.get_room and visible_messages without per-row reads.
    visible = Message.objects.filter(
        room_id=OuterRef("room_id"), state="published", expires_at__gt=now()
    )
    public = visible.exclude(author__user_id__in=blocked_ids(user))
    rows = Inbox.objects.filter(
        Q(muted=False) | Q(folder="requests"), user=user
    ).exclude(room__state="closed")
    main = requests = 0
    for kind, msgs in (("direct", visible), ("destination", public), ("team", public)):
        qs = rows.filter(room__type=kind)
        if kind == "direct":
            pair = Q(
                room__pair__user_low=user, room__pair__user_high__is_active=True
            ) | Q(room__pair__user_high=user, room__pair__user_low__is_active=True)
            denied = Deny.objects.filter(
                Q(
                    actor_id=OuterRef("room__pair__user_low_id"),
                    target_id=OuterRef("room__pair__user_high_id"),
                )
                | Q(
                    actor_id=OuterRef("room__pair__user_high_id"),
                    target_id=OuterRef("room__pair__user_low_id"),
                )
            )
            qs = qs.filter(pair, ~Exists(denied))
        elif kind == "team":
            members = TeamMember.objects.filter(
                room_id=OuterRef("room_id"),
                user=user,
                revoked_at=None,
                itinerary_revision=OuterRef("room__plan__itinerary_revision"),
            )
            accepted = Participant.objects.filter(
                user=user,
                status="accepted",
                plan_id=OuterRef("room__plan_id"),
                confirmed_revision=OuterRef("room__plan__itinerary_revision"),
            )
            terminal = Q(
                room__plan__lifecycle__in=("completed", "cancelled", "expired")
            )
            qs = (
                qs.filter(room__plan__hidden_at=None, room__plan__max_people__gte=2)
                .exclude(room__plan__lifecycle="draft")
                .filter(
                    (terminal & Exists(members.filter(terminal_readable=True)))
                    | (~terminal & (Q(room__plan__organizer=user) | Exists(accepted)))
                )
            )
            qs = qs.annotate(min_seq=Subquery(members.values("visible_from_seq")[:1]))
            msgs = msgs.filter(publish_seq__gte=OuterRef("min_seq"))
        else:
            qs = qs.filter(
                Q(room__destination__status="published")
                | Q(
                    room__destination__status="merged",
                    room__state="archived",
                    room__operator_disabled=False,
                )
            )
        qs = qs.filter(
            Q(hidden_until_seq=None)
            | Exists(msgs.filter(publish_seq__gt=OuterRef("hidden_until_seq")))
        )
        unread = msgs.filter(publish_seq__gt=OuterRef("last_read_seq")).exclude(
            author__user=user
        )
        totals = unread.order_by().values("room_id").annotate(n=Count("pk")).values("n")
        for folder, total in qs.annotate(total=Subquery(totals)).values_list(
            "folder", "total"
        ):
            if folder == "requests":
                requests += total or 0
            elif folder == "main":
                main += total or 0
    return main, requests


def service_rows(user_id):
    from push_core.models import Notice

    return Notice.objects.filter(
        user_id=user_id,
        created_at__gte=now() - timedelta(days=90),
        group__in=["trip", "system", "social", "operation"],
    )


@transaction.atomic
def counters(user_id):
    from hiking_plans.models import Participant
    from map_chat.inbox_sync import outing_service
    from map_chat.models import TrailRequest

    clock, _ = Counter.objects.select_for_update().get_or_create(user_id=user_id)
    user = get_user_model().objects.get(pk=user_id)
    m, r = _chat_totals(user)
    p = (outing_service(user) or {}).get("pending", 0)
    p += Participant.objects.filter(
        plan__organizer=user,
        plan__hidden_at=None,
        plan__lifecycle__in=["scheduled", "confirmed"],
        status="pending",
    ).count()
    p += TrailRequest.objects.filter(
        team__plan__organizer=user, state="pending", expires_at__gt=now()
    ).count()
    n = service_rows(user_id).filter(read_at=None, hidden_at=None).count()
    values = {"chat_main": m, "requests": r, "service_unread": n, "pending": p}
    if values != clock.values:
        clock.revision += 1
        clock.values = values
        clock.save()
    return dict(
        **values, counter_rev=str(clock.revision), verified_at=now().isoformat()
    )


def cleanup():
    from .models import ActionReceipt, Command, ConsentEvent, Observation

    stamp = now()
    for model, cutoff in [(Observation, 30), (ConsentEvent, 365), (ActionReceipt, 30)]:
        model.objects.filter(created_at__lt=stamp - timedelta(days=cutoff)).delete()
    Command.objects.filter(expires_at__lt=stamp).delete()
    revoke_bindings(lease_until__lte=stamp, active=True, state="expired")
    Endpoint.objects.filter(state="quarantined", lease_until__lte=stamp).update(
        token_hmac=None, state="expired"
    )


def account_event(user_id, scene, key):
    from uuid import uuid4

    from push_core.events import emit

    return emit(
        scene, key=key, user_id=user_id, source_type="service", source_id=uuid4()
    )


@transaction.atomic
def erase_account(user_id):
    from push_core.models import Clock, Intent, Notice

    from .models import Command

    revoke_bindings(user_id=user_id)
    Intent.objects.filter(
        pk__in=Notice.objects.filter(user_id=user_id).values("intent_id")
    ).delete()
    for model in (Endpoint, Preference, Consent, Counter, Command, Clock):
        model.objects.filter(user_id=user_id).delete()


def visible_plan_notices(user):
    """Use one hide/undo projection, independent of plan read or approval state."""
    from django.db.models import BigIntegerField
    from django.db.models.fields.json import KeyTextTransform
    from django.db.models.functions import Cast

    from hiking_plans.extras_models import PlanNotification
    from push_core.models import Notice

    hidden = (
        Notice.objects.filter(
            user=user,
            group="trip",
            hidden_at__isnull=False,
            intent__source_type__in=("plan", "approval"),
        )
        .annotate(
            source=Cast(
                KeyTextTransform("plan_notice_id", "intent__meta"), BigIntegerField()
            )
        )
        .filter(source__isnull=False)
        .values("source")
    )
    return PlanNotification.objects.filter(
        recipient=user, created_at__gte=now() - timedelta(days=90)
    ).exclude(pk__in=hidden)
