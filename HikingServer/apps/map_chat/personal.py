"""Private actions and scheduled dispatch. Caller owns the transaction and receipt."""

from base64 import urlsafe_b64encode
from datetime import timedelta
from types import SimpleNamespace
from uuid import uuid4
from zoneinfo import ZoneInfo

from cryptography.fernet import Fernet, InvalidToken, MultiFernet
from django.conf import settings
from django.contrib.auth import get_user_model
from django.core import signing
from django.db import transaction
from django.db.models import Q
from django.utils.crypto import salted_hmac
from django.utils.dateparse import parse_datetime
from django.utils.timezone import now

from . import messages
from .core import (
    Failure,
    author_for,
    blocked_ids,
    bump_visibility,
    fail,
    get_room,
    notify_user,
    public_author,
    avatar_page,
    visible_messages,
)
from .models import (
    Media,
    Message,
    MessageFlag,
    MessageLocation,
    Pair,
    PrivateChange,
    Reaction,
    Room,
    ScheduledMessage,
)
from .relationships import unrestricted

OPS = {
    "listReactionUsers",
    "hideMessages",
    "forwardMessages",
    "listSaved",
    "saveMessages",
    "removeSaved",
    "createScheduled",
    "listScheduled",
    "changeScheduled",
    "sendScheduledNow",
    "cancelScheduled",
    "syncPrivate",
}


def cursor(user, scope, token=None, value=None):
    salt = f"chat18l:{user.pk}:{scope}"
    if value is not None:
        return signing.dumps(value, salt=salt)
    if not token:
        return 0
    try:
        return signing.loads(token, salt=salt, max_age=31 * 86400)
    except signing.BadSignature:
        fail("CURSOR_EXPIRED", 410)


def page(user, op, body, rows):
    scope = (op, sorted((k, v) for k, v in body.items() if k not in ("cursor", "limit")))
    start = cursor(user, scope, body.get("cursor"))
    limit = body.get("limit", 30)
    data = list(rows[start : start + limit + 1])
    return data[:limit], cursor(user, scope, value=start + limit) if len(data) > limit else None


def changed(user, kind, entity, room, op="upsert"):
    get_user_model().objects.select_for_update().get(pk=user.pk)
    row = PrivateChange.objects.create(user=user, kind=kind, entity_id=entity, room_id=room.uuid, op=op)
    notify_user(user.pk, "personal.changed")
    return row.pk


def allowed(room):
    return bool(room.plan_id or (room.pair_id and unrestricted(room.pair)))


def selected(room, user, ids):
    items = {str(m.uuid): m for m in visible_messages(room, user).filter(uuid__in=ids)}
    if len(items) != len(ids):
        fail("MESSAGE_NOT_FOUND", 404)
    return [items[i.lower()] for i in ids]


def reaction_users(user, room_id, message_id, body):
    room = get_room(user, room_id)
    msg = selected(room, user, [str(message_id)])[0]
    from .models import Author

    rows = Reaction.objects.filter(
        message=msg,
        user__is_active=True,
        user_id__in=Author.objects.filter(room=room, disabled_at=None).values("user_id"),
    ).exclude(user_id__in=blocked_ids(user))
    if body.get("key"):
        rows = rows.filter(reaction_key=body["key"])
    if room.plan_id:
        from .models import TeamMember

        rows = rows.filter(
            user_id__in=TeamMember.objects.filter(room=room, revoked_at=None).values("user_id")
        )
    rows, token = page(user, str(message_id), body, rows.select_related("user").order_by("id"))
    portraits = avatar_page((r.user for r in rows), viewer=user)
    return dict(
        members=[dict(**public_author(author_for(room, r.user), portraits), key=r.reaction_key) for r in rows],
        next=token,
    )


def flag(user, room, ids, kind):
    items = selected(room, user, ids)
    result = []
    revision = 0
    for m in items:
        if kind == "saved" and (
            m.kind not in ("text", "image", "image_text", "album", "resource")
            or (m.extension or {}).get("outing")
            or MessageLocation.objects.filter(message=m, state="attached").exists()
            or (room.pair_id and not unrestricted(room.pair) and m.kind != "text")
        ):
            fail("RESOURCE_UNAVAILABLE", 404)
        if kind == "saved" and m.kind == "resource":
            from .collaboration import resource

            if m.resourceref.invalidated_at or not resource(m.extension["resource"], user):
                fail("RESOURCE_UNAVAILABLE", 404)
        row, new = MessageFlag.objects.get_or_create(user=user, kind=kind, message=m)
        entity = m.uuid if kind == "hidden" else row.uuid
        result.append(str(entity))
        if new:
            revision = changed(user, kind, entity, room)
    if revision and kind == "hidden":
        bump_visibility(user)
        notify_user(user.pk, "inbox.changed", room_id=str(room.uuid))
    return {
        kind + "_ids": result,
        "revision": revision
        or (
            PrivateChange.objects.filter(user=user).order_by("-pk").values_list("pk", flat=True).first() or 0
        ),
    }


def saved(user, body):
    rows = MessageFlag.objects.filter(user=user, kind="saved").select_related("message__room").order_by("-pk")
    if body.get("type"):
        rows = rows.filter(message__kind=body["type"])
    rows, token = page(user, "saved", body, rows)
    items = []
    for r in rows:
        item = dict(
            saved_id=str(r.uuid),
            room_id=str(r.message.room.uuid),
            message_id=str(r.message.uuid),
            available=False,
        )
        try:
            room = get_room(user, r.message.room.uuid)
            msg = visible_messages(room, user).filter(pk=r.message_id).first()
            if msg:
                view = messages.project(msg, user)
                if not view.get("resource", {}).get("unavailable"):
                    item.update(message=view, available=True)
        except Failure:
            pass
        items.append(item)
    return dict(items=items, next=token)


def _cipher():
    keys = [settings.SECRET_KEY, *settings.SECRET_KEY_FALLBACKS]
    return MultiFernet(
        [
            Fernet(
                urlsafe_b64encode(
                    salted_hmac("im.scheduled.v1", "body", secret=key, algorithm="sha256").digest()
                )
            )
            for key in keys
        ]
    )


def seal(body):
    return _cipher().encrypt(body.encode())


def read_body(row):
    try:
        return _cipher().decrypt(bytes(row.sealed_body)).decode()
    except InvalidToken:
        fail("SCHEDULE_BODY_UNAVAILABLE", 409)


def schedule_view(row):
    result = dict(
        schedule_id=str(row.uuid),
        room_id=str(row.room.uuid),
        body=read_body(row),
        state=row.state,
        version=row.version,
        send_at=row.send_at,
        time_zone=row.time_zone,
    )
    if row.reason_code:
        result["reason_code"] = row.reason_code
    return result


def validate_time(data):
    if "time_zone" in data:
        try:
            ZoneInfo(data["time_zone"])
        except (KeyError, ValueError):
            fail("INVALID_ARGUMENT")
    if "send_at" in data:
        stamp = parse_datetime(data["send_at"])
        if not stamp or not now() + timedelta(minutes=1) <= stamp <= now() + timedelta(days=30):
            fail("SCHEDULE_WINDOW_INVALID", 422)
        return stamp


def deliver(row):
    # Row lock, send and terminal state share a transaction. A worker crash rolls all three back.
    user = row.user
    try:
        with transaction.atomic():
            if now() - row.send_at > timedelta(minutes=5):
                fail("SCHEDULE_WINDOW_INVALID", 422)
            if not user.is_active or not settings.IM_ENABLED:
                fail("AUTH_REQUIRED", 403)
            room = get_room(user, row.room.uuid, lock=True, write=True)
            if not allowed(room):
                fail("ROOM_READ_ONLY", 403)
            req = SimpleNamespace(user=user, im_digest="schedule:" + str(row.uuid), im_replay=False)
            messages.send(req, dict(kind="text", body=read_body(row), client_message_id=str(row.uuid)), room)
        row.state = "published"
        row.reason_code = ""
    except Failure as exc:
        row.reason_code = exc.code
        row.state = "failed"
        if exc.status in (429, 503) and row.attempt < 3:
            row.retry_at = now() + timedelta(seconds=max(10, exc.details.get("retry_after", 10)))
            if row.retry_at <= row.send_at + timedelta(minutes=5):
                row.state = "waiting"
                row.attempt += 1
    row.version += 1
    row.save()
    changed(user, "schedule", row.uuid, row.room)


def drain():
    if not settings.IM_ENABLED:
        return
    due = ScheduledMessage.objects.filter(
        Q(retry_at=None) | Q(retry_at__lte=now()), state="waiting", send_at__lte=now()
    )
    for pk in due.order_by("send_at").values_list("pk", flat=True)[:100]:
        with transaction.atomic():
            row = due.select_for_update().filter(pk=pk).first()
            if row:
                deliver(row)


def schedules(op, user, data, params):
    rows = ScheduledMessage.objects.filter(user=user)
    if op == "listScheduled":
        if "room_id" in data:
            rows = rows.filter(room__uuid=data["room_id"])
        if "state" in data:
            rows = rows.filter(state=data["state"])
        rows, token = page(user, op, data, rows.select_related("room").order_by("send_at", "id"))
        return dict(items=[schedule_view(r) for r in rows], next=token)
    if "body" in data:
        messages.validate_body(dict(kind="text", body=data["body"]))
    stamp = validate_time(data)
    if op == "createScheduled":
        room = get_room(user, params["room_id"], write=True, lock=True)
        get_user_model().objects.select_for_update().get(pk=user.pk)
        if not allowed(room):
            fail("ROOM_READ_ONLY", 403)
        if rows.filter(state="waiting").count() >= 50:
            fail("SCHEDULE_LIMIT", 409)
        row = rows.create(
            user=user, room=room, send_at=stamp, sealed_body=seal(data["body"]), time_zone=data["time_zone"]
        )
        changed(user, "schedule", row.uuid, room)
        return schedule_view(row), 201
    row = rows.select_for_update().filter(uuid=params["schedule_id"]).first()
    if not row:
        fail("RESOURCE_UNAVAILABLE", 404)
    if row.state != "waiting":
        fail("SCHEDULE_LOCKED", 409)
    if row.version != data["expected_version"]:
        fail("VERSION_CONFLICT", 409, current_version=row.version)
    if op == "sendScheduledNow":
        row.send_at = now()
        row.retry_at = None
        deliver(row)
    else:
        if op == "cancelScheduled":
            row.state = "cancelled"
        else:
            if not allowed(get_room(user, row.room.uuid, write=True, lock=True)):
                fail("ROOM_READ_ONLY", 403)
            if not stamp and "body" not in data:
                fail("INVALID_ARGUMENT")
            row.send_at = stamp or row.send_at
            row.retry_at = None
            row.attempt = 0
            if "body" in data:
                row.sealed_body = seal(data["body"])
        row.version += 1
        row.save()
        changed(user, "schedule", row.uuid, row.room)
    return schedule_view(row)


def forward(request, body, target):
    user = request.user
    source = body["source_room_id"]
    rooms = Room.objects.filter(uuid__in=[source, target])
    list(Pair.objects.select_for_update().filter(pk__in=rooms.values("pair_id")).order_by("pk"))
    list(
        Room.objects.select_for_update()
        .filter(pk__in=list(rooms.values_list("pk", flat=True)))
        .order_by("pk")
    )
    src = get_room(user, source)
    dest = get_room(user, target, write=True)
    if not allowed(dest) or (src.pair_id and not unrestricted(src.pair)):
        fail("ROOM_READ_ONLY", 403)
    items = selected(src, user, body["message_ids"])
    ids = []
    batch = str(uuid4())
    if body.get("note"):
        messages.validate_body(dict(kind="text", body=body["note"]))
        messages.check_send_limits(user, dest, dict(body=body["note"]))
    for item in items:
        if item.kind == "resource":
            from .collaboration import resource

            if item.resourceref.invalidated_at or not resource(item.extension["resource"], user):
                fail("RESOURCE_UNAVAILABLE", 404)
        elif (
            not item.author_id
            or item.author.user_id != user.pk
            or item.kind not in ("text", "image", "image_text", "album")
        ):
            fail("RESOURCE_UNAVAILABLE", 404)
        if (
            (item.extension or {}).get("forward_source")
            or (item.extension or {}).get("outing")
            or MessageLocation.objects.filter(message=item, state="attached").exists()
        ):
            fail("RESOURCE_UNAVAILABLE", 404)
        media = list(Media.objects.filter(message=item, state="ready").order_by("ordinal"))
        if item.kind in ("image", "image_text", "album") and not media:
            fail("RESOURCE_UNAVAILABLE", 404)
        if media and (not settings.IM_IMAGES or not dest.image_enabled):
            fail("IMAGE_DISABLED", 403)
        fields = {"kind": item.kind, "body": item.body}
        if media:
            fields["media_ids"] = [str(m.uuid) for m in media]
        messages.check_send_limits(user, dest, fields)
        ext = {"forward_source": str(item.uuid), "batch_id": batch}
        if body.get("note") and not ids:
            ext["forward_note"] = body["note"]
        for k in ("resource", "presentation"):
            if k in (item.extension or {}):
                ext[k] = item.extension[k]
        copy = Message.objects.create(
            room=dest,
            author=author_for(dest, user),
            kind=item.kind,
            body=item.body,
            state="pending",
            extension=ext,
            client_message_id=uuid4(),
            request_hash=request.im_digest,
            entry_kind="general",
        )
        from .models import ForwardRef

        ForwardRef.objects.create(message=copy, root=item, batch_id=batch, ordinal=len(ids))
        if "resource" in ext:
            from .collaboration import bind_resource

            bind_resource(copy, ext["resource"])
        messages.publish(copy)
        copy.expires_at = min(copy.expires_at, item.expires_at)
        copy.save(update_fields=["expires_at"])
        # A forwarded media row grants access only through its target room. No source keys are copied.
        for m in media:
            Media.objects.create(
                room=dest,
                owner=user,
                client_media_id=uuid4(),
                message=copy,
                ordinal=m.ordinal,
                quality=m.quality,
                source=m.source,
                mime=m.mime,
                width=m.width,
                height=m.height,
                byte_count=m.byte_count,
                sha256=m.sha256,
                state="ready",
                expires_at=copy.expires_at,
            )
        ids.append(str(copy.uuid))
    return dict(message_ids=ids, batch_id=batch), 201


def handle(op, request, body, **params):
    user = request.user
    if op == "syncPrivate":
        last = cursor(user, "sync", body.get("cursor"))
        limit = body.get("limit", 30)
        rows = list(PrivateChange.objects.filter(user=user, pk__gt=last).order_by("pk")[: limit + 1])
        changes = [
            dict(kind=r.kind, entity_id=str(r.entity_id), room_id=str(r.room_id), version=r.pk, op=r.op)
            for r in rows[:limit]
        ]
        return dict(
            changes=changes,
            cursor=cursor(user, "sync", value=changes[-1]["version"] if changes else last),
            has_more=len(rows) > limit,
        )
    if op == "listReactionUsers":
        return reaction_users(user, params["room_id"], params["message_id"], body)
    if op in ("hideMessages", "saveMessages"):
        return flag(
            user,
            get_room(user, params.get("room_id") or body.get("room_id"), lock=True),
            body["message_ids"],
            "hidden" if op == "hideMessages" else "saved",
        )
    if op == "removeSaved":
        row = MessageFlag.objects.filter(user=user, kind="saved", uuid=params["saved_id"]).first()
        if row:
            changed(user, "saved", row.uuid, row.message.room, "remove")
            row.delete()
        return dict(removed=True)
    if op == "listSaved":
        return saved(user, body)
    if op == "forwardMessages":
        return forward(request, body, params["room_id"])
    return schedules(op, user, body, params)
