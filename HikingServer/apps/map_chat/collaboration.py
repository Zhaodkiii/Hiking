"""Authorized resource projections and versioned, room-owned team cards."""

import json
from datetime import timedelta
from uuid import uuid4

from cryptography.fernet import Fernet, InvalidToken
from django.conf import settings
from django.db.models import F
from django.utils.dateparse import parse_datetime
from django.utils.timezone import now
from hiking_plans.extras import record_event
from hiking_plans.presentation import effective_join_state, occupied, public_plans
from hiking_routes.models import Destination, RouteVersion

from . import messages
from .core import author_for, avatar_page, emit, fail, get_room, public_author
from .models import CardProgress, CardReminder, Message, Room, TeamCard, TeamMember
from .personal import page

OPS = {
    "createRally",
    "updateRally",
    "createChecklist",
    "updateChecklist",
    "markEquipment",
    "readCard",
    "ackCard",
    "cardMembers",
    "remindMembers",
    "closeCard",
    "reviseNotice",
    "listTeamCards",
}
MANAGE = OPS - {"readCard", "markEquipment", "ackCard", "listTeamCards"}


def bind_resource(message, fields):
    from .models import ResourceRef

    key = fields["type"] + "_id"
    ResourceRef.objects.create(message=message, kind=fields["type"], entity_id=fields[key])


def resource(fields, user=None):
    if fields["type"] == "route":
        obj = RouteVersion.objects.filter(
            uuid=fields["version_id"],
            route__uuid=fields["route_id"],
            route__status="published",
            route__published_version=F("pk"),
            route__withdrawn_at=None,
            primary_destination__status="published",
            coverage="complete",
            demo=False,
        ).first()
        if obj:
            return dict(
                **fields,
                title=obj.title,
                distance_m=obj.distance_m,
                ascent_m=obj.ascent_m,
                difficulty=obj.difficulty,
                estimated_duration_s=obj.estimated_duration_s,
                version_no=obj.version_no
            )
    elif fields["type"] == "plan":
        obj = public_plans(now()).filter(uuid=fields["plan_id"], organizer__is_active=True).first()
        if obj:
            from .core import blocked_ids, name

            if user and obj.organizer_id in blocked_ids(user):
                return None
            return dict(
                **fields,
                title=obj.title,
                starts_at=obj.starts_at,
                leader_name=name(obj.organizer),
                max_people=obj.max_people,
                seats_remaining=max(0, obj.max_people - occupied(obj, now())),
                join_state=effective_join_state(obj, now())
            )
    else:
        obj = Destination.objects.filter(uuid=fields["destination_id"], status="published").first()
    if obj:
        return dict(**fields, title=obj.name if fields["type"] == "destination" else obj.title)


def room_for(plan_id, user, write):
    if write:
        from hiking_plans.models import Plan

        Plan.objects.select_for_update().filter(uuid=plan_id).first()
    room = Room.objects.filter(plan__uuid=plan_id).first()
    if not room:
        fail("TEAM_ACCESS_REVOKED", 403)
    return get_room(user, room.uuid, write=write, lock=write)


def roster(card):
    members = (
        TeamMember.objects.filter(
            room=card.room,
            revoked_at=None,
            user__is_active=True,
            itinerary_revision=card.room.plan.itinerary_revision,
        )
        .select_related("user")
        .order_by("pk")
    )
    progress = {
        (p.user_id, p.membership_epoch): p
        for p in CardProgress.objects.filter(card=card, version=card.version)
    }
    rows = []
    for member in members:
        p = progress.get((member.user_id, member.membership_epoch))
        done = bool(
            p
            and (
                p.acknowledged_at
                or (card.kind == "checklist" and len(p.checked_ids) == len(card.payload.get("items", [])))
            )
        )
        rows.append((member, p, done))
    return rows


def counts(rows):
    done = sum(1 for _, _, ok in rows if ok)
    return dict(total=len(rows), done=done, pending=len(rows) - done)


def active(card):
    plan = card.room.plan
    return (
        card.state == "active"
        and card.message.state == "published"
        and card.message.expires_at > now()
        and plan.lifecycle in ("scheduled", "confirmed")
        and (not plan.ends_eta or now() < plan.ends_eta)
        and card.payload.get("itinerary_revision", plan.itinerary_revision) == plan.itinerary_revision
    )


def project_card(card, user):
    payload = dict(card.payload)
    state = card.state if active(card) or card.state != "active" else "unavailable"
    if state == "active" and card.kind == "rally":
        if settings.IM_PIN_KEY and card.pin_cipher:
            try:
                payload["pin"] = json.loads(Fernet(settings.IM_PIN_KEY).decrypt(bytes(card.pin_cipher)))
            except InvalidToken:
                state = "unavailable"
        else:
            state = "unavailable"
    rows = roster(card)
    mine = next((p for m, p, _ in rows if m.user_id == user.pk), None)
    my_state = dict(
        checked_ids=mine.checked_ids if mine else [],
        personal_revision=mine.personal_revision if mine else 0,
        acknowledged_at=mine.acknowledged_at if mine else None,
    )
    actions = []
    if state == "active":
        if card.kind == "checklist":
            actions.append("mark")
        elif payload.get("require_ack") and not my_state["acknowledged_at"]:
            actions.append("ack")
        if card.room.plan.organizer_id == user.pk:
            actions.extend(["close", "edit", "members", "remind"])
    else:
        payload = {}
    return dict(
        card_id=str(card.uuid),
        kind=card.kind,
        current_version=card.version,
        version=card.version,
        progress_revision=card.progress_revision,
        state=state,
        pinned=card.pinned and state == "active",
        summary=payload.get("title")
        or payload.get("pin", {}).get("label", "集合点" if state == "active" else "已结束"),
        valid_until=card.room.plan.ends_eta,
        allowed_actions=actions,
        my_state=my_state,
        counts=counts(rows),
        payload=payload,
    )


def content(kind, data, room):
    payload = {
        k: v for k, v in data.items() if k not in ("room_id", "expected_version", "member_revision", "pin")
    }
    cipher = None
    if kind == "rally":
        if not settings.IM_PIN_KEY:
            fail("PIN_DISABLED", 403)
        from .team_routes import public_version
        route = public_version(room.plan)
        pin = data["pin"]
        if (
            data["itinerary_revision"] != room.plan.itinerary_revision
            or not route
            or pin["route_version_id"].lower() != str(route.uuid)
        ):
            fail("ITINERARY_CHANGED", 409)
        meet = parse_datetime(data["meet_at"])
        if not meet or not room.plan.ends_eta or not now() < meet <= room.plan.ends_eta:
            fail("INVALID_ARGUMENT")
        if pin["source"] == "gps":
            messages.sample(pin["sampled_at"])
        cipher = Fernet(settings.IM_PIN_KEY).encrypt(json.dumps(pin).encode())
    elif kind == "checklist":
        if data.get("member_revision", room.member_revision) != room.member_revision:
            fail("VERSION_CONFLICT", 409, current_version=room.member_revision)
        items = payload["items"]
        if len({i["item_id"].lower() for i in items}) != len(items) or len(
            {i["label"].strip().casefold() for i in items}
        ) != len(items):
            fail("INVALID_ARGUMENT")
        for item in items:
            item["label"] = item["label"].strip()
            item["item_id"] = item["item_id"].lower()
    return payload, cipher


def create_card(room, user, kind, data, digest, announcement=None):
    payload, cipher = content(kind, data, room)
    messages.check_send_limits(user, room, dict(body=json.dumps(payload, ensure_ascii=False)))
    if kind == "rally":
        for prior in TeamCard.objects.select_for_update().filter(room=room, kind=kind, state="active"):
            prior.state = "superseded"
            prior.pinned = False
            prior.pin_cipher = None
            bump(prior, "card.updated")
    uid = uuid4()
    msg = Message.objects.create(
        room=room,
        author=author_for(room, user),
        state="pending",
        request_hash=digest,
        kind="team_card",
        entry_kind="general",
        client_message_id=uuid4(),
        extension={"card_id": str(uid), "kind": kind},
    )
    card = TeamCard.objects.create(
        uuid=uid,
        room=room,
        message=msg,
        kind=kind,
        payload=payload,
        pin_cipher=cipher,
        pinned=payload.get("pinned", kind == "rally"),
        announcement=announcement,
    )
    messages.publish(msg)
    record_revision(card, user, digest)
    return card


def record_revision(card, user, digest):
    from .models import CardRevision

    CardRevision.objects.create(
        card=card, message=card.message, actor=user, version=card.version, content_hash=digest
    )


def new_version(card, user, digest, old_payload):
    previous = card.message
    card.message = Message.objects.create(
        room=card.room,
        author=author_for(card.room, user),
        state="pending",
        request_hash=digest,
        kind="team_card",
        entry_kind="general",
        client_message_id=uuid4(),
        extension={"card_id": str(card.uuid), "kind": card.kind},
    )
    card.version += 1
    if card.kind == "checklist":
        keep = {i["item_id"] for i in old_payload["items"] if i in card.payload["items"]}
        for row in CardProgress.objects.filter(card=card, version=card.version - 1):
            checked = [i for i in row.checked_ids if i in keep]
            if checked:
                CardProgress.objects.create(
                    card=card,
                    user=row.user,
                    membership_epoch=row.membership_epoch,
                    version=card.version,
                    checked_ids=checked,
                )
    previous.version += 1
    previous.save(update_fields=["version"])
    emit(card.room, "message.updated", previous.uuid, previous.version)
    messages.publish(card.message)
    record_revision(card, user, digest)


def bump(card, kind):
    card.progress_revision += 1
    card.save()
    card.message.version += 1
    card.message.save(update_fields=["version"])
    emit(card.room, kind, card.uuid, card.progress_revision + 1)
    emit(card.room, "message.updated", card.message.uuid, card.message.version)


def progress(card, user, body, op, item_id):
    if op == "markEquipment":
        if card.kind != "checklist" or str(item_id) not in {i["item_id"] for i in card.payload["items"]}:
            fail("INVALID_ARGUMENT")
    elif card.kind == "checklist" or not card.payload.get("require_ack"):
        fail("INVALID_ARGUMENT")
    row, _ = CardProgress.objects.get_or_create(
        card=card, user=user, version=card.version, membership_epoch=card.room.member.membership_epoch
    )
    if op == "ackCard":
        if not row.acknowledged_at:
            row.acknowledged_at = now()
            row.save()
            bump(card, "card.progress")
        return dict(acknowledged_at=row.acknowledged_at, version=row.version)
    if row.personal_revision != body["expected_personal_revision"]:
        fail("VERSION_CONFLICT", 409, current_version=row.personal_revision)
    checked = set(row.checked_ids)
    if body["checked"] != (str(item_id) in checked):
        (checked.add if body["checked"] else checked.discard)(str(item_id))
        row.checked_ids = sorted(checked)
        row.personal_revision += 1
        row.save()
        bump(card, "card.progress")
    return dict(
        personal_revision=row.personal_revision,
        completed=len(checked),
        total=len(card.payload.get("items", [])),
    )


def remind(card, user, body):
    if (body["scope"] == "selected") != ("member_ids" in body):
        fail("INVALID_ARGUMENT")
    rows = {str(author_for(card.room, m.user).public_uuid): (m, done) for m, _, done in roster(card)}
    ids = [x.lower() for x in body.get("member_ids", list(rows))]
    if len(set(ids)) != len(ids) or set(ids) - rows.keys():
        fail("INVALID_ARGUMENT")
    accepted = []
    key = uuid4()
    for member_id in ids:
        m, done = rows[member_id]
        if m.user_id == user.pk or done:
            continue
        rec = CardReminder.objects.filter(card=card, user=m.user, version=card.version)
        if (
            rec.filter(sent_at__gte=now() - timedelta(minutes=30)).exists()
            or rec.filter(sent_at__gte=now() - timedelta(days=1)).count() >= 3
        ):
            continue
        rec.create(
            card=card, user=m.user, version=card.version, membership_epoch=m.membership_epoch, batch_id=key
        )
        accepted.append(m.user_id)
    if accepted:
        record_event(card.room.plan, "card_reminder", accepted, subject_uuid=key)
    return dict(
        accepted=len(accepted),
        skipped=len(ids) - len(accepted),
        reminder_id=str(key),
        retry_after=1800 if not accepted else 0,
    )


def visible_cards(room, user):
    from .core import blocked_ids
    from .models import MessageFlag

    return (
        TeamCard.objects.filter(room=room, message__state="published", message__expires_at__gt=now())
        .exclude(message_id__in=MessageFlag.objects.filter(user=user, kind="hidden").values("message_id"))
        .exclude(message__author__user_id__in=blocked_ids(user))
    )


def handle(op, request, body, **params):
    user = request.user
    room = room_for(params["plan_id"], user, request.method != "GET")
    if op in MANAGE and user.pk != room.plan.organizer_id:
        fail("TEAM_ACCESS_REVOKED", 403)
    if op in ("createRally", "createChecklist"):
        if "room_id" in body and body["room_id"].lower() != str(room.uuid):
            fail("TEAM_ACCESS_REVOKED", 403)
        card = create_card(
            room, user, "rally" if op == "createRally" else "checklist", body, request.im_digest
        )
        return project_card(card, user), 201
    # Members who join later can still act on current cards, without receiving earlier chat history.
    cards = visible_cards(room, user)
    if request.method != "GET":
        cards = cards.select_for_update()
    if op == "listTeamCards":
        if "kind" in body:
            cards = cards.filter(kind=body["kind"])
        rows, token = page(user, str(room.uuid), body, cards.order_by("-pinned", "-id"))
        return dict(cards=[project_card(c, user) for c in rows], next=token)
    card = cards.filter(uuid=params["card_id"]).first()
    if not card:
        fail("RESOURCE_UNAVAILABLE", 404)
    card.room = room
    if op == "readCard":
        data = project_card(card, user)
        if body.get("version", card.version) != card.version:
            data.update(state="superseded", superseded_by=card.version, payload={}, allowed_actions=[])
        return data
    if body.get("expected_version", body.get("version")) != card.version:
        fail("VERSION_CONFLICT", 409, current_version=card.version)
    if not active(card):
        fail("RESOURCE_UNAVAILABLE", 404)
    if op == "cardMembers":
        members = roster(card)
        status = body.get("status", "all")
        rows, token = page(
            user, str(card.uuid), body, [r for r in members if status == "all" or r[2] == (status == "done")]
        )
        portraits = avatar_page((m.user for m, _, _ in rows), viewer=user)
        return dict(
            counts=counts(members),
            members=[dict(**public_author(author_for(room, m.user), portraits), done=done) for m, _, done in rows],
            next=token,
        )
    if op == "remindMembers":
        return remind(card, user, body)
    if op in ("ackCard", "markEquipment"):
        return progress(card, user, body, op, params.get("item_id"))
    if op == "closeCard":
        card.state = "closed"
        card.pinned = False
        card.pin_cipher = None
        if card.announcement_id:
            card.announcement.withdrawn_at = now()
            card.announcement.save(update_fields=["withdrawn_at"])
        bump(card, "card.closed")
    else:
        if (
            card.kind
            != {"updateRally": "rally", "updateChecklist": "checklist", "reviseNotice": "notice"}[op]
        ):
            fail("INVALID_ARGUMENT")
        previous_payload = card.payload
        card.payload, card.pin_cipher = content(card.kind, body, room)
        messages.check_send_limits(user, room, dict(body=json.dumps(card.payload, ensure_ascii=False)))
        only_pin_change = card.kind == "notice" and all(
            previous_payload.get(k) == card.payload.get(k) for k in ("body", "title", "require_ack")
        )
        if not only_pin_change:
            new_version(card, user, request.im_digest, previous_payload)
        if card.announcement_id:
            card.pinned = body["pinned"]
            card.announcement.body = body["body"]
            card.announcement.save(update_fields=["body"])
            if not only_pin_change:
                record_event(
                    room.plan,
                    "announcement",
                    [m.user_id for m, _, _ in roster(card) if m.user_id != user.pk],
                    subject_uuid=card.announcement.uuid,
                )
        bump(card, "card.updated")
    return project_card(card, user)
