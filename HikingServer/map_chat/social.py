from datetime import timedelta
from uuid import uuid4

from django.conf import settings
from django.core.cache import caches
from django.db import transaction
from django.db.models import F, Q
from django.utils.timezone import now

from .core import (
    author_for,
    blocked_ids,
    avatar_page,
    bump_visibility,
    denied,
    fail,
    get_room,
    name,
    notify_user,
    other,
    prefs,
    public_author,
    visible_messages,
)
from .models import (
    Author,
    Block,
    Deny,
    DmQuota,
    DmReservation,
    FriendRequest,
    Inbox,
    Pair,
    Preferences,
    Room,
    TeamMember,
)
from .rooms import detail, page


def lock_pair(user, target):
    if not target.is_active or user == target:
        fail("CONTACT_UNAVAILABLE", 403)
    low, high = sorted([user.pk, target.pk])
    pair, new = Pair.objects.select_for_update().get_or_create(user_low_id=low, user_high_id=high)
    if new:
        DmQuota.objects.bulk_create([DmQuota(pair=pair, sender=u) for u in (user, target)])
    return pair


def contacts(user):
    return Pair.objects.filter(Q(user_low=user) | Q(user_high=user))


def resolve(user, room_id, author_id):
    room = get_room(user, room_id)
    author = Author.objects.filter(
        room=room, public_uuid=author_id, disabled_at=None, user__is_active=True
    ).first()
    if not author or author.user_id == user.pk or denied(user, author.user):
        fail("CONTACT_UNAVAILABLE", 403)
    if room.plan_id and TeamMember.objects.filter(room=room, user=author.user, revoked_at=None).exists():
        return author
    if room.pair_id and other(room.pair, user) == author.user:
        return author
    if not visible_messages(room, user).filter(author=author).exists():
        if room.destination_id:
            from .sharing import _check, _snapshot

            _check(room, "avatar", user, None)
            if any(
                item["author"]["id"] == str(author.public_uuid)
                for item in _snapshot(room, user, "avatar")["items"]
            ):
                return author
        fail("CONTACT_UNAVAILABLE", 403)
    return author


def target_for(user, body):
    if "contact_token" in body and "contact_id" not in body:
        source = caches["map_chat"].get(f'contact:{user.pk}:{body["contact_token"]}')
        if source:
            return resolve(user, *source).user
    elif "contact_id" in body and "contact_token" not in body:
        pair = contacts(user).filter(uuid=body["contact_id"]).first()
        if pair and (pair.friend_state == "friends" or Room.objects.filter(pair=pair).exists()):
            return other(pair, user)
    fail("CONTACT_UNAVAILABLE", 403)


def reserve(message):
    pair = message.room.pair
    if not pair or pair.friend_state == "friends":
        return
    sender = message.author.user
    quota = DmQuota.objects.select_for_update().get(pair=pair, sender=sender)
    held = DmReservation.objects.filter(message=message).first()
    if held and held.state == "held":
        return
    if quota.used + quota.reserved >= 3:
        fail("STRANGER_LIMIT_REACHED", 403, remaining=0)
    quota.reserved += 1
    quota.version += 1
    quota.save()
    DmReservation.objects.update_or_create(
        message=message, defaults=dict(pair=pair, sender=sender, state="held", generation=quota.version)
    )


def settle(message, publish):
    held = DmReservation.objects.select_for_update().filter(message=message, state="held").first()
    if not held:
        return
    quota = DmQuota.objects.select_for_update().get(pair_id=held.pair_id, sender_id=held.sender_id)
    quota.reserved -= 1
    if publish and held.pair.friend_state != "friends":
        quota.used += 1
        held.state = "used"
    else:
        held.state = "released"
    quota.version += 1
    quota.save()
    held.generation += 1
    held.save()
    notify_user(held.sender_id, "quota.changed", room_id=str(message.room.uuid))


def relationship(pair, friend):
    pair.friend_state = "friends" if friend else "none"
    pair.friend_since = now() if friend else None
    pair.revision += 1
    pair.save()
    if friend:
        DmQuota.objects.filter(pair=pair).update(reserved=0, version=F("version") + 1)
        DmReservation.objects.filter(pair=pair, state="held").update(
            state="released", generation=F("generation") + 1
        )
        Inbox.objects.filter(room__pair=pair, folder="requests").update(
            folder="main", muted=False, revision=F("revision") + 1
        )
    for uid in (pair.user_low_id, pair.user_high_id):
        notify_user(uid, "relationship.changed")
        notify_user(uid, "inbox.changed")


def request_item(item, user):
    incoming = item.recipient_id == user.pk
    state = "expired" if item.state == "pending" and item.expires_at <= now() else item.state
    return dict(
        request_id=str(item.uuid),
        name=name(item.sender if incoming else item.recipient),
        direction="incoming" if incoming else "outgoing",
        state=state,
        revision=item.revision,
        expires_at=item.expires_at,
    )


def pref_item(record):
    return dict(
        allow_stranger_dm=record.allow_stranger_dm,
        allow_requests=record.allow_requests,
        revision=record.revision,
    )


def relation_item(record, user):
    return dict(
        id=str(record.uuid), name=name(record.target), visibility_revision=prefs(user).visibility_revision
    )


@transaction.atomic
def avatar_links(user, room_id, body):
    room = get_room(user, room_id)
    ids = list(dict.fromkeys(i.lower() for i in body["author_ids"]))
    authors = Author.objects.filter(room=room, public_uuid__in=ids, disabled_at=None,
        user__is_active=True).exclude(user_id__in=blocked_ids(user)).select_related("user")
    visible = set(visible_messages(room,user).filter(author__in=authors).values_list("author_id",flat=True))
    peers = {user.pk}
    if room.plan_id:
        peers.update(TeamMember.objects.filter(room=room, revoked_at=None).values_list("user_id",flat=True))
    if room.pair_id:
        peers.add(other(room.pair,user).pk)
    live = set()
    if room.destination_id and any(a.pk not in visible and a.user_id not in peers for a in authors):
        from .sharing import _snapshot, _check
        from .core import Failure
        try:
            _check(room,"avatar",user,None)
            live = {row["author"]["id"] for row in _snapshot(room,user,"avatar")["items"]}
        except Failure:
            pass
    allowed = [a for a in authors if a.pk in visible or a.user_id in peers or str(a.public_uuid) in live]
    portraits = avatar_page(a.user for a in allowed)
    found = {str(a.public_uuid): portraits.get(a.user_id, {}) for a in allowed}
    return dict(items=[dict(author_id=i,available=bool(found.get(i)),**found.get(i,{})) for i in ids])


def handle(op, request, body, **kwargs):
    user = request.user
    if op == "card":
        author = resolve(user, kwargs["room_id"], kwargs["author_id"])
        token = str(uuid4())
        caches["map_chat"].set(f"contact:{user.pk}:{token}", [kwargs["room_id"], kwargs["author_id"]], 300)
        actions = ["direct", "block", "deny"]
        if (
            prefs(author.user).allow_requests
            and not contacts(user)
            .filter(friend_state="friends")
            .filter(Q(user_low=author.user) | Q(user_high=author.user))
            .exists()
        ):
            actions.append("request_friend")
        return dict(
            author=public_author(author),
            contact_token=token,
            expires_at=now() + timedelta(minutes=5),
            actions=actions,
        )
    if op in {"contactPrefs", "updatePrefs"}:
        record = Preferences.objects.select_for_update().get_or_create(user=user)[0]
        if op == "updatePrefs":
            if record.revision != body["expected_revision"]:
                fail("REVISION_CONFLICT", 409, current_revision=record.revision)
            record.allow_requests = body["allow_requests"]
            record.allow_stranger_dm = body["allow_stranger_dm"]
            record.revision += 1
            record.save()
        return pref_item(record)
    if op == "friends":
        result = page(
            contacts(user).filter(friend_state="friends").order_by("-friend_since", "pk"), body, user, op
        )
        hidden = blocked_ids(user)
        peers = [(p, other(p, user)) for p in result["items"]]
        portraits = avatar_page(u for _, u in peers if u.pk not in hidden)
        result["items"] = [dict(contact_id=str(p.uuid), name=name(u), **portraits.get(u.pk, {})) for p, u in peers]
        return result
    if op == "deleteFriend":
        pair = contacts(user).select_for_update().filter(uuid=kwargs["contact_id"]).first()
        if pair and pair.friend_state == "friends":
            relationship(pair, False)
        return dict(ok=True)
    if op == "requests":
        items = (
            FriendRequest.objects.filter(recipient=user)
            if body["direction"] == "incoming"
            else FriendRequest.objects.filter(sender=user)
        )
        result = page(items.order_by("-pk"), body, user, op)
        result["items"] = [request_item(item, user) for item in result["items"]]
        return result
    if op == "resolveFriend":
        item = FriendRequest.objects.filter(
            Q(sender=user) | Q(recipient=user), uuid=kwargs["request_id"]
        ).first()
        if not item:
            fail("REQUEST_NOT_FOUND", 404)
        pair = Pair.objects.select_for_update().get(pk=item.pair_id)
        item.refresh_from_db()
        action = body["action"]
        if (action == "cancel") != (item.sender == user) or denied(item.sender, item.recipient):
            fail("CONTACT_UNAVAILABLE", 403)
        if item.revision != body["expected_revision"] or item.state != "pending" or item.expires_at <= now():
            fail("REVISION_CONFLICT", 409, current_revision=item.revision)
        item.state = {"accept": "accepted", "reject": "rejected", "ignore": "ignored", "cancel": "cancelled"}[
            action
        ]
        item.resolved_at = now()
        item.revision += 1
        item.save()
        if action == "accept":
            relationship(pair, True)
        notify_user(item.sender_id, "relationship.changed")
        return request_item(item, user)
    if op.endswith(("Blocks", "Denies")):
        model = Block if op.endswith("Blocks") else Deny
        if op.startswith("list"):
            result = page(model.objects.filter(actor=user).order_by("-pk"), body, user, op)
            result["items"] = [relation_item(item, user) for item in result["items"]]
            return result
        if op.startswith("remove"):
            item = model.objects.filter(actor=user, uuid=kwargs["relation_id"]).first()
            if item:
                if model is Deny:
                    lock_pair(user, item.target)
                    bump_visibility(item.target)
                item.delete()
                bump_visibility(user)
            return dict(ok=True)
        target = (
            resolve(user, body["room_id"], body["public_author_id"]).user
            if model is Block
            else target_for(user, body)
        )
        if model is Deny:
            pair = lock_pair(user, target)
            relationship(pair, False)
            FriendRequest.objects.filter(pair=pair, state="pending").update(
                state="cancelled", resolved_at=now(), revision=F("revision") + 1
            )
            bump_visibility(target)
        item, new = model.objects.get_or_create(actor=user, target=target)
        if new:
            from hiking_plans.direct_pairs import disconnect
            transaction.on_commit(lambda: disconnect(user, target))
            bump_visibility(user)
        return relation_item(item, user)
    outing_id = None
    if op == "direct" and body.get("contact_token") and "contact_id" not in body:
        outing_id = caches["map_chat"].get(f'outing-contact:{user.pk}:{body["contact_token"]}')
    if outing_id:
        from hiking_plans.outings import contact
        from django.http import Http404
        try:
            target = contact(user, outing_id).user
        except Http404:
            fail("CONTACT_UNAVAILABLE", 403)
    else:
        target = target_for(user, body)
    pair = lock_pair(user, target)
    if denied(user, target):
        fail("CONTACT_UNAVAILABLE", 403)
    if op == "direct":
        room = Room.objects.get_or_create(
            pair=pair,
            defaults=dict(
                type="direct",
                state="open",
                timezone="Asia/Shanghai",
                image_enabled=settings.IM_IMAGES,
                presence_enabled=False,
                avatar_enabled=False,
            ),
        )[0]
        author_for(room, user)
        if outing_id:
            caches["map_chat"].set(f"outing-thread:{user.pk}:{room.uuid}", outing_id, 86400)
        return detail(get_room(user, room.uuid), user)
    if not prefs(target).allow_requests or pair.friend_state == "friends":
        fail("CONTACT_UNAVAILABLE", 403)
    requests = FriendRequest.objects.filter(pair=pair)
    requests.filter(state="pending", expires_at__lte=now()).update(state="expired", resolved_at=now())
    item = requests.filter(state="pending").first()
    if not item:
        if requests.filter(
            sender=user,
            state__in=["cancelled", "rejected", "ignored"],
            resolved_at__gt=now() - timedelta(days=7),
        ).exists():
            fail("REQUEST_COOLDOWN", 429)
        item = FriendRequest.objects.create(
            pair=pair,
            sender=user,
            recipient=target,
            request_id=body["client_request_id"],
            state="pending",
            expires_at=now() + timedelta(days=7),
        )
        notify_user(target.pk, "friend.requested", request_id=str(item.uuid))
    return request_item(item, user)
