"""Direct contact policy. All mutating callers serialize on the canonical Pair first."""

from django.conf import settings
from django.db.models import F, Q
from django.utils.timezone import now

from hiking_routes.models import HikingFollow

from .core import author_for, avatar_page, fail, notify_user, other, prefs, public_author
from .journal import collect
from .models import DmQuota, DmReservation, Inbox, Pair, Room


def lock_pair(user, target):
    if not target.is_active or user == target:
        fail("CONTACT_UNAVAILABLE", 403)
    low, high = sorted([user.pk, target.pk])
    pair, created = Pair.objects.select_for_update().get_or_create(
        user_low_id=low, user_high_id=high
    )
    if created:
        DmQuota.objects.bulk_create(
            [DmQuota(pair=pair, sender_id=uid) for uid in (low, high)]
        )
    return pair


def edges(left, right):
    return set(
        HikingFollow.objects.filter(
            Q(follower_id=left, target_id=right) | Q(follower_id=right, target_id=left)
        ).values_list("follower_id", flat=True)
    )


def mutual(pair):
    return len(edges(pair.user_low_id, pair.user_high_id)) == 2


def unrestricted(pair):
    return bool(pair.dialogue_opened_at) or mutual(pair)


def can_receive(pair, peer):
    return (
        prefs(peer).allow_stranger_dm
        or unrestricted(pair)
        or DmQuota.objects.filter(pair=pair, sender=peer, used__gt=0).exists()
    )


def projection(user, target):
    if not user.is_authenticated or user == target:
        return {
            "following": False,
            "follows_me": False,
            "is_mutual": False,
            "contact_id": None,
            "relation_revision": 0,
        }
    directions = edges(user.pk, target.pk)
    low, high = sorted([user.pk, target.pk])
    pair = Pair.objects.filter(user_low_id=low, user_high_id=high).first()
    both = len(directions) == 2
    authorized = pair and (both or Room.objects.filter(pair=pair).exists())
    return {
        "following": user.pk in directions,
        "follows_me": target.pk in directions,
        "is_mutual": both,
        "contact_id": str(pair.uuid) if authorized else None,
        "relation_revision": pair.revision if pair else 0,
    }


def limits(pair, user, *, lock=False):
    rows = DmQuota.objects.filter(pair=pair).order_by("sender_id")
    if lock:
        rows = rows.select_for_update()
    quotas = {r.sender_id: r for r in rows}
    own = quotas[user.pk]
    incoming = quotas[other(pair, user).pk]
    # Sending another text after one's own opening and an incoming invitation
    # is not a reply. If both sent invitations either can publish the first text.
    return own, incoming.used > 0 and not own.sent_ordinary


def peer_state(room, user, reason=None):
    pair = room.pair
    friend = mutual(pair)
    opened = bool(pair.dialogue_opened_at)
    quota, reply = limits(pair, user)
    remaining = None
    if not settings.IM_TEXT_ENABLED:
        reason = reason or "ROOM_READ_ONLY"
    if reason:
        mode = "unavailable"
    elif friend:
        mode = "mutual"
    elif opened:
        mode = "replied"
    elif reply:
        mode = "reply_available"
    else:
        remaining = 3 - quota.used - quota.reserved
        mode = "limited" if remaining else "waiting"
        if not remaining:
            reason = "STRANGER_LIMIT_REACHED"
    peer = other(pair, user)
    state = {
        "contact_id": str(pair.uuid),
        "author": public_author(author_for(room, peer), avatar_page([peer], viewer=user)),
        "is_mutual": friend,
        "has_dialogue": opened,
        "chat_mode": mode,
        "remaining": remaining,
        "reserved": quota.reserved,
        "can_send": not reason,
        "fold_media": not (friend or opened),
        "relation_revision": pair.revision,
    }
    if reason:
        state["reason"] = reason
    from django.core.cache import caches

    if caches["map_chat"].get(f"outing-thread:{user.pk}:{room.uuid}"):
        state["can_invite"] = not reason and (
            friend or opened or quota.used + quota.reserved < 3
        )
    return state


def ordinary(message):
    return message.kind in ("text", "image", "image_text") and not (
        message.extension or {}
    ).get("outing")


def check_capacity(pair, sender, ordinary_message=True, message=None):
    if unrestricted(pair):
        return
    quota, reply = limits(pair, sender, lock=message is not None)
    if reply and ordinary_message:
        return
    if (
        message is not None
        and DmReservation.objects.filter(message=message, state="held").exists()
    ):
        return
    if quota.used + quota.reserved >= 3:
        fail("STRANGER_LIMIT_REACHED", 403, remaining=0)
    return quota


def reserve(message):
    pair = message.room.pair
    sender = message.author.user
    quota = check_capacity(pair, sender, ordinary(message), message)
    if quota is None:
        return
    quota.reserved += 1
    quota.version += 1
    quota.save()
    DmReservation.objects.update_or_create(
        message=message,
        defaults={
            "pair": pair,
            "sender": sender,
            "state": "held",
            "generation": quota.version,
        },
    )


def release_all(pair):
    DmQuota.objects.filter(pair=pair, reserved__gt=0).update(
        reserved=0, version=F("version") + 1
    )
    DmReservation.objects.filter(pair=pair, state="held").update(
        state="released", generation=F("generation") + 1
    )


@collect()
def refresh_relationship(pair, *, changed=True):
    """Preserve manual mute choices, read/hide position, pin and absence of empty inbox rows."""
    open_chat = unrestricted(pair)
    if open_chat:
        release_all(pair)
    initiated = set(
        DmQuota.objects.filter(pair=pair, used__gt=0).values_list(
            "sender_id", flat=True
        )
    )
    room = Room.objects.filter(pair=pair).first()
    if room:
        for row in (
            Inbox.objects.select_for_update().filter(room=room).order_by("user_id")
        ):
            folder = (
                "main"
                if open_chat or row.user_id in initiated or not initiated
                else "requests"
            )
            muted = (
                folder == "requests"
                if row.mute_preference == "default"
                else row.mute_preference in ("mute","mentions")
            )
            if row.folder != folder or row.muted != muted or changed:
                row.folder, row.muted = folder, muted
                row.revision += 1
                row.save(update_fields=["folder", "muted", "revision"])
    if changed:
        pair.revision += 1
        pair.save(update_fields=["dialogue_opened_at", "revision"])
        for uid in (pair.user_low_id, pair.user_high_id):
            data = {"room_id": str(room.uuid)} if room else {}
            notify_user(uid, "relationship.changed", contact_id=str(pair.uuid), relation_revision=pair.revision, **data)
            notify_user(uid, "inbox.changed", **data)


def settle(message, publish):
    pair = message.room.pair
    user = message.author.user
    if (
        not publish
        and not DmReservation.objects.filter(message=message, state="held").exists()
    ):
        return
    quota, reply = limits(pair, user, lock=True)
    held = (
        DmReservation.objects.select_for_update()
        .filter(message=message, state="held")
        .first()
    )
    if held:
        quota.reserved -= 1
        held.state = "used" if publish else "released"
        held.generation += 1
        held.save()
    # Only accepted publication establishes facts. Never debit a withdrawal.
    changed = publish and not pair.dialogue_opened_at
    if changed:
        if reply and ordinary(message):
            pair.dialogue_opened_at = now()
            release_all(pair)
            quota.reserved = 0
        quota.used = min(3, quota.used + 1)
        quota.sent_ordinary |= ordinary(message)
    if held or changed:
        quota.version += 1
        quota.save()
        notify_user(user.pk, "quota.changed", room_id=str(message.room.uuid))
    if changed:
        refresh_relationship(pair)
