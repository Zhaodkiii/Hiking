"""Shared policies, room-ordered events and post-commit invalidations."""

from datetime import timedelta
from urllib.parse import urlsplit
from uuid import uuid4

from asgiref.sync import async_to_sync
from channels.layers import get_channel_layer
from django.conf import settings
from django.db import transaction
from django.db.models import F, Q
from django.utils.module_loading import import_string
from django.utils.timezone import now

from .photo_timing import mark as photo_mark
from .models import (
    Author,
    Block,
    Deny,
    Event,
    Inbox,
    Message,
    Pair,
    Preferences,
    Restriction,
    Room,
    TeamMember,
)


class Failure(Exception):
    def __init__(self, code, status, details):
        self.code, self.status, self.details = code, status, details


def fail(code, status=400, **details):
    raise Failure(code, status, details)


def name(user):
    if not user or not user.is_active:
        return "已注销"
    profile = getattr(user, "hikingprofile", None)
    return profile.nickname if profile else "徒步者"


def author_for(room, user):
    return Author.objects.get_or_create(room=room, user=user)[0]


def public_avatar(user):
    """Resolve the same short-lived avatar for an author and their direct thread."""
    if not settings.IM_AVATAR_RESOLVER:
        from accounts.avatars import public
        return public(user)
    if not user or not user.is_active:
        return {}
    avatar = import_string(settings.IM_AVATAR_RESOLVER)(user)
    if not avatar:
        return {}
    try:
        url, expiry = avatar
        parts = urlsplit(url)
        issued = now()
        if (
            url.startswith("https://")
            and parts.hostname
            and parts.username is None
            and parts.password is None
            and not parts.fragment
            and "\\" not in url
            and not any(c.isspace() for c in url)
            and issued < expiry <= issued + timedelta(minutes=5)
        ):
            return dict(avatar_url=url, avatar_expires_at=expiry)
    except (ValueError, TypeError, AttributeError):
        pass
    return {}


def avatar_page(users, *, viewer=None):
    users = list(users)
    if settings.IM_AVATAR_RESOLVER:
        return {u.pk: public_avatar(u) for u in set(users) if u}
    from accounts.avatars import public_many
    portraits = public_many(users)
    if viewer is None:
        return portraits
    # A missing signed URL can also mean a transient failure. Never substitute
    # a model for an existing upload, even when the image service is offline.
    from accounts.avatars import AvatarProfile
    from hiking_routes.profiles import visible_profiles
    from hiking_routes.models import HikingProfile

    missing = {u.pk for u in users if u and u.is_active} - portraits.keys()
    if not missing:
        return portraits
    manual = AvatarProfile.objects.filter(current__isnull=False).values("user_id")
    allowed = visible_profiles(viewer).values("user_id")
    rows = HikingProfile.objects.filter(user_id__in=missing).exclude(user_id__in=manual)
    rows = rows.filter(Q(user_id=viewer.pk) | Q(user_id__in=allowed)).exclude(plaza_look={})
    for uid, look in rows.values_list("user_id", "plaza_look"):
        if look:
            portraits[uid] = dict(avatar_look=look, avatar_expires_at=now()+timedelta(seconds=180))
    return portraits


def public_author(author, portraits=None):
    avatar = public_avatar(author.user) if portraits is None else portraits.get(author.user_id, {})
    return dict(id=str(author.public_uuid), name=name(author.user), **avatar)


def prefs(user):
    return Preferences.objects.get_or_create(user=user)[0]


def bump_visibility(user):
    record = prefs(user)
    Preferences.objects.filter(pk=record.pk).update(visibility_revision=F("visibility_revision") + 1)
    record.refresh_from_db()
    notify_user(user.pk, "permission.changed", visibility_revision=record.visibility_revision)
    return record.visibility_revision


def blocked_ids(user):
    return (
        set(Block.objects.filter(actor=user).values_list("target_id", flat=True))
        | set(Deny.objects.filter(actor=user).values_list("target_id", flat=True))
        | set(Deny.objects.filter(target=user).values_list("actor_id", flat=True))
    )


def denied(user, peer):
    return Deny.objects.filter(Q(actor=user, target=peer) | Q(actor=peer, target=user)).exists()


def other(pair, user):
    if user.pk == pair.user_low_id:
        return pair.user_high
    if user.pk == pair.user_high_id:
        return pair.user_low
    fail("ROOM_NOT_FOUND", 404)


def restrictions(user, room):
    return Restriction.objects.filter(
        Q(room=None) | Q(room=room),
        Q(ends_at=None) | Q(ends_at__gt=now()),
        user=user,
        revoked_at=None,
        starts_at__lte=now(),
    ).values_list("kind", flat=True)


def validate_write(room, user):
    if room.state != "open" or room.operator_disabled:
        fail("ROOM_READ_ONLY", 403)
    kinds = set(restrictions(user, room))
    if kinds & {"room_mute", "global_mute"}:
        fail("MUTED", 403)
    if room.type == "direct":
        peer = other(room.pair, user)
        from .relationships import can_receive
        if "direct" in kinds or not can_receive(room.pair, peer):
            fail("CONTACT_UNAVAILABLE", 403)


def get_room(user, room_id, *, write=False, lock=False):
    rooms = Room.objects
    if lock:
        pair_id = rooms.filter(uuid=room_id).values_list("pair_id", flat=True).first()
        if pair_id:
            Pair.objects.select_for_update().get(pk=pair_id)
        rooms = rooms.select_for_update()
    room = rooms.filter(uuid=room_id).first()
    if not room or room.state == "closed":
        fail("ROOM_NOT_FOUND", 404)
    if room.type == "destination":
        archived = (room.state=="archived" and room.destination.status=="merged" and
                    not room.operator_disabled and Inbox.objects.filter(user=user,room=room).exists())
        if room.destination.status != "published" and not archived:
            fail("ROOM_NOT_FOUND", 404)
    elif room.type == "direct":
        peer = other(room.pair, user)
        if not peer.is_active or denied(user, peer):
            fail("CONTACT_UNAVAILABLE", 403)
    elif room.type == "team":
        plan = room.plan
        from hiking_plans.presentation import effective_lifecycle
        if write and effective_lifecycle(plan, now()) != plan.lifecycle:
            fail("TEAM_ENDED", 409)
        member = TeamMember.objects.filter(user=user, room=room, revoked_at=None).first()
        terminal = plan.lifecycle in ("completed", "cancelled", "expired")
        if (
            not member
            or plan.hidden_at
            or plan.lifecycle == "draft"
            or plan.max_people < 2
            or member.itinerary_revision != plan.itinerary_revision
            or (terminal and (not member.terminal_readable or write))
            or (
                not terminal
                and user.pk != plan.organizer_id
                and not plan.participants.filter(
                    user=user, status="accepted", confirmed_revision=plan.itinerary_revision
                ).exists()
            )
        ):
            fail("TEAM_ACCESS_REVOKED", 403)
        room.member = member
    if write:
        validate_write(room, user)
    return room


def _message_visibility(user, *, direct):
    from .models import MessageFlag
    hidden = MessageFlag.objects.filter(user=user, kind="hidden").values("message_id")
    qs = Message.objects.filter(state="published", expires_at__gt=now()).exclude(pk__in=hidden)
    if not direct:
        qs = qs.exclude(author__user_id__in=blocked_ids(user))
    return qs


def visible_destination_messages(user):
    return _message_visibility(user, direct=False).filter(
        room__type="destination", room__state__in=["open", "read_only"], room__destination__status="published"
    )


def visible_messages(room, user):
    qs = _message_visibility(user, direct=room.type == "direct").filter(room=room)
    if room.type == "team":
        m = TeamMember.objects.filter(user=user, room=room, revoked_at=None).first()
        if not m:
            return qs.none()
        qs = qs.filter(publish_seq__gte=m.visible_from_seq)
    return qs.select_related("author__user__hikingprofile", "room", "topic_place", "reply_to")


def inbox_for(room, user, folder="main"):
    return Inbox.objects.get_or_create(user=user, room=room, defaults={"folder": folder})[0]


def send_group(group, data):
    async_to_sync(get_channel_layer().group_send)(group, {"type": "im.frame", "payload": data})


def notify_room(room, kind, **data):
    data.update(type=kind, room_id=str(room.uuid))
    transaction.on_commit(lambda: send_group(f"r.{room.uuid}", data), robust=True)


def notify_user(user_id, event_type, **data):
    from .journal import record

    record(user_id, event_type, data.get("room_id"))
    data.update(type=event_type)
    transaction.on_commit(lambda: send_group(f"u.{user_id}", data), robust=True)


def dispatch(event_id):
    """Lease before I/O. A lost worker leaves a recoverable database entry."""
    start = now()
    token = uuid4()
    events = Event.objects.filter(pk=event_id, next_attempt_at__lte=start)
    if not events.filter(
        Q(dispatch_state="pending") | Q(dispatch_state="leased", lease_until__lt=start)
    ).update(
        dispatch_state="leased",
        lease_token=token,
        lease_until=start + timedelta(seconds=45),
        attempts=F("attempts") + 1,
    ):
        return
    event = events.select_related("room").get()
    room_id = str(event.room.uuid)
    if event.kind == "message.published":
        photo_mark("dispatch_begin", event.subject_uuid)
    send_group("r." + room_id, dict(type="room.event", room_id=room_id, seq=event.seq))
    if event.kind == "message.published":
        photo_mark("dispatch_done", event.subject_uuid)
    events.filter(lease_token=token).update(dispatch_state="done", lease_until=None, lease_token=None)


def emit(room, kind, subject_uuid, version):
    # Caller holds the room lock. Multiple message changes may use different ORM instances.
    Room.objects.filter(pk=room.pk).update(last_seq=F("last_seq") + 1, updated_at=now())
    room.refresh_from_db(fields=["last_seq"])
    event = Event.objects.create(
        room=room,
        seq=room.last_seq,
        kind=kind,
        subject_uuid=subject_uuid,
        subject_version=version,
        dispatch_state="pending",
    )
    transaction.on_commit(lambda: dispatch(event.pk), robust=True)
    return event.seq


def formal_account(user):
    from accounts.models import SocialIdentity
    providers = set(SocialIdentity.objects.filter(user=user).values_list("provider", flat=True))
    return user.is_active and ("device" not in providers or not providers.isdisjoint(
        {"phone", "google", "apple", "email"}
    ))
