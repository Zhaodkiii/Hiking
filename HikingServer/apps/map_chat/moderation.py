"""Report handling. Room operators, case handlers and auditors have distinct grants."""

from uuid import uuid5, NAMESPACE_URL
from datetime import timedelta

from django.core import signing
from django.db import transaction
from django.utils.dateparse import parse_datetime
from django.utils.timezone import now, is_naive
from shapely.geometry import Point, shape

from backoffice.rbac import has_permission_code
from hiking_routes.services import operator_regions, require_region
from .core import bump_visibility, emit, fail, get_room, notify_room, visible_messages
from .models import Appeal, Audit, Message, Place, Report, Restriction, Room


def _text(value, limit=255):
    if not value.strip() or len(value) > limit:
        fail("INVALID_INPUT", 422)
    return value.strip()


def _page(query, body, render):
    try:
        limit = min(100, max(1, int(body.get("limit", 30))))
        if body.get("cursor"):
            before = int(body["cursor"])
            if not 0 < before < 2**63:
                fail("INVALID_CURSOR", 422)
            query = query.filter(pk__lt=before)
    except (TypeError, ValueError, OverflowError):
        fail("INVALID_CURSOR", 422)
    rows = list(query.order_by("-pk")[: limit + 1])
    return dict(
        items=[render(x) for x in rows[:limit]],
        server_time=now(),
        next_cursor=str(rows[limit - 1].pk) if len(rows) > limit else None,
    )


def _actor(uid):
    return str(uuid5(NAMESPACE_URL, f"hiking:admin:{uid}"))


def _case(row, admin=False, viewer=None):
    result = dict(case_id=str(row.uuid), category=row.category, state=row.state, created_at=row.created_at)
    if admin:
        result.update(revision=row.revision, target_id=str(row.message_uuid))
        if row.assigned_to:
            result.update(assignee_id=_actor(row.assigned_to))
        if viewer and row.assigned_to == viewer.pk and row.state == "claimed":
            result["detail"] = row.detail or ""
            message = Message.objects.filter(
                uuid=row.message_uuid, state="published", expires_at__gt=now()
            ).first()
            if message:
                result["excerpt"] = (message.body or "")[:500] or "[" + message.kind + "]"
            appeal = Appeal.objects.filter(case=row, state="pending").first()
            if appeal:
                result["appeal"] = appeal.reason
    elif row.resolution:
        result["conclusion"] = {"hide": "消息已下架", "dismiss": "未发现违规", "uphold": "已处理"}.get(
            row.resolution, "已结案"
        )
    return result


def _audit(row):
    return dict(
        id=str(row.uuid),
        actor_id=_actor(row.actor_id),
        action=row.action,
        subject_id=str(row.subject_uuid),
        reason=row.reason,
        created_at=row.created_at,
        request_id=str(row.request_id),
    )


def _room(row):
    return dict(
        room_id=str(row.uuid),
        destination_id=str(row.destination.uuid),
        title=row.destination.name,
        state=row.state,
        revision=row.revision,
        image_enabled=row.image_enabled,
        presence_enabled=row.presence_enabled,
        avatar_enabled=row.avatar_enabled,
    )


def _check(row, body):
    if not row:
        fail("NOT_FOUND", 404)
    if row.revision != body["expected_revision"]:
        fail("REVISION_CONFLICT", 409)


def _record(user, op, body, row, prior="", after=""):
    Audit.objects.create(
        actor=user,
        action=op,
        subject_uuid=row.uuid,
        reason=_text(body["reason"]),
        request_id=body["request_id"],
        prior_state=prior,
        next_state=after,
    )


def _user_case(op, user, body, params):
    if op == "cases":
        return _page(Report.objects.filter(reporter=user), body, _case)
    if op == "report":
        room = get_room(user, params["room_id"], lock=True)
        msg = visible_messages(room, user).filter(uuid=params["message_id"]).first()
        if not msg or not msg.author or msg.author.user_id == user.pk:
            fail("NOT_REPORTABLE", 403)
        category = _text(body["category"], 32)
        detail = body.get("detail", "")
        if len(detail) > 1000:
            fail("INVALID_INPUT", 422)
        row = Report.objects.filter(reporter=user, message_uuid=msg.uuid, category=category).first()
        if not row:
            row = Report.objects.create(
                reporter=user, message_uuid=msg.uuid, category=category, detail=detail, state="pending"
            )
        return _case(row)
    case = Report.objects.select_for_update().filter(uuid=body["case_id"], reporter=user).first()
    if not case or case.state != "resolved" or Appeal.objects.filter(case=case).exists():
        fail("APPEAL_UNAVAILABLE", 409)
    Appeal.objects.create(case=case, actor=user, reason=_text(body["reason"], 1000), state="pending")
    case.state, case.assigned_to, case.resolution = "appealed", None, None
    case.revision += 1
    case.save()
    return _case(case)


def _rooms(op, user, body, params):
    rows = Room.objects.filter(type="destination")
    regions = operator_regions(user)
    if regions:
        rows = rows.filter(destination__region_code__in=regions)
    if op == "adminRooms":
        if body.get("region"):
            rows = rows.filter(destination__region_code=body["region"])
        if body.get("state"):
            rows = rows.filter(state=body["state"])
        page = _page(rows.select_related("destination"), body, _room)
        grouped = {item["room_id"]: [] for item in page["items"]}
        for mark in (
            Place.objects.select_related("room").filter(room__uuid__in=grouped).order_by("sort_order", "id")
        ):
            grouped[str(mark.room.uuid)].append(
                dict(
                    id=str(mark.uuid),
                    name=mark.name,
                    point=dict(lon=mark.public_lon, lat=mark.public_lat),
                    enabled=mark.state in Place.MENTIONABLE_STATES,
                    revision=mark.revision,
                )
            )
        for item in page["items"]:
            item["places"] = grouped[item["room_id"]]
        return page
    if op == "placeUpdate":
        place = Place.objects.select_for_update().filter(uuid=params["place_id"]).first()
        _check(place, body)
        room = rows.select_for_update().filter(pk=place.room_id).first()
        if not room:
            fail("NOT_FOUND", 404)
    else:
        room = rows.select_for_update().filter(uuid=params["room_id"]).first()
        _check(room, body)
    prior = room.state
    dest = room.destination
    if op in ("placeCreate", "placeUpdate"):
        p = (
            body.get("point")
            if op == "placeCreate"
            else body.get("point", dict(lon=place.public_lon, lat=place.public_lat))
        )
        boundary = dest.active_boundary
        if (
            not boundary
            or not boundary.geometry
            or not shape(boundary.geometry).covers(Point(p["lon"], p["lat"]))
        ):
            fail("OUTSIDE_BOUNDARY", 422)
        if op == "placeCreate":
            place = Place(room=room, sort_order=0, state="active")
        else:
            place.revision += 1
        place.name = _text(body.get("name", place.name), 120)
        place.public_lon, place.public_lat = p["lon"], p["lat"]
        enabled = body.get("enabled", place.state in Place.MENTIONABLE_STATES)
        place.state = "active" if enabled else "disabled"
        place.save()
        _record(user, op, body, place, after=place.state)
    elif op == "configure":
        for key in ("image_enabled", "presence_enabled", "avatar_enabled", "state"):
            if key in body:
                setattr(room, key, body[key])
        if room.state in ("closed", "read_only"):
            room.operator_disabled = True
        _record(user, op, body, room, prior, room.state)
    else:
        if dest.status != "published" or room.state not in ("closed", "read_only"):
            fail("RESUME_UNAVAILABLE", 409)
        payload = [user.pk, str(room.uuid), room.revision, dest.revision]
        if op == "previewRoom":
            if body["action"] != "resume":
                fail("INVALID_ACTION", 422)
            _record(user, op, body, room, prior, "open")
            return dict(
                token=signing.dumps(payload, salt="chat.resume"),
                expires_at=now() + timedelta(minutes=5),
                affected_count=Message.objects.filter(
                    room=room, state="published", expires_at__gt=now()
                ).count(),
                revision=room.revision,
            )
        try:
            if signing.loads(body["token"], salt="chat.resume", max_age=300) != payload:
                fail("INVALID_PREVIEW", 409)
        except signing.BadSignature:
            fail("INVALID_PREVIEW", 409)
        room.state, room.operator_disabled = "open", False
        _record(user, op, body, room, prior, "open")
    room.revision += 1
    room.reason = body["reason"]
    room.save()
    emit(room, "room.changed", room.uuid, room.revision)
    if room.state == "closed":
        notify_room(room, "room.closed")
    if op in ("placeUpdate", "placeCreate"):
        return dict(
            id=str(place.uuid),
            name=place.name,
            point=p,
            enabled=place.state in Place.MENTIONABLE_STATES,
            revision=place.revision,
        )
    return _room(room)


def _restriction(row):
    return dict(
        id=str(row.uuid),
        scope=row.kind,
        revision=row.revision,
        state="revoked" if row.revoked_at else "active",
        ends_at=row.ends_at,
    )


def _moderate(op, user, body, params):
    regions = operator_regions(user)
    if op == "adminCases":
        rows = Report.objects.all()
        if regions:
            rows = rows.filter(
                message_uuid__in=Message.objects.filter(room__destination__region_code__in=regions).values(
                    "uuid"
                )
            )
        if body.get("state"):
            rows = rows.filter(state=body["state"])
        return _page(rows, body, lambda row: _case(row, True, user))
    if op == "revoke":
        rule = Restriction.objects.select_for_update().filter(uuid=params["restriction_id"]).first()
        _check(rule, body)
        if regions and (
            not rule.room or not rule.room.destination_id or rule.room.destination.region_code not in regions
        ):
            fail("FORBIDDEN", 403)
        if rule.revoked_at:
            fail("ALREADY_REVOKED", 409)
        rule.revoked_at = now()
        rule.revision += 1
        rule.save()
        _record(user, op, body, rule, "active", "revoked")
        bump_visibility(rule.user)
        return _restriction(rule)
    case = (
        Report.objects.select_for_update().filter(uuid=params.get("case_id") or body.get("case_id")).first()
    )
    _check(case, body)
    msg = Message.objects.filter(uuid=case.message_uuid).first()
    if not msg:
        fail("MESSAGE_NOT_FOUND", 404)
    room = Room.objects.select_for_update().get(pk=msg.room_id)
    if regions:
        if not room.destination_id:
            fail("FORBIDDEN", 403)
        require_region(user, room.destination.region_code)
    prior = case.state
    if op == "claim":
        if prior not in ("pending", "appealed"):
            fail("ALREADY_CLAIMED", 409)
        case.assigned_to, case.state = user.pk, "claimed"
    elif prior != "claimed" or case.assigned_to != user.pk:
        fail("CLAIM_REQUIRED", 403)
    elif op == "restrict":
        scope, end = body["scope"], (
            parse_datetime(body["ends_at"]) if body.get("ends_at") else now() + timedelta(days=1)
        )
        if (
            scope not in ("room_mute", "global_mute", "avatar", "direct")
            or not msg.author
            or not msg.author.user_id
        ):
            fail("INVALID_SCOPE", 422)
        if regions and scope != "room_mute":
            fail("FORBIDDEN", 403)
        if not end or is_naive(end) or not now() < end <= now() + timedelta(days=365):
            fail("INVALID_EXPIRY", 422)
        rule = Restriction.objects.create(
            user=msg.author.user,
            room=room if scope == "room_mute" else None,
            kind=scope,
            ends_at=end,
            operator_id=user.pk,
            reason=body["reason"],
        )
        bump_visibility(rule.user)
        _record(user, op, body, rule, after=scope)
        case.revision += 1
        case.save()
        return _restriction(rule)
    else:
        if body["action"] not in ("hide", "dismiss", "uphold"):
            fail("INVALID_ACTION", 422)
        if body["action"] == "hide":
            from .messages import remove

            msg = Message.objects.select_for_update().get(pk=msg.pk)
            if msg.state == "published":
                remove(msg, state="hidden")
        case.state, case.resolution, case.handled_at = "resolved", body["action"], now()
        Appeal.objects.filter(case=case).update(state="resolved")
    case.revision += 1
    case.save()
    _record(user, op, body, case, prior, case.resolution or case.state)
    return _case(case, True)


@transaction.atomic
def handle(op, request, body, **params):
    user = request.user
    if op in ("report", "appeal", "cases"):
        return _user_case(op, user, body, params)
    rooms = op in ("adminRooms", "configure", "previewRoom", "resume", "placeCreate", "placeUpdate")
    grant = "manage" if rooms else "audit" if op == "adminAudits" else "moderate"
    if not user.is_superuser and not has_permission_code(user.pk, "map_chat." + grant):
        fail("FORBIDDEN", 403)
    if op == "adminAudits":
        if operator_regions(user):
            fail("FORBIDDEN", 403)
        rows = Audit.objects.all()
        if body.get("subject_id"):
            rows = rows.filter(subject_uuid=body["subject_id"])
        return _page(rows, body, _audit)
    if op not in ("adminRooms", "adminCases"):
        _text(body["reason"])
        if Audit.objects.filter(actor=user, request_id=body["request_id"]).exists():
            fail("DUPLICATE_REQUEST", 409)
    return (_rooms if rooms else _moderate)(op, user, body, params)
