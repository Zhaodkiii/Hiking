"""Device-scoped immutable inbox baselines. No message bodies or bearer credentials in cache."""

import hashlib
import secrets

from django.core.cache import caches
from django.db import DatabaseError, transaction
from django.db.models import Count, Min, OuterRef, Q, Subquery
from django.utils.timezone import now

from accounts.services.device_session_service import DeviceSessionService
from hiking_plans.models import OutingInvite

from .core import Failure, blocked_ids, fail, get_room, prefs, visible_messages
from .journal import snapshot
from .models import Inbox, Message, Room, TeamMember
from .rooms import summarize_latest, thread, thread_artwork


def plan_service(user):
    from push_mobile.bridge import visible_plan_notices

    notices = visible_plan_notices(user)
    latest = notices.order_by("-created_at", "-pk").first()
    if latest:
        return {
            "kind": "plan",
            "title": "行程通知",
            "preview": "你有新的行程通知",
            "latest_at": latest.created_at,
            "unread": notices.filter(read_at=None).count(),
        }


def outing_service(user):
    from hiking_plans.outings import excluded, pairs, today

    hidden = excluded(user)
    invitations = (
        OutingInvite.objects.filter(
            Q(recipient=user, state="pending")
            | (Q(recipient=user) | Q(sender=user)) & Q(state="accepted"),
            day__gte=today(),
            destination__status="published",
            room__isnull=False,
            sender__is_active=True,
            recipient__is_active=True,
        )
        .exclude(sender_id__in=hidden)
        .exclude(recipient_id__in=hidden)
        .order_by("-created_at", "-pk")
    )
    latest, pending = None, 0
    for invitation in invitations:
        if invitation.state == "pending":
            if pairs.elapsed(invitation):
                continue
            pending += 1
        latest = latest or invitation
    if latest:
        return {
            "kind": "outing",
            "title": "同行邀请",
            "preview": "收到同行邀请" if latest.state == "pending" else "已约定同行",
            "latest_at": latest.created_at,
            "pending": pending,
        }


def services(user):
    result = {"server_time": now(), "unavailable": []}
    for key, fetch in (("plan", plan_service), ("outing", outing_service)):
        try:
            with transaction.atomic():
                result[key] = fetch(user)
        except DatabaseError:
            result[key] = None
            result["unavailable"].append(key)
    return result


def namespace(request):
    claims = DeviceSessionService._claims_from_validated_token(request.auth or {})
    identity = (
        request.user.pk,
        claims.get("device_session_id"),
        claims.get("device_id"),
        claims.get("web_session_id"),
        claims.get("session_version"),
        claims.get("web_session_version"),
    )
    return "im:sync:" + hashlib.sha256(repr(identity).encode()).hexdigest() + ":"


def restore(prefix, key):
    if (
        not isinstance(key, str)
        or len(key) != 43
        or not key.isascii()
        or not key.replace("-", "").replace("_", "").isalnum()
    ):
        fail("CURSOR_EXPIRED", 410)
    value = caches["map_chat"].get(prefix + key)
    if value is None:
        fail("CURSOR_EXPIRED", 410)
    return value


def persist(prefix, data, ttl):
    key = secrets.token_urlsafe(32)
    caches["map_chat"].set(prefix + key, data, timeout=ttl)
    return key


def versions(user, visibility):
    """One scan of revision columns, including destinations outside the socket subscription cap."""
    members = {
        room: (epoch, revoked, itinerary, terminal)
        for room, epoch, revoked, itinerary, terminal in TeamMember.objects.filter(
            user=user
        ).values_list(
            "room_id",
            "membership_epoch",
            "revoked_at",
            "itinerary_revision",
            "terminal_readable",
        )
    }
    data = Inbox.objects.filter(user=user).values_list(
        "room__uuid",
        "room_id",
        "revision",
        "updated_at",
        "folder",
        "room__revision",
        "room__last_seq",
        "room__state",
        "room__member_revision",
        "room__destination__revision",
        "room__destination__status",
        "room__plan__revision",
        "room__plan__itinerary_revision",
        "room__plan__lifecycle",
        "room__plan__ends_eta",
        "room__plan__hidden_at",
        "room__pair__revision",
        "room__pair__user_low__is_active",
        "room__pair__user_high__is_active",
    )
    return {
        str(rid): (visibility, members.get(pk), *fields) for rid, pk, *fields in data
    }


def project_row(user, rid, revision):
    row = Inbox.objects.filter(user=user, room__uuid=rid).first()
    if not row:
        return None, "revoked"
    try:
        room = get_room(user, rid)
    except Failure as exc:
        if exc.status not in (403, 404):
            raise
        return None, "revoked"
    item = thread(room, user, row, skip=True)
    if not item:
        return None, "hidden"
    visible = visible_messages(room, user)
    item.update(
        projection_rev=revision,
        next_expiry_at=visible.aggregate(v=Min("expires_at"))["v"],
    )
    return item, None


def destination_batch(user, ids, revision, visibility):
    """Correlate each public thread with indexed visible keys, fetch their last messages together."""
    if not ids:
        return {}
    from .models import MessageFlag
    visible = Message.objects.exclude(pk__in=MessageFlag.objects.filter(user=user, kind="hidden").values("message_id")).filter(
        room_id=OuterRef("room_id"), state="published", expires_at__gt=now()
    ).exclude(author__user_id__in=blocked_ids(user))
    unread = visible.filter(publish_seq__gt=OuterRef("last_read_seq")).exclude(
        author__user=user
    )
    selected = Inbox.objects.filter(
        user=user,
        room__uuid__in=ids,
        room__type="destination",
        room__destination__status="published",
    ).exclude(room__state="closed")
    selected = (
        selected.select_related("room__destination")
        .defer("room__destination__guide")
        .annotate(
            latest_pk=Subquery(visible.order_by("-publish_seq").values("pk")[:1]),
            first_id=Subquery(unread.order_by("publish_seq").values("uuid")[:1]),
            unread_total=Subquery(
                unread.order_by().values("room_id").annotate(n=Count("id")).values("n")
            ),
            expires=Subquery(
                visible.order_by()
                .values("room_id")
                .annotate(t=Min("expires_at"))
                .values("t")
            ),
        )
    )
    latest = Message.objects.select_related("author__user__hikingprofile").in_bulk(
        [r.latest_pk for r in selected if r.latest_pk]
    )
    results = {}
    for row in selected:
        room = row.room
        newest = latest.get(row.latest_pk)
        if newest and (newest.state != "published" or newest.expires_at <= now()):
            continue
        detail = summarize_latest(newest, room, user, row.unread_total or 0, True)
        item = thread(
            room,
            user,
            row,
            skip=True,
            prepared=(*detail, row.first_id),
            visibility=visibility,
        )
        if item:
            item.update(projection_rev=revision, next_expiry_at=row.expires)
        results[str(room.uuid)] = (item, None if item else "hidden")
    return results


def metadata(item):
    # Keep only ordering and aggregate inputs, never previews, titles or signed URLs.
    return {
        k: item[k]
        for k in (
            "folder",
            "muted",
            "pinned",
            "unread",
            "latest_at",
            "next_expiry_at",
            "valid_until",
        )
    }


def counters(rows, revision):
    main = [r for r in rows.values() if r["folder"] == "main"]
    return {
        "badge": sum(r["unread"] for r in main if not r["muted"]),
        "unread_threads": sum(r["unread"] > 0 for r in main),
        "request_unread": sum(
            r["unread"] for r in rows.values() if r["folder"] == "requests"
        ),
        "counter_rev": revision,
    }


def sync(request, body):
    mode, user = body["mode"], request.user
    for field, required in (
        ("cursor", "continue"),
        ("token", "delta"),
        ("room_ids", "repair"),
    ):
        if (field in body) != (mode == required):
            fail("INVALID_ARGUMENT")
    prefix = namespace(request)
    visibility = prefs(user).visibility_revision
    stamp = now()
    data = {
        "server_time": stamp,
        "visibility_revision": visibility,
        "upserts": [],
        "removals": [],
        "invalidations": [],
    }
    old = restore(prefix + "base:", body["token"]) if mode == "delta" else {}
    if mode != "continue":
        revision, boundary, dirty_rooms, invalidations = snapshot(
            user, old.get("boundary")
        )
        data["invalidations"].extend(invalidations)
    vector = versions(user, visibility)
    if mode == "continue":
        batch_id, offset = restore(prefix + "page:", body["cursor"])
        batch = restore(prefix + "batch:", batch_id)
        if visibility != batch["visibility"]:
            fail("CURSOR_EXPIRED", 410)
        keys, limit, revision = (
            batch["keys"][offset:],
            batch["limit"],
            batch["revision"],
        )
        public = destination_batch(user, keys[:limit], revision, visibility)
        for rid in keys[:limit]:
            if vector.get(rid) != batch["vector"].get(rid):
                fail("CURSOR_EXPIRED", 410)
            item, reason = (
                public[rid] if rid in public else project_row(user, rid, revision)
            )
            if reason or metadata(item)["next_expiry_at"] != batch["expiry"][rid]:
                fail("CURSOR_EXPIRED", 410)
            data["upserts"].append(item)
        data["state"] = batch["state"]
    else:
        if old and old["visibility"] != visibility:
            data["invalidations"].append(
                {"scope": "all", "revision": visibility, "action": "drop"}
            )
        rows = old.get("rows", {}).copy()
        targets = (
            {str(x).lower() for x in body["room_ids"]}
            if mode == "repair"
            else set(vector) | set(old.get("vector", {}))
        )
        changed = {}
        pending = []
        for rid in sorted(targets):
            prior = rows.get(rid)
            if (
                mode == "delta"
                and rid not in dirty_rooms
                and rid in vector
                and old["vector"].get(rid) == vector[rid]
                and (
                    prior is None
                    or (
                        prior["valid_until"] > stamp
                        and (
                            not prior["next_expiry_at"]
                            or prior["next_expiry_at"] > stamp
                        )
                    )
                )
            ):
                continue
            pending.append(rid)
        public = {}
        for start in range(0, len(pending), 400):
            public.update(
                destination_batch(
                    user, pending[start : start + 400], revision, visibility
                )
            )
        for rid in pending:
            item, reason = (
                public[rid] if rid in public else project_row(user, rid, revision)
            )
            if reason:
                previous = rows.pop(rid, None)
                if (
                    previous
                    or mode == "repair"
                    or (mode == "delta" and reason == "revoked")
                ):
                    data["removals"].append(
                        {"room_id": rid, "reason": reason, "projection_rev": revision}
                    )
            else:
                rows[rid] = metadata(item)
                changed[rid] = item
        keys = sorted(
            changed,
            key=lambda rid: (
                not rows[rid]["pinned"],
                -(rows[rid]["latest_at"].timestamp() if rows[rid]["latest_at"] else 0),
                rid,
            ),
        )
        limit = body.get("limit", 30) if mode != "repair" else 20
        data["upserts"] = [changed[rid] for rid in keys[:limit]]
        summary = (
            services(user)
            if body.get("include_services", True) and mode != "repair"
            else None
        )
        digest = old.get("service")
        if summary:
            current = hashlib.sha256(
                repr(
                    (summary["plan"], summary["outing"], summary["unavailable"])
                ).encode()
            ).hexdigest()
            if current != digest or any(v["scope"] == "service" for v in invalidations):
                data["services"] = summary
            digest = current
        dirty = bool(
            keys or data["removals"] or data["invalidations"] or "services" in data
        )
        data["state"] = (
            "snapshot" if mode == "bootstrap" else "changed" if dirty else "unchanged"
        )
        token = body.get("token")
        if mode != "repair" and (
            dirty or not old or vector != old["vector"] or boundary != old["boundary"]
        ):
            token = persist(
                prefix + "base:",
                {
                    "vector": vector,
                    "boundary": boundary,
                    "rows": rows,
                    "visibility": visibility,
                    "service": digest,
                },
                604800,
            )
            data["counters"] = counters(rows, revision)
        batch = {
            "state": data["state"],
            "limit": limit,
            "revision": revision,
            "visibility": visibility,
            "token": token,
            "vector": {k: vector[k] for k in keys if k in vector},
            "expiry": {k: rows[k]["next_expiry_at"] for k in keys},
        }
    covers = {
        str(r.uuid): r
        for r in Room.objects.select_related("destination")
        .filter(
            uuid__in=[
                x["room_id"] for x in data["upserts"] if x["type"] == "destination"
            ],
            destination__status="published",
        )
        .exclude(state="closed")
    }
    for item in data["upserts"]:
        room = covers.get(item["room_id"]) or get_room(user, item["room_id"])
        thread_artwork(item, room, user)
    if prefs(user).visibility_revision != visibility:
        fail("CURSOR_EXPIRED", 410)
    rest = keys[limit:]
    # Page cursors reference one immutable batch, not N progressively smaller copies of the vector.
    page = None
    if rest:
        if mode != "continue":
            batch["keys"] = keys
            batch_id = persist(prefix + "batch:", batch, 3600)
            offset = 0
        page = persist(prefix + "page:", (batch_id, offset + limit), 3600)
    return dict(
        **data,
        next_cursor=page,
        has_more=bool(rest),
        next_token=batch["token"] if not rest or batch["state"] == "snapshot" else None,
    )
