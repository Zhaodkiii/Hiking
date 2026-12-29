from datetime import timedelta
from uuid import uuid4

from django.conf import settings
from django.core.cache import caches
from django.db import transaction
from django.db.models import OuterRef, Q, Subquery
from django.db.models.functions import Greatest
from django.utils.timezone import now

from hiking_routes.models import HikingFollow

from .core import (
    author_for,
    avatar_page,
    blocked_ids,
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
    Message,
    Pair,
    Preferences,
    Room,
    TeamMember,
)
from .relationships import lock_pair, mutual, projection, refresh_relationship
from .rooms import cursor_args, detail, page


def contacts(user):
    return Pair.objects.filter(Q(user_low=user) | Q(user_high=user))


def resolve(user, room_id, author_id):
    room = get_room(user, room_id)
    author = Author.objects.filter(
        room=room, public_uuid=author_id, disabled_at=None, user__is_active=True
    ).first()
    if not author or author.user_id == user.pk or author.user_id in blocked_ids(user):
        fail("CONTACT_UNAVAILABLE", 403)
    if (
        room.plan_id
        and TeamMember.objects.filter(
            room=room,
            user=author.user,
            revoked_at=None,
            itinerary_revision=room.plan.itinerary_revision,
        ).exists()
    ):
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
        source = caches["map_chat"].get(f"contact:{user.pk}:{body['contact_token']}")
        if source:
            return resolve(user, *source).user
    elif "contact_id" in body and "contact_token" not in body:
        pair = contacts(user).filter(uuid=body["contact_id"]).first()
        if pair and (mutual(pair) or Room.objects.filter(pair=pair).exists()):
            return other(pair, user)
    fail("CONTACT_UNAVAILABLE", 403)


def profile_target(user, target, *, author=None, source=None):
    from hiking_routes.profiles import visible_profiles

    result = {
        "profile_state": "self",
        "public_id": None,
        "actions": [],
        "contact_token": None,
        "expires_at": None,
        "contact_id": None,
    }
    if author:
        result["author"] = public_author(author, avatar_page([author.user], viewer=user))
    if user == target:
        return result
    if not target.is_active or denied(user, target):
        fail("CONTACT_UNAVAILABLE", 403)
    public_id = (
        visible_profiles(user)
        .filter(user=target)
        .values_list("public_id", flat=True)
        .first()
    )
    result.update(
        profile_state="public" if public_id else "unavailable",
        public_id=str(public_id) if public_id else None,
        contact_id=projection(user, target)["contact_id"],
        actions=["direct", "deny"],
    )
    if source:
        token = str(uuid4())
        caches["map_chat"].set(f"contact:{user.pk}:{token}", source, 300)
        result.update(contact_token=token, expires_at=now() + timedelta(minutes=5))
        result["actions"].append("block")
    return result


@transaction.atomic
def friends(user, body):
    from hiking_routes.profiles import visible_profiles

    reverse = HikingFollow.objects.filter(
        target=user, follower_id=OuterRef("target_id")
    )
    rows = (
        HikingFollow.objects.filter(follower=user, target__is_active=True)
        .annotate(back=Subquery(reverse.values("created_at")[:1]))
        .filter(back__isnull=False)
        .exclude(target_id__in=Deny.objects.filter(actor=user).values("target_id"))
        .exclude(target_id__in=Deny.objects.filter(target=user).values("actor_id"))
        .annotate(both_at=Greatest("created_at", "back"))
        .select_related("target__hikingprofile")
        .order_by("-both_at", "target_id")
    )
    # Deleting a preceding follow must not skip a friend on the next page.
    position, encode = cursor_args(body, user, "friends")
    if position:
        at, pk = position
        rows = rows.filter(Q(both_at__lt=at) | Q(both_at=at, target_id__gt=pk))
    limit = body.get("limit", 20)
    page_rows = list(rows[: limit + 1])
    next_cursor = None
    if len(page_rows) > limit:
        last = page_rows[limit - 1]
        next_cursor = encode([last.both_at.isoformat(), last.target_id])
    result = {"next_cursor": next_cursor, "server_time": now()}
    peers = [row.target for row in page_rows[:limit]]
    ids = [peer.pk for peer in peers]
    pairs = contacts(user).filter(Q(user_low_id__in=ids) | Q(user_high_id__in=ids))
    found = {
        (p.user_high_id if p.user_low_id == user.pk else p.user_low_id): p
        for p in pairs
    }
    hidden = blocked_ids(user)
    portraits = avatar_page((peer for peer in peers if peer.pk not in hidden), viewer=user)
    profiles = dict(
        visible_profiles(user)
        .filter(user_id__in=ids)
        .values_list("user_id", "public_id")
    )
    items = []
    for target in peers:
        pair = found.get(target.pk)
        if pair is None:
            pair = lock_pair(user, target)
            if not mutual(pair) or denied(user, target):
                continue
        items.append(
            dict(
                contact_id=str(pair.uuid),
                name=name(target),
                is_mutual=True,
                public_id=str(profiles[target.pk]) if target.pk in profiles else None,
                **portraits.get(target.pk, {}),
            )
        )
    result["items"] = items
    return result


def cancel_pending(pair, recipient=None):
    from .messages import remove

    room = Room.objects.select_for_update().filter(pair=pair).first()
    if room:
        rows = (
            Message.objects.select_for_update()
            .filter(room=room, state="pending")
            .order_by("pk")
        )
        if recipient:
            rows = rows.exclude(author__user=recipient)
        for message in rows:
            message.reason_code = "CONTACT_UNAVAILABLE"
            remove(message, "rejected")


def pref_item(record):
    return {
        "allow_stranger_dm": record.allow_stranger_dm,
        "revision": record.revision,
    }


def relation_item(record, user):
    return {
        "id": str(record.uuid),
        "name": name(record.target),
        "visibility_revision": prefs(user).visibility_revision,
    }


@transaction.atomic
def avatar_links(user, room_id, body):
    room = get_room(user, room_id)
    ids = list(dict.fromkeys(i.lower() for i in body["author_ids"]))
    authors = (
        Author.objects.filter(
            room=room, public_uuid__in=ids, disabled_at=None, user__is_active=True
        )
        .exclude(user_id__in=blocked_ids(user))
        .select_related("user")
    )
    visible = set(
        visible_messages(room, user)
        .filter(author__in=authors)
        .values_list("author_id", flat=True)
    )
    peers = {user.pk}
    if room.plan_id:
        peers.update(
            TeamMember.objects.filter(room=room, revoked_at=None).values_list(
                "user_id", flat=True
            )
        )
    if room.pair_id:
        peers.add(other(room.pair, user).pk)
    live = set()
    if room.destination_id and any(
        a.pk not in visible and a.user_id not in peers for a in authors
    ):
        from .core import Failure
        from .sharing import _check, _snapshot

        try:
            _check(room, "avatar", user, None)
            live = {
                row["author"]["id"] for row in _snapshot(room, user, "avatar")["items"]
            }
        except Failure:
            pass
    allowed = [
        a
        for a in authors
        if a.pk in visible or a.user_id in peers or str(a.public_uuid) in live
    ]
    portraits = avatar_page((a.user for a in allowed), viewer=user)
    found = {str(a.public_uuid): portraits.get(a.user_id, {}) for a in allowed}
    return {
        "items": [
            dict(author_id=i, available=bool(found.get(i)), **found.get(i, {}))
            for i in ids
        ]
    }


def handle(op, request, body, **kwargs):
    user = request.user
    if op == "card":
        room = get_room(user, kwargs["room_id"])
        mine = Author.objects.filter(
            room=room, user=user, public_uuid=kwargs["author_id"], disabled_at=None
        ).first()
        if mine:
            return profile_target(user, user, author=mine)
        source = [kwargs["room_id"], kwargs["author_id"]]
        author = resolve(user, *source)
        return profile_target(user, author.user, author=author, source=source)
    if op == "contactProfile":
        target = target_for(user, {"contact_id": kwargs["contact_id"]})
        return profile_target(user, target)
    if op == "contactPrefs":
        return pref_item(prefs(user))
    if op == "updatePrefs":
        # Match publishing lock order. Stop in-flight stranger messages when privacy changes.
        pending = Message.objects.filter(state="pending", room__type="direct").exclude(
            author__user=user
        )
        pending_pairs = list(
            contacts(user)
            .filter(pk__in=pending.values("room__pair_id"))
            .order_by("pk")
            .select_for_update()
        )
        record = Preferences.objects.select_for_update().get_or_create(user=user)[0]
        if record.revision != body["expected_revision"]:
            fail("REVISION_CONFLICT", 409, current_revision=record.revision)
        if record.allow_stranger_dm != body["allow_stranger_dm"]:
            record.allow_stranger_dm = body["allow_stranger_dm"]
            record.revision += 1
            record.save()
            notify_user(user.pk, "relationship.changed")
            if not record.allow_stranger_dm:
                from .relationships import can_receive

                for pair in pending_pairs:
                    if not can_receive(pair, user):
                        cancel_pending(pair, recipient=user)
            rooms = Room.objects.filter(
                pair__in=contacts(user), pair__dialogue_opened_at=None
            )
            for rid, lo, hi in rooms.values_list(
                "uuid", "pair__user_low_id", "pair__user_high_id"
            ):
                notify_user(
                    hi if lo == user.pk else lo,
                    "relationship.changed",
                    room_id=str(rid),
                )
        return pref_item(record)
    if op == "friends":
        return friends(user, body)
    if op.endswith(("Blocks", "Denies")):
        model = Block if op.endswith("Blocks") else Deny
        if op.startswith("list"):
            result = page(
                model.objects.filter(actor=user).order_by("-pk"), body, user, op
            )
            result["items"] = [relation_item(item, user) for item in result["items"]]
            return result
        if op.startswith("remove"):
            item = model.objects.filter(actor=user, uuid=kwargs["relation_id"]).first()
            if item:
                if model is Deny:
                    pair = lock_pair(user, item.target)
                    bump_visibility(item.target)
                item.delete()
                if model is Deny:
                    refresh_relationship(pair)
                bump_visibility(user)
            return {"ok": True}
        target = (
            resolve(user, body["room_id"], body["public_author_id"]).user
            if model is Block
            else target_for(user, body)
        )
        if model is Deny:
            pair = lock_pair(user, target)
        item, new = model.objects.get_or_create(actor=user, target=target)
        if new:
            from hiking_plans.direct_pairs import disconnect

            if model is Deny:
                cancel_pending(pair)
                refresh_relationship(pair)
                bump_visibility(target)
            transaction.on_commit(lambda: disconnect(user, target))
            bump_visibility(user)
        return relation_item(item, user)
    outing_id = None
    if op == "direct" and body.get("contact_token") and "contact_id" not in body:
        outing_id = caches["map_chat"].get(
            f"outing-contact:{user.pk}:{body['contact_token']}"
        )
    if outing_id:
        from django.http import Http404

        from hiking_plans.outings import contact

        try:
            target = contact(user, outing_id).user
        except Http404:
            fail("CONTACT_UNAVAILABLE", 403)
    else:
        target = target_for(user, body)
    pair = lock_pair(user, target)
    if denied(user, target) or (
        body.get("contact_id")
        and not mutual(pair)
        and not Room.objects.filter(pair=pair).exists()
    ):
        fail("CONTACT_UNAVAILABLE", 403)
    if op == "direct":
        room = Room.objects.get_or_create(
            pair=pair,
            defaults={
                "type": "direct",
                "state": "open",
                "timezone": "Asia/Shanghai",
                "image_enabled": settings.IM_IMAGES,
                "presence_enabled": False,
                "avatar_enabled": False,
            },
        )[0]
        author_for(room, user)
        if outing_id:
            caches["map_chat"].set(
                f"outing-thread:{user.pk}:{room.uuid}", outing_id, 86400
            )
        return detail(get_room(user, room.uuid), user)
    fail("INVALID_ARGUMENT")
