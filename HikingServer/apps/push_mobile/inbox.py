from datetime import timedelta

from django.db.models import Q
from django.utils.crypto import constant_time_compare
from django.utils.timezone import now
from rest_framework.response import Response

from hiking_plans.extras_models import PlanNotification
from map_chat.core import notify_user
from push_core.events import touch, watermark

from .bridge import counters, service_rows
from .http import (
    Problem,
    date,
    digest,
    envelope,
    fields,
    missing,
    require,
    revision,
    scope_key,
    signed,
    unsign,
    uuid,
)

GROUPS = ("all", "trip", "system", "social", "operation")


def summary(request, data):
    fields(data)
    result = counters(request.user.pk)
    tag = '"' + result["counter_rev"] + '"'
    response = (
        Response(status=304)
        if request.headers.get("If-None-Match") == tag
        else envelope(request, result)
    )
    response["ETag"] = tag
    return response


def item(n):
    return {
        "id": str(n.id),
        "group": n.group,
        "scene": n.intent.scene,
        "title": n.title,
        "summary": n.summary,
        "sort_at": n.created_at.isoformat(),
        "revision": str(n.revision),
        "read": bool(n.read_at),
        "route_ref": n.route_ref,
    }


def sync(request, data):
    fields(data, "mode", "cursor page_size group unread_only")
    mode = data["mode"]
    group = data.get("group", "all")
    unread = data.get("unread_only", False)
    size = data.get("page_size", 30)
    require(
        mode in ("bootstrap", "older", "delta")
        and group in GROUPS
        and type(unread) is bool
    )
    require(type(size) is int and 1 <= size <= 100)
    uid = request.user.pk
    scope = [scope_key(request), group, unread]
    upper = watermark(uid)
    rows = service_rows(uid).select_related("intent")
    if group != "all":
        rows = rows.filter(group=group)
    # Preserve the full group before pagination. U12 confirms only visible,
    # unread notices under exactly the same upper bound as this snapshot.
    scope_rows = rows
    if mode == "bootstrap":
        require(not data.get("cursor"))
    else:
        cursor = unsign("sync", data.get("cursor"), 30 * 86400)
        if (
            cursor["scope"] != scope
            or cursor["mode"] != mode
            or cursor["upper"] > upper
        ):
            raise Problem("CURSOR_EXPIRED", 410, "请重新加载")
        if mode == "older":
            upper = cursor["upper"]
            stamp = date(cursor["stamp"])
            rows = rows.filter(
                Q(created_at__lt=stamp) | Q(created_at=stamp, id__lt=cursor["id"])
            )
        else:
            rows = rows.filter(seq__gt=cursor["upper"])
    if mode == "delta":
        rows = rows.order_by("seq")
    else:
        rows = rows.filter(hidden_at=None).order_by("-created_at", "-id")
        if unread:
            rows = rows.filter(read_at=None)
    batch = list(rows.filter(seq__lte=upper)[: size + 1])
    more = len(batch) > size
    batch = batch[:size]
    items, tombstones = [], []
    for n in batch:
        if n.hidden_at or (unread and n.read_at):
            tombstones.append({"id": str(n.id), "revision": str(n.revision)})
        else:
            items.append(item(n))
    if mode == "delta" and more:
        upper = batch[-1].seq
    delta = signed("sync", {"mode": "delta", "scope": scope, "upper": upper})
    next_cursor = delta
    if mode != "delta" and more:
        last = batch[-1]
        next_cursor = signed(
            "sync",
            {
                "mode": "older",
                "scope": scope,
                "upper": upper,
                "id": str(last.pk),
                "stamp": last.created_at.isoformat(),
            },
        )
    snapshot = {
        "upper_seq": str(upper),
        "filter_hash": signed("read", {"scope": scope, "upper": upper}),
    }
    return {
        "items": items,
        "tombstones": tombstones,
        "next_cursor": next_cursor,
        "delta_cursor": delta,
        "snapshot": snapshot,
        "scoped_unread": scope_rows.filter(
            seq__lte=upper, read_at=None, hidden_at=None
        ).count(),
        "has_more": more,
        "counters": counters(uid),
        "server_time": now().isoformat(),
    }


def detail(request, data, id):
    fields(data)
    n = (
        service_rows(request.user.pk)
        .filter(id=id, hidden_at=None)
        .select_related("intent")
        .first()
    )
    if not n:
        from push_core.models import Notice

        if Notice.objects.filter(
            user=request.user,
            pk=id,
            group__in=GROUPS[1:],
            hidden_at=None,
            created_at__lt=now() - timedelta(days=90),
        ).exists():
            raise Problem("NOTICE_EXPIRED", 410, "通知已过期")
        missing()
    from .actions import destination

    can_open = destination(request.user, n)["target"]["kind"] != "service"
    return {
        "notice": item(n),
        "current_state": "read" if n.read_at else "unread",
        "allowed_actions": (["open"] if can_open else [])
        + ["hide"]
        + ([] if n.read_at else ["read"]),
        "route_ref": n.route_ref,
    }


def read(request, data):
    rows = service_rows(request.user.pk).filter(hidden_at=None)
    if "ids" in data:
        fields(data, "ids")
        require(isinstance(data["ids"], list) and 1 <= len(data["ids"]) <= 100)
        ids = {uuid(x) for x in data["ids"]}
        rows = rows.filter(pk__in=ids)
        total = len(ids)
    else:
        fields(data, "snapshot")
        snap = data["snapshot"]
        fields(snap, "upper_seq filter_hash")
        state = unsign("read", snap["filter_hash"], 86400)
        owner, group, _unread = state["scope"]
        require(owner == scope_key(request))
        require(state["upper"] == revision(snap["upper_seq"]))
        rows = rows.filter(seq__lte=state["upper"], read_at=None)
        if group != "all":
            rows = rows.filter(group=group)
        total = rows.count()
    updated = 0
    stamp = now()
    for n in (
        rows.select_for_update()
        .select_related("intent")
        .filter(read_at=None)
        .order_by("seq")
    ):
        plan_id = n.intent.meta.get("plan_notice_id")
        if plan_id:
            PlanNotification.objects.filter(
                pk=plan_id, recipient=request.user, read_at=None
            ).update(read_at=stamp)
        touch(n, {"read_at": stamp})
        updated += 1
    if updated:
        notify_user(request.user.pk, "services.changed")
    return {
        "updated": updated,
        "skipped": max(total - updated, 0),
        "counters": counters(request.user.id),
    }


def visibility(request, data, id):
    fields(data, "hidden revision", "undo_ref")
    require(type(data["hidden"]) is bool)
    n = service_rows(request.user.pk).select_for_update().filter(id=id).first()
    if not n:
        missing()
    if n.revision != revision(data["revision"]):
        raise Problem("REV_CONFLICT", 409, "通知已更新", current_rev=str(n.revision))
    if data["hidden"]:
        if n.hidden_at:
            missing()
        touch(n, {"hidden_at": now()})
        notify_user(request.user.pk, "services.changed")
        return {
            "revision": str(n.revision),
            "undo_ref": digest("undo", n.pk, n.revision, n.user_id),
            "undo_until": (n.hidden_at + timedelta(seconds=5)).isoformat(),
        }
    if (
        not n.hidden_at
        or now() - n.hidden_at > timedelta(seconds=5)
        or not constant_time_compare(
            str(data.get("undo_ref", "")), digest("undo", n.pk, n.revision, n.user_id)
        )
    ):
        raise Problem("ACTION_EXPIRED", 410, "撤销已过期")
    if n.group == "operation":
        from .models import Consent

        if not Consent.objects.filter(
            user=request.user, topic=n.intent.meta.get("topic"), granted=True
        ).exists():
            missing()
    touch(n, {"hidden_at": None})
    notify_user(request.user.pk, "services.changed")
    return {"revision": str(n.revision)}
