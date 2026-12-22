"""A mutually accepted direct invitation is the pair. Solo rows stay intact for exit."""
from datetime import timedelta
from uuid import uuid4

from django.conf import settings
from django.core.cache import caches
from django.db.models import Q
from django.shortcuts import get_object_or_404
from django.utils import timezone
from rest_framework import serializers

from map_chat import core
from map_chat.messages import check_send_limits, publish
from map_chat.models import Message
from map_chat.rooms import title
from .models import OutingInvite
from .presentation import profile


def involved(user):
    return Q(sender=user) | Q(recipient=user)


def active():
    return OutingInvite.objects.filter(room__isnull=False, state="accepted", sender__is_active=True, recipient__is_active=True)


def elapsed(item):
    from .outings import instant
    end = instant(item.day, item.departure) if item.departure else instant(item.day + timedelta(days=1))
    return end <= timezone.now()


def summary(item, user):
    incoming = item.recipient_id == user.pk
    return dict(id=str(item.uuid), room_id=str(item.room.uuid), incoming=incoming,
                destination=item.destination.name, day=item.day, departure=item.departure,
                destination_id=str(item.destination.uuid), state=item.state,
                name=profile(item.sender if incoming else item.recipient)["display_name"])


class Context(serializers.Serializer):
    room_id = serializers.UUIDField()
    target = serializers.UUIDField(required=False)


def direct(user, uid, write=False, lock=False):
    from .outings import excluded, require
    require(settings.IM_ENABLED)
    room = core.get_room(user, uid, write=write, lock=lock)
    require(room.type == "direct")
    peer = core.other(room.pair, user)
    require(peer.pk not in excluded(user))
    return room, peer


def context(user, data):
    from .outings import joined, today, solo_data
    from .models import Outing
    room, peer = direct(user, data["room_id"])
    cards = []
    # Only the participants see the pairing, including after the original message ages out.
    items = OutingInvite.objects.filter(involved(user), room=room).filter(
        Q(day__gte=today()) | Q(created_at__gte=timezone.now()-timedelta(days=31))
    ).select_related("room", "sender", "recipient", "destination", "target").order_by("-pk")
    for item in items:
        info = summary(item, user)
        if item.state == "pending" and (elapsed(item) or not item.target_id or
                not item.target.visible or not item.target.invites or item.destination.status != "published"):
            info["state"] = "expired"
        cards.append(info)
    target = None
    # Restore the destination of the most recent invitation on reopening a thread.
    target_id = data.get("target") or caches["map_chat"].get(f"outing-thread:{user.pk}:{room.uuid}")
    if not target_id:
        latest = next((i for i in items if i.sender_id == user.pk and i.target_id and i.day >= today()), None)
        if latest:
            target_id = latest.target.uuid
    if target_id:
        row = Outing.objects.filter(uuid=target_id, user=peer, visible=True, day__gte=today(),
                                    destination__status="published").first()
        if row and not (row.departure and elapsed(row)) and not joined(
                row.destination, row.day, peer) and not joined(row.destination, row.day, user):
            target = solo_data(row, user, {})
    return dict(cards=cards, target=target, today=today())


def update(item, state, *, actor=None):
    item.state = state
    item.save(update_fields=["state"])
    from push_core.sources import invitation
    invitation(item,actor)
    if not item.room_id:
        return
    room = core.Room.objects.select_for_update().get(pk=item.room_id)
    msg = Message.objects.select_for_update().filter(room=room, uuid=item.uuid, state="published").first()
    if msg:
        msg.version += 1
        label = {"accepted": "已确认同行", "declined": "已婉拒", "expired": "已失效",
                 "revoked": "已撤回", "left": "已取消同行"}[state]
        msg.body = f"同行邀请 · {item.destination.name} · {item.day} · {label}"
        msg.save(update_fields=["version", "body"])
        core.emit(room, "message.updated", msg.uuid, msg.version)
    for uid in (item.sender_id, item.recipient_id):
        core.notify_user(uid, "inbox.changed", room_id=str(room.uuid))


def expire_pending(query):
    pending = query.filter(state="pending")
    for item in pending.filter(room=None).select_for_update().order_by("pk"):
        update(item,"expired")
    for item in pending.exclude(room=None).select_for_update().order_by("room_id", "pk"):
        update(item, "expired")


def send(user, v):
    from .outings import contact, joined, require
    row = contact(user, v["id"], True)
    require(row.invites and row.revision == v["revision"])
    room, peer = direct(user, v["room_id"], write=True, lock=True)
    require(peer.pk == row.user_id)
    for member in (peer, user):
        require(not joined(row.destination, row.day, member), "ALREADY_IN_TEAM")
    existing = OutingInvite.objects.filter(room=room, day=row.day, destination=row.destination, state="pending")
    for old in existing.select_for_update():
        if not elapsed(old):
            return dict(id=str(old.uuid))
        update(old, "expired")
    item = OutingInvite.objects.create(sender=user, recipient=peer, target=row, destination=row.destination,
                                       day=row.day, departure=row.departure, room=room)
    require(not elapsed(item), "DEPARTURE_PASSED")
    # Only server-generated content can create a card. Respect DM permissions and stranger quotas.
    body = f"同行邀请 · {row.destination.name} · {row.day}"
    check_send_limits(user, room, {"body": body})
    msg = Message.objects.create(uuid=item.uuid, room=room, author=core.author_for(room, user),
        client_message_id=uuid4(), request_hash=item.uuid.hex, kind="text", entry_kind="general",
        body=body, extension={"outing": True},
        room_name_snapshot=title(room, user), nickname_snapshot=core.name(user), state="pending")
    publish(msg)
    from push_core.sources import invitation
    invitation(item)
    return dict(id=str(item.uuid))


def respond(user, uid, action):
    from .outings import joined, require, today
    item = get_object_or_404(OutingInvite.objects.select_for_update().filter(involved(user)),
                             uuid=uid, room__isnull=False)
    if action == "leave":
        require(item.state == "accepted")
        update(item, "left",actor=user)
        return dict(ok=True)
    require(item.state == "pending" and not elapsed(item))
    require(user.pk == (item.sender_id if action == "revoke" else item.recipient_id))
    if action in ("decline", "revoke"):
        update(item, "revoked" if action == "revoke" else "declined")
        return dict(ok=True)
    require(action == "accept")
    room, peer = direct(user, item.room.uuid, lock=True)
    row = item.target
    require(peer.pk == item.sender_id and row and row.user_id == user.pk and row.visible and row.invites
            and row.day == item.day and item.day >= today() and item.destination.status == "published"
            and row.destination_id == item.destination_id and row.departure == item.departure
            and Message.objects.filter(room=room, uuid=item.uuid, state__in=["published", "expired"]).exists())
    for member in (user, peer):
        require(not joined(item.destination, item.day, member), "ALREADY_IN_TEAM")
    update(item, "accepted")
    expire_pending(OutingInvite.objects.filter(
        Q(recipient__in=[user, peer]) | Q(sender__in=[user, peer]),
        destination=item.destination, day=item.day))
    return dict(id=str(item.uuid))


def disconnect(user, peer):
    """A block cannot be undone by replaying a stale invitation after unblocking."""
    from django.db import transaction
    from .services import lock_catalog
    with transaction.atomic():
        lock_catalog()
        records = OutingInvite.objects.filter(
            Q(sender=user, recipient=peer) | Q(sender=peer, recipient=user), room__isnull=False,
            state__in=["pending", "accepted"])
        for item in records.select_for_update().order_by("room_id", "pk"):
            update(item, "left" if item.state == "accepted" else "expired")
