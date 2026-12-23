"""Business hooks called inside the corresponding mutation transaction."""

from datetime import timedelta
from uuid import uuid4

from django.db import transaction
from django.utils.timezone import now

from .catalog import SCENES
from .events import ACTIVE, cancel, emit, frame, touch
from .models import Delivery, Notice, PlaceFanout


def mentions(room, user, requested):
    from map_chat.core import blocked_ids, fail
    from map_chat.models import Author, TeamMember

    if not requested:
        return None
    if room.pair_id or len(requested) > 10:
        fail("INVALID_ARGUMENT")
    authors = (
        Author.objects.filter(
            room=room, public_uuid__in=requested, disabled_at=None, user__is_active=True
        )
        .exclude(user=user)
        .exclude(user_id__in=blocked_ids(user))
    )
    if room.type == "team":
        authors = authors.filter(
            user_id__in=TeamMember.objects.filter(room=room, revoked_at=None).values(
                "user_id"
            )
        )
    refs = list(authors.values_list("public_uuid", flat=True))
    if len(refs) != len(requested):
        fail("INVALID_ARGUMENT")
    return {"mentions": [str(r) for r in refs]}


def _project(message, rows):
    from map_chat.core import Failure, get_room, visible_messages
    from map_chat.models import Author

    mentioned = set(
        Author.objects.filter(
            room=message.room,
            public_uuid__in=(message.extension or {}).get("mentions", []),
            disabled_at=None,
        ).values_list("user_id", flat=True)
    )
    reply = message.reply_to
    for row in (
        rows.select_related("user")
        .filter(user__is_active=True)
        .exclude(user_id=message.author.user_id)
        .order_by("user_id")
    ):
        try:
            room = get_room(row.user, message.room.uuid)
        except Failure:
            continue
        visible = visible_messages(room, row.user)
        if (
            row.last_read_seq >= message.publish_seq
            or not visible.filter(pk=message.pk).exists()
        ):
            continue
        meta = dict(
            room_id=str(room.uuid), room_type=room.type, publish_seq=message.publish_seq
        )
        if room.type == "team":
            meta["membership_epoch"] = room.member.membership_epoch
        scene = {"direct": "direct", "team": "team", "destination": "place"}[room.type]
        if row.folder == "requests":
            scene = "request"
        elif row.user_id in mentioned:
            scene = "mention"
        elif (
            reply
            and reply.author_id
            and reply.author.user_id == row.user_id
            and visible.filter(pk=reply.pk).exists()
        ):
            scene = "reply"
        emit(
            "im." + scene,
            key=message.uuid,
            user_id=row.user_id,
            source_type="chat",
            source_id=message.uuid,
            revision=message.version,
            meta=meta,
            expires_at=message.published_at
            + timedelta(seconds=SCENES["im." + scene].ttl),
        )


def _subscriptions(message):
    from django.db.models import Q
    from map_chat.models import Inbox

    # Filter before slicing. Passive visits to a place do not subscribe a user.
    selected = Q(mute_preference="notify") | Q(followed=True, mute_preference="default")
    if (message.extension or {}).get("mentions"):
        selected |= Q(mute_preference="mentions")
    return Inbox.objects.filter(
        selected, room=message.room, subscription_after_seq__lt=message.publish_seq
    )


def published(message):
    from map_chat.models import Inbox

    if (message.extension or {}).get("outing") or (message.kind == "team_card" and (message.extension or {}).get("kind") == "notice"):
        return  # the invitation owns the notification
    rows = Inbox.objects.filter(room=message.room)
    if message.room.destination_id:
        last = (
            _subscriptions(message).order_by("-pk").values_list("pk", flat=True).first()
        )
        if last:
            PlaceFanout.objects.get_or_create(message=message, defaults={"upper": last})
    else:
        _project(message, rows)


@transaction.atomic
def expand(pk):
    item = PlaceFanout.objects.select_for_update().filter(pk=pk, done=False).first()
    if not item:
        return
    msg = item.message
    if (
        msg.state != "published"
        or not msg.author_id
        or msg.published_at < now() - timedelta(minutes=10)
    ):
        item.done = True
    else:
        rows = _subscriptions(msg).filter(pk__gt=item.cursor, pk__lte=item.upper)
        ids = list(rows.order_by("pk").values_list("pk", flat=True)[:500])
        if ids:
            _project(msg, rows.filter(pk__in=ids))
            item.cursor = ids[-1]
        item.done = len(ids) < 500
    item.save(update_fields=["done", "cursor"])


@transaction.atomic
def read_chat(user_id, room, seq, *, previous=0):
    """Mirror a committed Inbox watermark without creating service notifications.

    The caller holds the room lock and already established the visible maximum.
    Chat rows never enter U10, so a single counter frame suffices for this range.
    """
    from django.db.models import F, Value
    from django.db.models.functions import Replace

    from map_chat.core import visible_messages
    from map_chat.models import TeamMember

    rows = Notice.objects.filter(
        user_id=user_id,
        group__in=("chat", "requests"),
        intent__source_type="chat",
        intent__meta__room_id=str(room.uuid),
        intent__meta__publish_seq__gt=previous,
        intent__meta__publish_seq__lte=seq,
    )
    if room.type == "team":
        member = TeamMember.objects.filter(
            user_id=user_id, room=room, revoked_at=None
        ).first()
        if not member or member.itinerary_revision != room.plan.itinerary_revision:
            return
        rows = rows.filter(
            intent__meta__membership_epoch=member.membership_epoch,
            intent__meta__publish_seq__gte=member.visible_from_seq,
        )
    # Include superseded deliveries. Withdrawing the latest item may otherwise
    # reactivate a previously merged notification that has already been read.
    stamp = now()
    Delivery.objects.filter(
        notice_id__in=rows.values("pk"),
        status__in=(*ACTIVE, "superseded"),
    ).update(status="cancelled", reason="read_elsewhere", updated_at=stamp)
    visible = (
        visible_messages(room, user_id)
        .filter(publish_seq__gt=previous, publish_seq__lte=seq)
        .order_by()
    )
    # Intent stores public UUID strings with dashes. Django's UUID columns on
    # SQLite and MySQL use 32 hex digits, so normalize on the projection side.
    unread = (
        rows.filter(read_at=None, hidden_at=None)
        .alias(source_uuid=Replace("intent__source_id", Value("-"), Value("")))
        .filter(source_uuid__in=visible.values("uuid"))
    )
    unread.update(read_at=stamp, updated_at=stamp, revision=F("revision") + 1)
    frame(user_id, "counter.changed", room_id=str(room.uuid), read_through=str(seq))


def plan_event(plan, row):
    if row.kind == "cancelled":
        cancel("plan", plan.uuid)
        cancel("approval", plan.uuid)
    if row.kind == "itinerary_changed":
        cancel("plan", plan.uuid, scene="plan.meet_reminder")
    approval = row.kind in ("application_pending", "application_refreshed")
    emit(
        "plan." + row.kind,
        key=row.uuid,
        user_id=row.recipient_id,
        source_type="approval" if approval else "plan",
        source_id=plan.uuid,
        revision=row.plan_revision,
        meta=dict(
            plan_notice_id=row.pk,
            subject=row.subject,
            time_rev=plan.itinerary_revision,
            **(
                {"decision_actor_id": plan.organizer_id}
                if row.kind in ("application_approved", "application_rejected")
                else {}
            ),
        ),
        expires_at=(
            plan.meet_at - timedelta(hours=22) if row.kind == "meet_reminder" else None
        ),
    )


def plan_read(row):
    for notice in Notice.objects.filter(
        user_id=row.recipient_id,
        intent__meta__plan_notice_id=row.id,
        read_at=None,
        intent__source_id=str(row.plan.uuid),
    ):
        touch(notice, {"read_at": row.read_at})


def invitation(item, actor=None):
    state = item.state
    cancel("invite", item.uuid)
    if state == "expired":
        return
    target = item.recipient_id if state in ("pending", "revoked") else item.sender_id
    if state == "left":
        if not actor:
            return
        target = item.recipient_id if actor.pk == item.sender_id else item.sender_id
    scene = "outing." + ("invited" if state == "pending" else state)
    emit(
        scene,
        key=f"{item.uuid}:{state}",
        user_id=target,
        source_type="invite",
        source_id=item.uuid,
        meta={
            "state": state,
            **({"decision_actor_id": item.recipient_id} if state == "accepted" else {}),
        },
    )


def trail(plan, kind, users, *, entry=None):
    key = entry.uuid if entry else uuid4()
    if kind == "ended":
        cancel("trail", plan.uuid)
    for uid in sorted(set(users) - {None}):
        emit(
            "trail." + kind,
            key=key,
            user_id=uid,
            source_type="trail",
            source_id=plan.uuid,
            revision=plan.revision,
            meta={
                "request_id": str(entry.uuid) if entry else "",
                "route_rev": plan.route_revision,
            },
        )


def follow(record):
    from hiking_routes.models import HikingFollow
    from hiking_routes.profiles import visible_profiles

    if not visible_profiles(record.target).filter(user_id=record.follower_id).exists():
        return
    mutual = HikingFollow.objects.filter(
        follower_id=record.target_id, target_id=record.follower_id
    ).exists()
    emit(
        "social.mutual" if mutual else "social.followed",
        key=record.pk,
        user_id=record.target_id,
        source_type="profile",
        source_id=record.follower_id,
        meta={"follow_id": record.pk},
    )


def unfollow(user, peer):
    for notice in Notice.objects.filter(
        user=peer,
        intent__source_type="profile",
        intent__source_id=str(user.pk),
        hidden_at=None,
    ):
        touch(notice, {"hidden_at": now()})
    for notice in Notice.objects.filter(
        user=user,
        intent__scene="social.mutual",
        intent__source_id=str(peer.pk),
        hidden_at=None,
    ):
        touch(notice, {"hidden_at": now()})
