"""Last-mile checks are performed on live state, regardless of the publishing snapshot."""

from datetime import timedelta
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from django.utils.timezone import now

from .models import Clock, RateSlot


def permitted(notice):
    from hiking_plans.direct_pairs import elapsed
    from hiking_plans.models import OutingInvite, Participant, Plan, PlanAnnouncement
    from hiking_routes.models import HikingFollow
    from map_chat.core import Failure, blocked_ids, get_room, visible_messages
    from map_chat.models import Inbox
    from map_chat.relationships import unrestricted

    source, user = notice.intent, notice.user
    meta, scene = source.meta, source.scene
    if notice.read_at or notice.hidden_at or not user.is_active:
        return "inactive_notice", None
    if source.source_type == "chat":
        try:
            room = get_room(user, meta["room_id"])
        except Failure:
            return "access_revoked", None
        row = Inbox.objects.filter(room=room, user=user).first()
        if (
            not row
            or row.last_read_seq >= meta["publish_seq"]
            or (row.hidden_until_seq or 0) >= meta["publish_seq"]
        ):
            return "already_read", None
        if room.destination_id and (
            row.subscription_after_seq >= meta["publish_seq"]
            or not (row.followed or row.mute_preference in ("notify", "mentions"))
        ):
            return "subscription_changed", None
        if (row.folder == "requests") != (scene == "im.request"):
            return "folder_changed", None
        if (
            room.type == "team"
            and meta.get("membership_epoch") != room.member.membership_epoch
        ):
            return "membership_changed", None
        if (
            not visible_messages(room, user)
            .filter(uuid=source.source_id, author__user__is_active=True)
            .exists()
        ):
            return "message_unavailable", None
        if row.folder == "requests":
            return "", "HK_OPEN"
        action = "HK_READ"
        if room.pair_id and unrestricted(room.pair):
            try:
                get_room(user, room.uuid, write=True)
                action = "HK_CHAT"
            except Failure:
                pass
        return "", action
    if source.source_type in ("plan", "approval", "trail"):
        plan = Plan.objects.filter(uuid=source.source_id, hidden_at=None).first()
        if not plan:
            return "plan_unavailable", None
        owner = plan.organizer_id == user.pk
        member = Participant.objects.filter(plan=plan, user=user)
        if scene == "plan.cancelled":
            return (
                ("", "HK_OPEN")
                if plan.lifecycle == "cancelled"
                else ("event_replaced", None)
            )
        if scene == "trail.ended":
            if plan.lifecycle != "completed":
                return "event_replaced", None
        elif plan.lifecycle not in ("scheduled", "confirmed"):
            return "plan_closed", None
        if not owner and scene not in {
            "plan.removed",
            "plan.application_rejected",
            "trail.removed",
            "trail.rejected",
        }:
            allowed = (
                ("accepted", "reconfirm")
                if scene == "plan.itinerary_changed"
                else ("accepted",)
            )
            if not member.filter(status__in=allowed).exists():
                return "membership_changed", None
        if source.source_type == "approval" and (
            not owner
            or not Participant.objects.filter(
                plan=plan, uuid=meta["subject"], status="pending"
            ).exists()
        ):
            return "already_decided", None
        if scene=="plan.card_reminder":
            from map_chat.models import CardReminder,CardProgress
            from map_chat.collaboration import active
            row=CardReminder.objects.filter(batch_id=meta["subject"],user=user,card__room__plan=plan).first()
            if not row or row.version!=row.card.version or not active(row.card):
                return "card_unavailable",None
            try:
                member=get_room(user,row.card.room.uuid).member
            except Failure:
                return "access_revoked",None
            if member.membership_epoch!=row.membership_epoch:
                return "membership_changed",None
            progress=CardProgress.objects.filter(card=row.card,user=user,version=row.version,membership_epoch=row.membership_epoch).first()
            if progress and (progress.acknowledged_at or (row.card.kind=="checklist" and len(progress.checked_ids)==len(row.card.payload["items"]))):
                return "already_acknowledged",None
        if (
            scene == "plan.announcement"
            and not PlanAnnouncement.objects.filter(
                plan=plan, uuid=meta["subject"], withdrawn_at=None
            ).exists()
        ):
            return "announcement_removed", None
        if (
            scene in {"plan.itinerary_changed", "plan.meet_reminder", "plan.confirmed"}
            and meta["time_rev"] != plan.itinerary_revision
        ):
            return "schedule_changed", None
        if scene == "plan.meet_reminder" and (
            plan.lifecycle != "confirmed"
            or not plan.meet_at
            or plan.meet_at <= now()
            or not owner
            and not member.filter(confirmed_revision=plan.itinerary_revision).exists()
        ):
            return "schedule_changed", None
        if scene == "plan.awaiting_confirmation" and plan.lifecycle != "scheduled":
            return "already_decided", None
        if (
            scene == "plan.underfilled"
            and plan.participants.filter(status="accepted").count() + 1
            >= plan.min_people
        ):
            return "recovered", None
        if scene == "plan.route_unavailable":
            from hiking_plans.presentation import route_available

            if route_available(plan):
                return "recovered", None
        if scene == "trail.applied" and (
            not owner
            or not Participant.objects.filter(
                plan=plan,
                uuid=meta["request_id"],
                status="pending",
                application_expires_at__gt=now(),
            ).exists()
        ):
            return "already_decided", None
        if (
            scene == "trail.transfer_requested"
            and plan.transfer_to_id != user.pk
        ):
            return "transfer_cancelled", None
        if (
            scene == "trail.route_changed"
            and plan.route_revision != meta["route_rev"]
        ):
            return "route_changed", None
    if source.source_type == "invite":
        invite = OutingInvite.objects.filter(
            uuid=source.source_id, state=meta["state"]
        ).first()
        if (
            not invite
            or elapsed(invite)
            or user.pk not in (invite.sender_id, invite.recipient_id)
        ):
            return "invitation_expired", None
        if {invite.sender_id, invite.recipient_id} & blocked_ids(user):
            return "invitation_blocked", None
        if invite.room_id:
            try:
                get_room(user, invite.room.uuid)
            except Failure:
                return "invitation_blocked", None
    if source.source_type == "profile":
        from hiking_routes.profiles import visible_profiles

        if not visible_profiles(user).filter(user_id=source.source_id).exists():
            return "profile_hidden", None
        if (
            int(source.source_id) in blocked_ids(user)
            or not HikingFollow.objects.filter(
                pk=meta["follow_id"], target=user, follower__is_active=True
            ).exists()
        ):
            return "relationship_changed", None
        if (
            scene == "social.mutual"
            and not HikingFollow.objects.filter(
                follower=user, target_id=source.source_id
            ).exists()
        ):
            return "relationship_changed", None
    return "", "HK_OPEN"


def preference_reason(item, prefs, stamp):
    if not prefs.get("push_enabled", True):
        return "account_disabled"
    quiet = prefs["quiet"]
    try:
        local = stamp.astimezone(ZoneInfo(quiet["zone"]))
    except (ZoneInfoNotFoundError, ValueError, KeyError):
        return "invalid_timezone"
    current = local.strftime("%H:%M")
    start, end = quiet["start"], quiet["end"]
    if quiet.get("enabled") and (
        start <= current < end if start < end else current >= start or current < end
    ):
        return "quiet_hours"
    scene = item.scene
    if scene.startswith("operation."):
        if item.meta["topic"] not in prefs["consent_topics"]:
            return "consent_required"
        if not "09:00" <= current < "20:00":
            return "outside_hours"
    topic = {
        "plan": "trip",
        "trail": "trip",
        "outing": "trip",
        "social": "social",
        "system": "system",
    }.get(scene.split(".")[0])
    if scene.startswith("im."):
        topic = {"team": "team", "destination": "place"}.get(
            item.meta.get("room_type"), "chat"
        )
        if scene == "im.request":
            topic = "requests"
        mode = prefs["room_mode"]
        if mode == "mute" or mode == "mentions" and scene != "im.mention":
            return "room_muted"
    if topic and not prefs["topics"].get(topic):
        return "topic_disabled"
    return ""


def reserve_rate(notice, prefs):
    item = notice.intent
    if not item.scene.startswith(("operation.", "im.")):
        return True
    marketing = item.scene.startswith("operation.")
    scope = "marketing" if marketing else "room:" + item.meta["room_id"]
    Clock.objects.select_for_update().get(user_id=notice.user_id)
    slots = RateSlot.objects.filter(user_id=notice.user_id, scope=scope)
    if slots.filter(intent=item).exists():
        return True
    stamp = now()
    if marketing:
        day = stamp.astimezone(ZoneInfo(prefs["quiet"]["zone"])).replace(
            hour=0, minute=0, second=0, microsecond=0
        )
        if (
            slots.filter(created_at__gte=day).exists()
            or slots.filter(created_at__gte=stamp - timedelta(days=7)).count() >= 2
        ):
            return False
    elif slots.filter(created_at__gte=stamp - timedelta(minutes=1)).count() >= 3:
        return False
    RateSlot.objects.create(user_id=notice.user_id, scope=scope, intent=item)
    return True
