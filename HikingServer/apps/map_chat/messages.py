"""Transactional send, release, receipt lookup, filtered replay and location cleanup."""

import json
from datetime import date, datetime, timedelta
from zoneinfo import ZoneInfo

import regex
from cryptography.fernet import Fernet, InvalidToken
from django.conf import settings
from django.core import signing
from django.db import transaction
from django.db.models import F, Q
from django.utils.dateparse import parse_datetime
from django.utils.timezone import is_naive, now

from .photo_timing import mark as photo_mark
from .core import (
    author_for,
    avatar_page,
    blocked_ids,
    emit,
    fail,
    get_room,
    inbox_for,
    name,
    notify_user,
    other,
    prefs,
    public_author,
    visible_messages,
)
from .models import (
    Event,
    Inbox,
    LocationCleanup,
    Media,
    Message,
    MessageLocation,
    Place,
    PresenceSnapshot,
    Reaction,
    TeamPin,
)
from .rooms import cursor_args, title
from .relationships import limits, reserve, settle, unrestricted
from .journal import collect


def sample(value):
    try:
        stamp = parse_datetime(value)
    except (ValueError, TypeError):
        stamp = None
    if not stamp or is_naive(stamp) or not -10 <= (now() - stamp).total_seconds() <= 60:
        fail("LOCATION_EXPIRED", 409)
    return stamp


def attach(message, body):
    room, user = message.room, message.author.user
    if room.destination_id:
        if "presence_snapshot" not in body or "location" not in body:
            fail("LOCATION_REQUIRED", 422)
        loc = body["location"]
        snap = body["presence_snapshot"]
        boundary = room.destination.active_boundary
        identity = snap["identity"]
        stamp = None
        if identity != "unknown":
            if (
                not boundary
                or boundary.quality != "verified"
                or snap.get("boundary_revision") != boundary.revision
            ):
                fail("BOUNDARY_CHANGED", 409)
            if not snap.get("consent_version"):
                fail("LOCATION_CONSENT_REQUIRED", 422)
            stamp = sample(snap.get("sampled_at"))
        fields = {}
        if loc["state"] == "attached":
            if identity != "onsite" or not loc.get("preview_id"):
                fail("LOCATION_VISIBILITY_CHANGED", 409)
            from .sharing import resolve_preview

            fields = resolve_preview(user, room, loc["preview_id"])
        elif "preview_id" in loc:
            fail("INVALID_ARGUMENT")
        PresenceSnapshot.objects.create(
            message=message,
            identity_label=identity,
            sampled_at=stamp,
            boundary_id=boundary.pk if boundary and stamp else None,
            consent_version=snap.get("consent_version"),
        )
        MessageLocation.objects.create(message=message, state=loc["state"], **fields)
    elif any(
        k in body for k in ("presence_snapshot", "location", "topic_place_id", "observed_at", "entry_kind")
    ):
        if (
            set(body) & {"presence_snapshot", "location", "topic_place_id", "observed_at"}
            or body.get("entry_kind") != "general"
        ):
            fail("INVALID_ARGUMENT")
    if message.kind == "team_pin":
        pin = body["pin"]
        if not room.plan_id or not settings.IM_PIN_KEY:
            fail("PIN_DISABLED", 403)
        route = room.plan.route_version
        if not route or str(route.uuid) != pin["route_version_id"].lower():
            fail("ITINERARY_CHANGED", 409)
        if (
            not (-180 <= pin["point"]["lon"] <= 180 and -90 <= pin["point"]["lat"] <= 90)
            or len(pin["label"]) > 128
        ):
            fail("INVALID_ARGUMENT")
        data = json.dumps([str(message.uuid), pin["point"]]).encode()
        TeamPin.objects.create(
            message=message,
            source=pin["source"],
            sampled_at=sample(pin["sampled_at"]),
            label=pin["label"],
            route_version_id=route.pk,
            point_cipher=Fernet(settings.IM_PIN_KEY).encrypt(data),
            key_version=1,
        )


def validate_body(body):
    kind = body["kind"]
    fields = set(body) & {"body", "media_ids", "pin", "sticker", "presentation", "resource"}
    expected = {
        "text": {"body"},
        "image": {"media_ids"},
        "image_text": {"body", "media_ids"},
        "team_pin": {"pin"},
        "resource": {"resource"},
        "album": {"media_ids", "presentation"} | ({"body"} if "body" in body else set()),
    }
    if expected.get(kind) != fields:
        fail("INVALID_MESSAGE", 422)
    text = body.get("body", "")
    if (
        ("body" in body and not text.strip())
        or len(text.encode()) > 8192
        or len(text.splitlines()) > 8
        or len(regex.findall(r"\X", text)) > 500
        or "\0" in text
    ):
        fail("INVALID_MESSAGE", 422)


def notify_receipt(message):
    if message.author_id and message.author.user_id:
        notify_user(
            message.author.user_id,
            "receipt.changed",
            room_id=str(message.room.uuid),
            client_message_id=str(message.client_message_id),
        )


@collect()
def publish(message):
    if message.state != "pending":
        return
    user = message.author.user
    room = get_room(user, message.room.uuid, write=True)
    message.room = room
    if room.type == "team" and message.submitted_at < room.member.joined_at:
        fail("TEAM_ACCESS_REVOKED", 403)
    if room.pair_id:
        reserve(message)
        settle(message, True)
    message.published_at = now()
    message.expires_at = message.published_at + timedelta(days=30)
    message.state = "published"
    message.version += 1
    message.publish_seq = emit(room, "message.published", message.uuid, message.version)
    message.save()
    if room.destination_id:
        _, created = Inbox.objects.get_or_create(room=room, user=user, defaults={"folder": "main"})
        if created:
            notify_user(user.pk, "inbox.changed", room_id=str(room.uuid))
    else:
        inbox_for(room, user)
    if room.pair_id:
        target = other(room.pair, user)
        stranger = not unrestricted(room.pair) and not limits(room.pair, target)[0].used
        Inbox.objects.get_or_create(
            room=room, user=target, defaults=dict(folder="requests" if stranger else "main", muted=stranger)
        )
    from push_core.sources import published

    published(message)
    if room.destination_id:
        from .core import send_group

        # A single channel event for the room, irrespective of its follower count.
        transaction.on_commit(
            lambda: send_group(f"i.{room.uuid}", dict(type="inbox.changed", room_id=str(room.uuid))),
            robust=True,
        )
        notify_receipt(message)
        return
    rows = Inbox.objects.filter(room=room)
    rows.update(updated_at=now(), revision=F("revision") + 1)
    for uid in rows.values_list("user_id", flat=True):
        notify_user(uid, "inbox.changed", room_id=str(room.uuid))
    notify_receipt(message)


def remove_location(message):
    a = (
        MessageLocation.objects.filter(message=message)
        .exclude(state="removed")
        .update(
            state="removed",
            level=None,
            area=None,
            label=None,
            boundary_id=None,
            sampled_at=None,
            consent_at=None,
            policy_version=None,
        )
    )
    PresenceSnapshot.objects.filter(message=message).update(
        identity_label="unknown", sampled_at=None, boundary_id=None, consent_version=None
    )
    b = TeamPin.objects.filter(message=message, removed_at=None).update(
        point_cipher=None, label=None, sampled_at=None, removed_at=now()
    )
    if a or b:
        message.version += 1
        message.save(update_fields=["version"])
        if message.state == "published":
            emit(message.room, "message.location_removed", message.uuid, message.version)
    return bool(a or b)


def remove(message, state="withdrawn"):
    if message.state not in ("pending", "published"):
        return
    if message.room.pair_id:
        settle(message, False)
    for model in (PresenceSnapshot, MessageLocation, TeamPin, Reaction):
        model.objects.filter(message=message).delete()
    Media.objects.filter(message=message).exclude(state="rejected").update(
        state="cancelled", phase="purge", generation=F("generation") + 1, expires_at=now()
    )
    if state != "expired" and (message.extension or {}).get("outing"):
        from hiking_plans.models import OutingInvite

        if OutingInvite.objects.filter(uuid=message.uuid, room=message.room, state="pending").update(
            state="revoked"
        ):
            for uid in (message.room.pair.user_low_id, message.room.pair.user_high_id):
                notify_user(uid, "services.changed", kind="outing")
    from push_core.events import cancel

    cancel("chat", message.uuid, reason="withdrawn")
    if (message.extension or {}).get("outing"):
        cancel("invite", message.uuid)
    if message.kind == "team_card":
        from .models import TeamCard
        from hiking_plans.models import PlanAnnouncement

        card = TeamCard.objects.filter(message=message)
        if state != "expired":
            PlanAnnouncement.objects.filter(pk__in=card.values("announcement_id")).update(withdrawn_at=now())
        card.update(state="closed", pinned=False, pin_cipher=None, payload={})
    if not (message.extension or {}).get("forward_source"):
        for forwarded in Message.objects.filter(forwardref__root=message, state="published").order_by(
            "room_id", "id"
        ):
            from .models import Room

            forwarded.room = Room.objects.select_for_update().get(pk=forwarded.room_id)
            remove(forwarded, state)
    message.state = state
    message.removed_at = now()
    message.version += 1
    message.body = message.extension = message.observed_at = None
    message.nickname_snapshot = message.topic_name_snapshot = message.topic_place = None
    message.save()
    if message.publish_seq is not None:
        emit(message.room, "message.removed", message.uuid, message.version)
    notify_receipt(message)


def project_many(rows, user, reveal=None):
    rows = list(rows)
    if not rows:
        return []
    room = rows[0].room
    ids = [m.pk for m in rows]
    replies = [m.reply_to_id for m in rows if m.reply_to_id]
    targets = visible_messages(room, user).filter(pk__in=replies).in_bulk() if replies else {}
    media = {}
    for item in Media.objects.filter(message_id__in=ids, state="ready").order_by("ordinal"):
        media.setdefault(item.message_id, []).append(item)
    reactions = {}
    for mid, key, uid in (
        Reaction.objects.filter(message_id__in=ids)
        .exclude(user_id__in=blocked_ids(user))
        .values_list("message_id", "reaction_key", "user_id")
    ):
        item = reactions.setdefault(mid, {}).setdefault(key, dict(key=key, count=0, mine=False))
        item["count"] += 1
        item["mine"] |= uid == user.pk
    cutoffs = {}
    identities = {}
    locations = {}
    if room.destination_id or room.plan_id:
        from django.db.models import Max

        authors = [m.author.user_id for m in rows if m.author_id]
        cutoffs = dict(
            LocationCleanup.objects.filter(Q(room=None) | Q(room=room), user_id__in=authors)
            .values("user_id")
            .annotate(cut=Max("cutoff"))
            .values_list("user_id", "cut")
        )
    if room.destination_id:
        identities = dict(
            PresenceSnapshot.objects.filter(message_id__in=ids).values_list("message_id", "identity_label")
        )
        locations = {
            x.message_id: x for x in MessageLocation.objects.filter(message_id__in=ids, state="attached")
        }
    portraits = avatar_page(m.author.user for m in rows if m.author_id and not m.author.disabled_at)
    return [
        _project(
            m, user, targets, media, reactions, cutoffs, identities, locations, portraits, m.pk == reveal
        )
        for m in rows
    ]


def project(message, user):
    return project_many([message], user)[0]


def _sender_preview(media, message, user):
    """Grant only the sender a short-lived *presentation* of their own verified upload.

    A future crop, redaction or moderation transform must disable this projection.
    No OSS location, validator or authorization for a derivative is implied.
    """
    if (
        not settings.IM_SENDER_PREVIEW
        or not settings.IM_IMAGES
        or message.state != "published"
        or not message.published_at
        or (message.extension or {}).get("forward_source")
        or media.message_id != message.pk
        or media.owner_id != user.pk
        or media.room_id != message.room_id
        or media.state != "ready"
        or media.phase != "ready"
        or media.mime != "image/jpeg"
        or not media.upload_md5
        or not media.source_key.startswith("hiking/im/master/")
        or media.byte_count <= 0
        or not regex.fullmatch("[0-9a-f]{64}", media.sha256)
    ):
        return {}
    current = now()
    # Only a freshly authorized server projection may renew. Bucket relative to
    # publication for deterministic receipt / WS replay, with at most 5 min left.
    if current < message.published_at:
        return {}
    step = timedelta(minutes=4)
    start = message.published_at + ((current - message.published_at) // step) * step
    expiry = min(message.expires_at, media.expires_at, start + timedelta(minutes=5))
    if expiry <= current:
        return {}
    return {
        "sender_preview": {
            "client_media_id": str(media.client_media_id),
            "byte_count": media.byte_count,
            "sha256": media.sha256,
            "read_valid_until": expiry,
        }
    }


def _project(
    message, user, targets, attachments, reactions, cutoffs, identities, locations, portraits, reveal=False
):
    mine = bool(message.author_id and message.author.user_id == user.pk)
    result = dict(
        id=str(message.uuid),
        room_id=str(message.room.uuid),
        version=message.version,
        publish_seq=str(message.publish_seq),
        author=public_author(message.author, portraits) if message.author_id else None,
        mine=mine,
        kind=message.kind,
        schema_version=message.schema_version,
        submitted_at=message.submitted_at,
        published_at=message.published_at,
        expires_at=message.expires_at,
    )
    if mine:
        result["client_message_id"] = str(message.client_message_id)
    if (message.extension or {}).get("outing"):
        result["outing"] = True
    if message.body:
        result["body"] = message.body
    if message.topic_place_id:
        result["topic"] = dict(id=str(message.topic_place.uuid), name=message.topic_name_snapshot)
    if message.observed_at:
        result["observed_at"] = message.observed_at
    if message.reply_to_id:
        target = targets.get(message.reply_to_id)
        result["reply_to"] = dict(id=str(message.reply_to.uuid), available=bool(target))
        if target and target.body:
            result["reply_to"]["excerpt"] = target.body[:64]
    extra = message.extension or {}
    if message.kind in ("image", "image_text", "album"):
        folded = not reveal and not mine and message.room.pair_id and not unrestricted(message.room.pair)
        result["attachments"] = [
            (
                dict(ordinal=m.ordinal, visibility="folded")
                if folded
                else dict(
                    media_id=str(m.uuid),
                    ordinal=m.ordinal,
                    source=m.source,
                    width=m.width,
                    height=m.height,
                    quality=m.quality,
                    available_variants=["thumb", "display"] + (["high"] if m.quality == "high" else []),
                    version=m.generation,
                    visibility="visible",
                    **(_sender_preview(m, message, user) if mine else {}),
                )
            )
            for m in attachments.get(message.pk, [])
        ]
        if message.kind == "album":
            result["presentation"] = extra["presentation"]
    if extra.get("forward_note"):
        result["forward_note"] = extra["forward_note"]
    if message.kind == "resource":
        from .collaboration import resource
        from .models import ResourceRef

        valid = ResourceRef.objects.filter(message=message, invalidated_at=None).exists()
        result["resource"] = (valid and resource(extra["resource"], user)) or {
            "type": extra["resource"]["type"],
            "unavailable": True,
        }
    if message.kind == "team_card":
        from .collaboration import project_card
        from .models import TeamCard

        card = TeamCard.objects.filter(uuid=extra["card_id"]).first()
        if card:
            result["card"] = project_card(card, user)
            if card.message_id != message.pk:
                result["card"].update(
                    state="superseded",
                    payload={},
                    summary="内容已更新",
                    allowed_actions=[],
                    superseded_by=card.version,
                    my_state=dict(checked_ids=[], personal_revision=0, acknowledged_at=None),
                    counts=dict(done=0, total=0, pending=0),
                )
    result["reactions"] = list(reactions.get(message.pk, {}).values())
    if message.author_id and (message.room.destination_id or message.kind == "team_pin"):
        cutoff = cutoffs.get(message.author.user_id)
        hidden = cutoff and cutoff >= message.submitted_at
        if message.room.destination_id:
            result["identity"] = identities.get(message.pk, "unknown") if not hidden else "unknown"
            loc = locations.get(message.pk)
            if loc and not hidden:
                result["location"] = dict(level=loc.level, label=loc.label)
        elif not hidden and settings.IM_PIN_KEY:
            pin = TeamPin.objects.filter(message=message, removed_at=None).first()
            if pin and pin.point_cipher:
                from hiking_routes.models import RouteVersion

                try:
                    mid, point = json.loads(Fernet(settings.IM_PIN_KEY).decrypt(bytes(pin.point_cipher)))
                except InvalidToken:
                    return result
                route = RouteVersion.objects.filter(pk=pin.route_version_id).first()
                if route and mid == str(message.uuid):
                    result["pin"] = dict(
                        source=pin.source,
                        point=point,
                        label=pin.label,
                        sampled_at=pin.sampled_at,
                        route_version_id=str(route.uuid),
                    )
    return result


def receipt(message, user):
    result = dict(
        client_message_id=str(message.client_message_id),
        message_id=str(message.uuid),
        state=message.state,
        version=message.version,
        submitted_at=message.submitted_at,
    )
    if message.state == "pending":
        result["phase"] = (
            Media.objects.filter(message=message).values_list("phase", flat=True).first() or "processing"
        )
    if message.publish_seq:
        result.update(publish_seq=str(message.publish_seq), published_at=message.published_at)
    if message.reason_code:
        result["reason_code"] = message.reason_code
    if message.state == "published":
        if message.expires_at <= now():
            result["state"] = "expired"
        elif visible_messages(message.room, user).filter(pk=message.pk).exists():
            result["message"] = project(message, user)
    if message.room.pair_id and not unrestricted(message.room.pair):
        q, reply = limits(message.room.pair, user)
        if not reply:
            result["remaining"] = 3 - q.used - q.reserved
            result["reserved"] = q.reserved
    return result


def check_send_limits(user, room, body):
    if not settings.IM_TEXT_ENABLED:
        fail("ROOM_READ_ONLY", 403)
    if body.get("body"):
        import unicodedata

        normalized = unicodedata.normalize("NFKC", body["body"]).casefold()
        if any(term in normalized for term in settings.IM_BLOCKED_TERMS):
            fail("TEXT_REJECTED", 422)
    stamp = now()
    sent = Message.objects.filter(author__user=user, submitted_at__gte=stamp - timedelta(minutes=1))
    # Allow conversational bursts only for established one-to-one text.
    # Keep account, media, public rooms and pre-reply quotas unchanged.
    burst = 12 if room.pair_id and body.get("kind") == "text" and unrestricted(room.pair) else 5
    if (
        sent.count() >= 20
        or sent.filter(room=room, submitted_at__gte=stamp - timedelta(seconds=10)).count() >= burst
        or ("media_ids" in body and sent.filter(kind__in=["image", "image_text", "album"]).count() >= 3)
    ):
        fail("RATE_LIMITED", 429, retry_after=10)


def send(request, body, room):
    if body.get("media_ids"):
        photo_mark("message_begin", body["client_message_id"])
    user = request.user
    old = Message.objects.filter(author__user=user, client_message_id=body["client_message_id"]).first()
    if old:
        if old.room_id != room.pk or old.request_hash != request.im_digest:
            fail("CLIENT_ID_CONFLICT", 409)
        return receipt(old, user)
    if request.im_replay:
        fail("RECEIPT_EXPIRED", 410)
    from .core import validate_write

    validate_write(room, user)
    validate_body(body)
    generations = body.get("upload_generations")
    if generations is not None and len(generations) != len(body.get("media_ids", [])):
        fail("INVALID_ARGUMENT")
    check_send_limits(user, room, body)
    reply = topic = None
    if "reply_to_id" in body:
        reply = visible_messages(room, user).filter(uuid=body["reply_to_id"]).first()
        if not reply:
            fail("MESSAGE_NOT_FOUND", 404)
    if "topic_place_id" in body:
        topic = Place.objects.filter(
            room=room, uuid=body["topic_place_id"], state__in=Place.MENTIONABLE_STATES
        ).first()
        if not topic:
            fail("PLACE_NOT_FOUND", 404)
    # Lock the same row as DELETE/complete before creating any message or
    # reserving a stranger quota. Legitimate retries returned the receipt above.
    items = []
    if "media_ids" in body:
        from .media import allow_new_image

        allow_new_image(request, room)
        ids = [str(mid).lower() for mid in body["media_ids"]]
        if len(set(ids)) != len(ids):
            fail("INVALID_MESSAGE", 422)
        if len(ids) > 1 and room.pair_id and not unrestricted(room.pair):
            fail("STRANGER_LIMIT_REACHED", 403)
        locked = {
            str(m.uuid): m
            for m in Media.objects.select_for_update()
            .filter(uuid__in=ids, room=room, owner=user)
            .order_by("pk")
        }
        for ordinal, mid in enumerate(ids):
            m = locked.get(mid)
            if not m:
                fail("MEDIA_UNAVAILABLE", 409, ordinal=ordinal)
            if m.message_id:
                fail("MEDIA_BOUND", 409, ordinal=ordinal)
            if m.expires_at <= now() or m.state == "expired":
                fail("MEDIA_EXPIRED", 410, ordinal=ordinal)
            if generations and m.generation != generations[ordinal]:
                fail("STALE_GENERATION", 409)
            if generations and m.state in ("allocated", "uploaded", "processing"):
                m.ordinal = ordinal
                items.append(m)
                continue
            if m.state != "ready" or not m.source_key:
                fail(
                    "MEDIA_NOT_READY",
                    409,
                    ordinal=ordinal,
                    retryable=m.state in ("allocated", "uploaded", "processing"),
                )
            m.ordinal = ordinal
            items.append(m)
    if "resource" in body:
        from .collaboration import resource

        if room.pair_id and not unrestricted(room.pair):
            fail("STRANGER_LIMIT_REACHED", 403)
        if not resource(body["resource"], user):
            fail("RESOURCE_UNAVAILABLE", 404)
    from push_core.sources import mentions

    message = Message.objects.create(
        room=room,
        extension=(mentions(room, user, body.get("mention_author_ids")) or {})
        | {k: body[k] for k in ("presentation", "resource") if k in body},
        author=author_for(room, user),
        client_message_id=body["client_message_id"],
        request_hash=request.im_digest,
        kind=body["kind"],
        entry_kind=body.get("entry_kind", "general"),
        body=body.get("body"),
        reply_to=reply,
        topic_place=topic,
        topic_name_snapshot=topic.name if topic else None,
        room_name_snapshot=title(room, user),
        nickname_snapshot=name(user),
        state="pending",
        observed_at=parse_datetime(body["observed_at"]) if "observed_at" in body else None,
    )
    if "resource" in body:
        from .collaboration import bind_resource

        bind_resource(message, body["resource"])
    attach(message, body)
    if room.pair_id:
        reserve(message)
    if any(item.state != "ready" for item in items):
        from .media import enqueue
        for item in items:
            item.message = message
            if item.state == "allocated":
                item.state = item.phase = "uploaded"
            item.save()
            if item.state == "uploaded":
                enqueue(item)
        photo_mark("intent", message.client_message_id, link=message.uuid)
        return receipt(message, user), 202
    publish(message)
    if items:
        photo_mark("published", message.client_message_id, link=message.uuid)
        for item in items:
            item.message = message
            item.expires_at = message.expires_at
        Media.objects.bulk_update(items, ["message", "ordinal", "expires_at"])
    result = receipt(message, user)
    if items:
        photo_mark("receipt_built", message.client_message_id)
    return result, 201


def event_for(event, room, user, projections=None, removed=None):
    result = dict(
        seq=str(event.seq), kind=event.kind, subject_id=str(event.subject_uuid), version=event.subject_version
    )
    if (
        event.kind == "resource.invalidated"
        and not visible_messages(room, user).filter(uuid=event.subject_uuid).exists()
    ):
        return
    if event.kind.startswith("card."):
        from .collaboration import visible_cards

        if not visible_cards(room, user).filter(uuid=event.subject_uuid).exists():
            return
    if event.kind.startswith("message."):
        if room.plan_id and event.seq < room.member.visible_from_seq:
            return
        if event.kind == "message.removed":
            if removed is not None:
                return result if event.subject_uuid in removed else None
            msg = Message.objects.filter(room=room, uuid=event.subject_uuid).first()
            if (
                not msg
                or (room.plan_id and msg.publish_seq < room.member.visible_from_seq)
                or (msg.author_id and msg.author.user_id in blocked_ids(user))
            ):
                return
        else:
            if projections is not None:
                msg = projections.get(str(event.subject_uuid))
                if not msg:
                    return
                return dict(**{**result, "version": msg["version"]}, message=msg)
            msg = visible_messages(room, user).filter(uuid=event.subject_uuid).first()
            if not msg:
                return
            result["version"] = msg.version
            result["message"] = project(msg, user)
    return result


def events(room, user, body, revision):
    after = int(body["after"])
    through = int(body.get("through", room.last_seq))
    if body["visibility_revision"] != revision or after < room.min_after:
        fail("CURSOR_EXPIRED", 410)
    if not after <= through <= room.last_seq:
        fail("INVALID_ARGUMENT")
    rows = list(
        Event.objects.filter(room=room, seq__gt=after, seq__lte=through).order_by("seq")[
            : body.get("limit", 200)
        ]
    )
    scanned = rows[-1].seq if rows else through
    subjects = [r.subject_uuid for r in rows]
    projections = {
        m["id"]: m for m in project_many(visible_messages(room, user).filter(uuid__in=subjects), user)
    }
    removed = Message.objects.filter(room=room, uuid__in=subjects, publish_seq__isnull=False).exclude(
        author__user_id__in=blocked_ids(user) if room.type != "direct" else []
    )
    if room.plan_id:
        removed = removed.filter(publish_seq__gte=room.member.visible_from_seq)
    tombstones = set(removed.values_list("uuid", flat=True))
    return dict(
        events=[item for row in rows if (item := event_for(row, room, user, projections, tombstones))],
        scanned_through=str(scanned),
        watermark=str(through),
        has_more=scanned < through,
        visibility_revision=revision,
    )


def history(room, user, body, revision, anchor=None):
    import hashlib
    import unicodedata

    def normalized(value):
        return unicodedata.normalize("NFKC", value).casefold()

    rows = visible_messages(room, user).filter(publish_seq__lte=room.last_seq)
    epoch = room.member.membership_epoch if room.plan_id else 0
    scope = f"history:{room.uuid}:{revision}:{epoch}"
    base = dict(watermark=str(room.last_seq), visibility_revision=revision)

    def coverage(lo, hi):
        return dict(
            lo=str(lo),
            hi=str(hi),
            reached_start=lo <= 1,
            reached_end=hi == room.last_seq,
            generation_hint=f"scope-{revision}-m{epoch}",
        )

    if anchor:
        selected = rows.filter(uuid=anchor).first()
        if not selected:
            fail("MESSAGE_NOT_FOUND", 404)
        left, right = body.get("before", 15), body.get("after", 15)
        before = list(rows.filter(publish_seq__lt=selected.publish_seq).order_by("-publish_seq")[: left + 1])
        after = list(rows.filter(publish_seq__gt=selected.publish_seq).order_by("publish_seq")[: right + 1])
        items = before[:left][::-1] + [selected] + after[:right]
        _, encode = cursor_args({}, user, scope)
        lo = items[0].publish_seq if len(before) > left else 0
        hi = items[-1].publish_seq if len(after) > right else room.last_seq
        return dict(
            **base,
            anchor_id=str(anchor),
            items=project_many(items, user, selected.pk if body.get("reveal") else None),
            coverage=coverage(lo, hi),
            before_cursor=encode(["before", lo, 0, room.last_seq]) if len(before) > left else None,
            after_cursor=encode(["after", hi, 0, room.last_seq]) if len(after) > right else None,
        )

    query = normalized(body.get("q", "").strip())
    if "q" in body and (not query or len(regex.findall(r"\X", query)) > 64):
        fail("INVALID_ARGUMENT")
    if body.get("media_only") and body.get("location_only"):
        fail("INVALID_ARGUMENT")
    args = {k: v for k, v in body.items() if k not in ("q", "before_seq", "after_seq", "limit")}
    if query:
        args["digest"] = hashlib.sha256(query.encode()).hexdigest()
    cursor, encode = cursor_args(args, user, scope)
    lower = int(body.get("after_seq", 0))
    upper = int(body.get("before_seq", room.last_seq + 1)) - 1
    if cursor:
        if "before_seq" in body or "after_seq" in body:
            fail("INVALID_ARGUMENT")
        direction, edge, lower, upper = cursor
    else:
        direction, edge = "before", upper + 1
    if not 0 <= lower <= upper <= room.last_seq:
        fail("INVALID_ARGUMENT")
    filtered = (
        query
        or body.get("day")
        or body.get("media_only")
        or body.get("location_only")
        or (body.get("place_id") or body.get("author_scope", "all") != "all")
    )
    if not filtered and not cursor and "before_seq" not in body and "after_seq" not in body:
        read = Inbox.objects.filter(room=room, user=user).values_list("last_read_seq", flat=True).first() or 0
        unread = rows.exclude(author__user=user).filter(publish_seq__gt=read)
        first = unread.order_by("publish_seq").values_list("uuid", flat=True).first()
        base.update(first_unread_id=str(first) if first else None, unread_count=unread.count())
    if body.get("day"):
        d = date.fromisoformat(body["day"])
        start = datetime(d.year, d.month, d.day, tzinfo=ZoneInfo(room.timezone))
        rows = rows.filter(published_at__gte=start, published_at__lt=start + timedelta(days=1))
    if body.get("media_only"):
        rows = rows.filter(kind__in=["image", "image_text", "album"])
    if body.get("place_id"):
        rows = rows.filter(topic_place__uuid=body["place_id"])
    if body.get("author_scope") == "mine":
        rows = rows.filter(author__user=user)
    if body.get("author_scope") == "replies":
        rows = rows.filter(reply_to__author__user=user)
    forward = direction == "after"
    rows = rows.filter(publish_seq__gt=lower, publish_seq__lte=upper)
    rows = (
        rows.filter(publish_seq__gt=edge).order_by("publish_seq")
        if forward
        else rows.filter(publish_seq__lt=edge).order_by("-publish_seq")
    )
    limit = body.get("limit", 30)
    if body.get("location_only"):
        rows = rows.filter(
            Q(pk__in=MessageLocation.objects.filter(state="attached").values("message_id"))
            | Q(pk__in=TeamPin.objects.filter(removed_at=None).values("message_id"))
        )
    if query or body.get("location_only"):
        # Stream visible candidate keys. Avoid loading profiles and signed avatars for nonmatches.
        matches = []
        for pk, text in rows.values_list("pk", "body").iterator(chunk_size=128):
            if query and query not in normalized(text or ""):
                continue
            if body.get("location_only"):
                candidate = rows.filter(pk=pk).first()
                if candidate is None:
                    continue
                value = project(candidate, user)
                if "pin" not in value and "location" not in value:
                    continue
            matches.append(pk)
            if len(matches) > limit:
                break
        rows = rows.filter(pk__in=matches)
    items = list(rows[: limit + 1])
    more = encode([direction, items[limit - 1].publish_seq, lower, upper]) if len(items) > limit else None
    items = items[:limit] if forward else items[:limit][::-1]
    lo = edge + 1 if forward else (items[0].publish_seq if more else lower + 1)
    hi = (items[-1].publish_seq if more else upper) if forward else edge - 1
    return dict(
        **base,
        items=project_many(items, user),
        next_cursor=more,
        server_time=now(),
        coverage=None if filtered or (lo > hi and hi != 0) else coverage(min(lo, hi), hi),
    )


def candidates(user, room_id, cutoff):
    rows = Message.objects.filter(
        author__user=user, submitted_at__lte=cutoff, state__in=["pending", "published"]
    )
    if room_id:
        rows = rows.filter(room_id=room_id)
    return rows.filter(
        Q(pk__in=MessageLocation.objects.exclude(state="removed").values("message"))
        | Q(pk__in=TeamPin.objects.filter(removed_at=None).values("message"))
    )


def cleanup(op, user, body, **kwargs):
    if op == "cleanupPreview":
        room = get_room(user, body["room_id"]) if body.get("room_id") else None
        rid = room.pk if room else None
        cutoff = now()
        return dict(
            scope=str(room.uuid) if room else "all",
            cutoff=cutoff,
            count=candidates(user, rid, cutoff).count(),
            confirmation_token=signing.dumps([user.pk, rid, cutoff.isoformat()], salt="im.cutoff"),
        )
    if op == "startCleanup":
        try:
            uid, rid, stamp = signing.loads(body["confirmation_token"], salt="im.cutoff", max_age=300)
        except signing.BadSignature:
            fail("CONFIRMATION_EXPIRED", 409)
        if uid != user.pk:
            fail("CONFIRMATION_EXPIRED", 409)
        job = LocationCleanup.objects.create(
            user=user, room_id=rid, cutoff=parse_datetime(stamp), state="pending", affected_count=0
        )
        from .tasks import cleanup_locations

        transaction.on_commit(lambda: cleanup_locations.delay(job.pk), robust=True)
    else:
        job = LocationCleanup.objects.filter(user=user, uuid=kwargs["job_id"]).first()
        if not job:
            fail("JOB_NOT_FOUND", 404)
    result = dict(job_id=str(job.uuid), state=job.state, affected_count=job.affected_count)
    if job.completed_at:
        result["completed_at"] = job.completed_at
    return result, 202 if op == "startCleanup" else 200


@transaction.atomic
def handle(op, request, body, **kwargs):
    user = request.user
    if op in {"cleanupPreview", "cleanupStatus", "startCleanup"}:
        return cleanup(op, user, body, **kwargs)
    room = get_room(
        user,
        kwargs["room_id"],
        write=op in {"react", "unreact"},
        lock=request.method != "GET" and op != "searchMessages",
    )
    if op == "send":
        return send(request, body, room)
    if op == "events":
        return events(room, user, body, prefs(user).visibility_revision)
    if op in {"history", "messageContext", "searchMessages"}:
        return history(room, user, body, prefs(user).visibility_revision, kwargs.get("message_id"))
    if op == "lookupReceipt":
        msg = Message.objects.filter(
            room=room, author__user=user, client_message_id=kwargs["client_message_id"]
        ).first()
        if not msg:
            fail("RECEIPT_NOT_FOUND", 404)
        return receipt(msg, user)
    if op in {"withdraw", "removeLocation"}:
        msg = (
            Message.objects.select_for_update()
            .filter(room=room, author__user=user, uuid=kwargs["message_id"])
            .first()
        )
        if not msg:
            fail("MESSAGE_NOT_FOUND", 404)
        if op == "withdraw":
            remove(msg)
            return receipt(msg, user)
        remove_location(msg)
        return dict(ok=True)
    msg = visible_messages(room, user).filter(uuid=kwargs["message_id"]).first()
    if not msg:
        fail("MESSAGE_NOT_FOUND", 404)
    if kwargs["key"] not in {"heart", "like", "thanks", "laugh", "check"} or (
        room.pair_id and not unrestricted(room.pair)
    ):
        fail("REACTION_DISABLED", 403)
    author_for(room, user)
    fields = dict(user=user, message=msg, reaction_key=kwargs["key"])
    changed = (
        Reaction.objects.get_or_create(**fields)[1]
        if op == "react"
        else Reaction.objects.filter(**fields).delete()[0]
    )
    if changed:
        msg.version += 1
        msg.save()
        emit(room, "message.updated", msg.uuid, msg.version)
    return dict(ok=True)
