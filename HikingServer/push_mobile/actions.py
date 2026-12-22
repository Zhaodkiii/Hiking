"""Resolve only signed or stored references, always against current domain permissions."""

from base64 import urlsafe_b64encode
from datetime import timedelta
from types import SimpleNamespace
from uuid import UUID

from cryptography.fernet import Fernet, InvalidToken
from django.conf import settings
from django.db.models import F, Q
from django.utils.timezone import now

from accounts.services.device_login_service import DeviceLoginService
from hiking_plans.extras_models import PlanNotification
from hiking_plans.models import OutingInvite, Plan
from hiking_plans.outings import excluded
from hiking_plans.presentation import ACTIVE_TRIPS, can_read, effective_lifecycle
from hiking_routes.models import HikingFollow
from map_chat.core import Failure, get_room, visible_messages
from map_chat.models import Inbox, Room
from map_chat.relationships import unrestricted
from push_core.models import Delivery, Notice

from .bridge import counters, endpoints
from .devices import installation
from .http import (
    Problem,
    date,
    digest,
    fields,
    limit,
    missing,
    require,
    scope_key,
    signed,
    unsign,
    uuid,
)
from .models import ActionReceipt


def _chat(user, intent):
    if not settings.IM_ENABLED or DeviceLoginService.is_device_account(user=user):
        missing()
    try:
        room = get_room(user, intent.meta["room_id"])
    except Failure:
        missing()
    row = Inbox.objects.filter(user=user, room=room).first()
    if not row or (
        room.plan_id
        and room.member.membership_epoch != intent.meta.get("membership_epoch")
    ):
        missing()
    msg = (
        visible_messages(room, user)
        .filter(uuid=intent.source_id, publish_seq=intent.meta["publish_seq"])
        .first()
    )
    return room, row, msg


def _route(kind, id, rev, fallback="center", anchor=None):
    result = {
        "target": {"kind": kind, "id": str(id)},
        "latest_rev": str(rev),
        "fallback": fallback,
        "expires_at": (now() + timedelta(minutes=10)).isoformat(),
    }
    if anchor:
        result["anchor"] = anchor
    return result


def _reminder_cipher(request):
    # Fernet includes an authenticated creation timestamp. A session-specific
    # key prevents another installation or a re-login from opening old links.
    return Fernet(
        urlsafe_b64encode(bytes.fromhex(digest("alarm-route", scope_key(request))))
    )


def resolve(request, data):
    fields(data, "route_ref intent installation_id")
    installation(request, data["installation_id"])
    require(data["intent"] in ("open", "inspect"))
    ref = data["route_ref"]
    require(isinstance(ref, str) and 0 < len(ref) <= 4096)
    user = request.user
    if ref.startswith("r_") and len(ref) == 121:
        try:
            packed = _reminder_cipher(request).decrypt(
                (ref[2:] + "=").encode(), ttl=91 * 86400
            )
        except InvalidToken:
            missing()
        if len(packed) != 24:
            missing()
        plan = (
            confirmed(user)
            .filter(
                uuid=UUID(bytes=packed[:16]),
                itinerary_revision=int.from_bytes(packed[16:], "big"),
            )
            .first()
        )
        if not plan:
            missing()
        return _route("plan", plan.uuid, plan.revision, "plans")
    n = (
        Notice.objects.select_related("intent")
        .filter(
            user=user,
            hidden_at=None,
            route_ref=ref,
            created_at__gte=now() - timedelta(days=90),
        )
        .first()
    )
    if not n:
        missing()
    return destination(user, n)


def destination(user, n):
    intent = n.intent
    kind, source = intent.source_type, intent.source_id
    if kind == "chat":
        room, row, msg = _chat(user, intent)
        target = "requests" if row.folder == "requests" else "chat"
        return _route(
            target,
            room.uuid,
            room.revision,
            "inbox",
            (
                {"message_ref": str(msg.uuid), "publish_seq": str(msg.publish_seq)}
                if msg
                else None
            ),
        )
    if kind == "trail":
        # A private on-trail team uses room membership, not published plan access.
        # Approval/transfer links must be rechecked against the exact pending command.
        plan = (
            Plan.objects.select_related("trail_session")
            .filter(uuid=source, hidden_at=None, trail_session__isnull=False)
            .first()
        )
        if (
            plan
            and settings.IM_ENABLED
            and settings.IM_TRAIL_TEAMS
            and not DeviceLoginService.is_device_account(user=user)
        ):
            team = plan.trail_session
            room_id = (
                Room.objects.filter(plan=plan).values_list("uuid", flat=True).first()
            )
            try:
                room = get_room(user, room_id)
            except Failure:
                room = None
            active = plan.lifecycle == "confirmed" and team.expires_at > now()
            if (
                room
                and intent.scene == "trail.applied"
                and not (
                    active
                    and plan.organizer_id == user.pk
                    and team.applications.filter(
                        uuid=intent.meta.get("request_id"),
                        state="pending",
                        expires_at__gt=now(),
                    ).exists()
                )
            ):
                room = None
            if (
                room
                and intent.scene == "trail.transfer_requested"
                and (not active or team.transfer_to_id != user.pk)
            ):
                room = None
            if room:
                return _route("trail", plan.uuid, room.member_revision, "plans")
    if kind in ("plan", "approval"):
        plan = Plan.objects.filter(
            uuid=source, hidden_at=None, trail_session=None
        ).first()
        if (
            plan
            and plan.lifecycle == "cancelled"
            and intent.scene == "plan.cancelled"
            and can_read(plan, user)
        ):
            recovery = PlanNotification.objects.filter(
                pk=intent.meta.get("plan_notice_id"),
                plan=plan,
                recipient=user,
                kind="cancelled",
            ).first()
            if recovery:
                return _route(
                    "plan",
                    plan.uuid,
                    plan.revision,
                    "plans",
                    {"notice_id": str(recovery.uuid)},
                )
        if (
            plan
            and plan.lifecycle not in ("cancelled", "draft", "expired")
            and can_read(plan, user)
        ):
            owner = plan.organizer_id == user.pk
            if owner and kind == "approval":
                stamp = now()
                pending = plan.participants.filter(
                    uuid=intent.meta.get("subject"),
                    status="pending",
                    application_revision=plan.itinerary_revision,
                )
                if (
                    effective_lifecycle(plan, stamp) not in ACTIVE_TRIPS
                    or (plan.starts_at and plan.starts_at <= stamp)
                    or not pending.exists()
                ):
                    return _route("plan", plan.uuid, plan.revision, "plans")
            if owner or (
                kind != "approval"
                and plan.participants.filter(
                    user=user, status__in=("accepted", "reconfirm")
                ).exists()
            ):
                return _route(kind, plan.uuid, plan.revision, "plans")
    if kind == "invite":
        invite = OutingInvite.objects.filter(
            Q(recipient=user) | Q(sender=user),
            uuid=source,
            destination__status="published",
            recipient__is_active=True,
            sender__is_active=True,
        ).first()
        if invite and not {invite.sender_id, invite.recipient_id}.intersection(
            excluded(user)
        ):
            return _route("invite", invite.uuid, n.revision, "inbox")
    if kind == "profile":
        if not (
            source.isdigit()
            and int(source) not in excluded(user)
            and HikingFollow.objects.filter(
                follower_id=source, target=user, follower__is_active=True
            ).exists()
        ):
            missing()
        from hiking_routes.profiles import visible_profiles

        public = visible_profiles(user).filter(user_id=source).first()
        if not public:
            missing()
        return _route(kind, public.public_id, n.revision, "home")
    route_id = (
        intent.meta.get("route_id")
        if kind == "campaign"
        else source if kind == "route" else None
    )
    if route_id and intent.expires_at > now():
        from hiking_routes.services import published_routes

        route = published_routes().filter(uuid=uuid(route_id)).first()
        if route:
            return _route("route", route.uuid, n.revision, "home")
    if n.group == "probe":
        return _route("settings", n.id, n.revision, "home")
    return _route("service", n.id, n.revision, anchor={"notice_id": str(n.id)})


def _receipt(row):
    return {
        "operation_id": str(row.pk),
        "result": "succeeded",
        "receipt_ref": row.receipt_ref,
        "retryable": False,
    }


def status(request, data, id):
    fields(data)
    ep = endpoints(request.user.pk).filter(session=request.install).first()
    if not ep:
        missing()
    row = ActionReceipt.objects.filter(
        pk=id,
        delivery__endpoint=ep,
        delivery__binding_rev=ep.binding_rev,
        delivery__notice__user=request.user,
    ).first()
    if not row:
        missing()
    _chat(request.user, row.delivery.notice.intent)
    return _receipt(row)


def action(request, data):
    from map_chat.urls import run

    kind = data.get("action")
    require(kind in ("reply", "read"))
    fields(
        data,
        "action_ref action" + (" client_message_id text" if kind == "reply" else ""),
    )
    require(isinstance(data["action_ref"], str) and 0 < len(data["action_ref"]) <= 48)
    ep = endpoints(request.user.pk).filter(session=request.install).first()
    if not ep:
        missing()
    delivery = (
        Delivery.objects.select_for_update()
        .select_related("notice__intent")
        .filter(
            action_ref=data["action_ref"],
            endpoint=ep,
            binding_rev=ep.binding_rev,
            token_generation=ep.token_generation,
            notice__user=request.user,
            notice__intent__source_type="chat",
            status="accepted",
        )
        .first()
    )
    if (
        not delivery
        or delivery.category not in ("HK_READ", "HK_CHAT")
        or (kind == "reply" and delivery.category != "HK_CHAT")
    ):
        missing()
    room, row, msg = _chat(request.user, delivery.notice.intent)
    fingerprint = digest("action", data)
    old = ActionReceipt.objects.filter(delivery=delivery, action=kind).first()
    if old:
        if old.digest != fingerprint:
            raise Problem("KEY_REUSED", 409, "已执行该动作")
        return _receipt(old)
    intent = delivery.notice.intent
    if min(intent.expires_at, delivery.created_at + timedelta(minutes=15)) <= now():
        raise Problem("ACTION_EXPIRED", 410, "请重新打开对话")
    if (
        not msg
        or row.folder != "main"
        or (row.hidden_until_seq or 0) >= msg.publish_seq
    ):
        missing()
    if kind == "reply":
        if (
            not settings.IM_TEXT_ENABLED
            or room.type != "direct"
            or not unrestricted(room.pair)
        ):
            missing()
        require(isinstance(data["text"], str) and data["text"].strip())
        client_id = str(uuid(data["client_message_id"]))
        limit("reply", request.user.pk, 60)
        source = SimpleNamespace(
            user=request.user,
            method="POST",
            headers={"Idempotency-Key": client_id},
            path=f"/api/v1/hiking/map-chat/rooms/{room.uuid}/messages/",
        )
        result = run(
            "send",
            source,
            {"kind": "text", "body": data["text"], "client_message_id": client_id},
            room_id=room.uuid,
        )
        receipt = (result[0] if isinstance(result, tuple) else result)["message_id"]
    else:
        from map_chat.rooms import handle

        handle(
            "setThread",
            request,
            {"read_through": str(msg.publish_seq)},
            room_id=room.uuid,
        )
        receipt = str(msg.uuid)
    record = ActionReceipt.objects.create(
        delivery=delivery, action=kind, digest=fingerprint, receipt_ref=receipt
    )
    return dict(**_receipt(record), counters=counters(request.user.pk))


def confirmed(user):
    return Plan.objects.filter(
        Q(organizer=user)
        | Q(
            participants__user=user,
            participants__status="accepted",
            participants__confirmed_revision=F("itinerary_revision"),
        ),
        hidden_at=None,
        trail_session=None,
        lifecycle="confirmed",
    ).distinct()


def reminders(request, data):
    fields(data, "", "cursor horizon_days")
    days = str(data.get("horizon_days", "30"))
    require(
        days.isascii() and days.isdigit() and len(days) <= 2 and 1 <= int(days) <= 90
    )
    user = request.user
    stamp = now()
    old = {}
    owner = scope_key(request)
    cursor = data.get("cursor", "")
    page = None
    if cursor:
        if cursor.startswith("page."):
            expected, horizon, started, stamp_key, reference = unsign(
                "alarm_page", cursor[5:], 3600
            )
            page = (date(stamp_key), uuid(reference))
            stamp = date(started)
        else:
            expected, horizon, old = unsign("alarms", cursor, 90 * 86400)
        if owner != expected or horizon != days:
            raise Problem("CURSOR_EXPIRED", 410, "请重新加载行程提醒")
    rows = (
        confirmed(user)
        .filter(meet_at__gt=stamp, meet_at__lte=stamp + timedelta(days=int(days)))
        .order_by("meet_at", "uuid")
    )
    retained = (
        {
            str(key): str(rev)
            for key, rev in rows.filter(uuid__in=old.keys()).values_list(
                "uuid", "itinerary_revision"
            )
        }
        if old
        else {}
    )
    if page:
        moment, ref = page
        rows = rows.filter(Q(meet_at__gt=moment) | Q(meet_at=moment, uuid__gt=ref))
    batch = list(rows[:31])
    following = None
    if len(batch) > 30:
        batch = batch[:30]
        last = batch[-1]
        following = "page." + signed(
            "alarm_page",
            [owner, days, stamp.isoformat(), last.meet_at.isoformat(), str(last.uuid)],
        )
    items = []
    seen = {}
    routes = _reminder_cipher(request)
    for plan in batch:
        key = str(plan.uuid)
        rev = str(plan.itinerary_revision)
        seen[key] = rev
        payload = plan.uuid.bytes + plan.itinerary_revision.to_bytes(8, "big")
        ref = "r_" + routes.encrypt(payload).decode("ascii").rstrip("=")
        items.append(
            {
                "plan_ref": key,
                "title": plan.title,
                "time_rev": rev,
                "meet_at": plan.meet_at.isoformat(),
                "zone": plan.timezone,
                "slots": ["local_2h", "server_24h"],
                "state": "confirmed",
                "route_ref": ref,
            }
        )
    removed = [
        {"plan_ref": k, "time_rev": v} for k, v in old.items() if retained.get(k) != v
    ]
    return {
        "items": items,
        "removed": removed,
        "next_cursor": following,
        "sync_cursor": signed("alarms", [owner, days, seen]),
    }
