import re
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from django.conf import settings
from django.utils.timezone import now

from accounts.services.device_login_service import DeviceLoginService
from map_chat.core import Failure, get_room, notify_user
from map_chat.models import Inbox
from push_core.events import frame, touch

from .bridge import ROOM_MODES, TOPICS, counters, effective, service_rows
from .http import Problem, digest, fields, match, missing, require, revision, uuid
from .models import Consent, ConsentEvent, Preference

TOPIC_LIST = ("campaign", "route")
TIME_RE = re.compile(r"([01][0-9]|2[0-3]):[0-5][0-9]")
SWITCHES = {
    "push_enabled",
    "badge_enabled",
    "sound",
    "in_app_banner",
    "in_app_sound",
    "in_app_haptic",
    "in_app_detail",
}


def _room(user, room_id, *, lock=False):
    if not settings.IM_ENABLED or DeviceLoginService.is_device_account(user=user):
        missing()
    try:
        return get_room(user, room_id, lock=lock)
    except Failure:
        missing()


def current(request, data):
    fields(data, "", "scope scope_id")
    scope = data.get("scope", "account")
    if scope == "room":
        room = _room(request.user, uuid(data.get("scope_id")))
        row = Inbox.objects.filter(user=request.user, room=room).first()
        if not row and room.destination_id:
            row = Inbox(user=request.user, room=room, folder="main", revision=0)
        if not row:
            missing()
        return {
            "revision": str(row.revision),
            "values": {"mode": ROOM_MODES.get(row.mute_preference, "mute")},
            "effective": effective(request.user.id, room.uuid),
            "explanation": "受账号和系统设置限制",
            "timezone": room.timezone,
            "membership_epoch": str(
                room.member.membership_epoch if room.plan_id else 0
            ),
        }
    require(scope in ("account", "device") and "scope_id" not in data)
    pref = Preference.objects.filter(user=request.user).first()
    values = effective(request.user.pk, device_id=request.install.device_id)
    values["consent_revisions"] = {
        c.topic: str(c.revision) for c in Consent.objects.filter(user=request.user)
    }
    for topic in TOPIC_LIST:
        values["consent_revisions"].setdefault(topic, "0")
    actual = values.copy()
    if not values["push_enabled"]:
        actual["topics"] = dict.fromkeys(TOPICS, False)
    return {
        "revision": str(pref.revision if pref else 0),
        "values": values,
        "effective": actual,
        "explanation": (
            "系统权限和会话设置可能进一步限制提醒"
            if actual["push_enabled"]
            else "账号提醒已关闭"
        ),
        "timezone": values["timezone"],
    }


def update(request, data):
    fields(data, "changes", "timezone")
    changes = data["changes"]
    require(
        isinstance(changes, dict)
        and changes
        and changes.keys() <= SWITCHES.union({"topics", "quiet", "preview"})
    )
    for key in changes.keys() & SWITCHES:
        require(type(changes[key]) is bool)
    if "preview" in changes:
        require(changes["preview"] in ("generic", "type"))
    if "topics" in changes:
        topics = changes["topics"]
        require(
            isinstance(topics, dict)
            and topics.keys() <= TOPICS.keys()
            and all(type(x) is bool for x in topics.values())
        )
    pref, _ = Preference.objects.select_for_update().get_or_create(user=request.user)
    match(request, pref.revision)
    old = effective(request.user.pk, device_id=request.install.device_id)
    if "topics" in changes:
        changes["topics"] = {**pref.values.get("topics", {}), **changes["topics"]}
    if "quiet" in changes or "timezone" in data:
        quiet = (
            changes.get("quiet", old["quiet"]).copy()
            if isinstance(changes.get("quiet", {}), dict)
            else None
        )
        fields(quiet, "enabled start end", "zone")
        require(type(quiet["enabled"]) is bool and quiet["start"] != quiet["end"])
        for key in ("start", "end"):
            require(isinstance(quiet[key], str) and TIME_RE.fullmatch(quiet[key]))
        quiet["zone"] = data.get("timezone", quiet.get("zone", old["timezone"]))
        try:
            require(isinstance(quiet["zone"], str))
            ZoneInfo(quiet["zone"])
        except (ZoneInfoNotFoundError, ValueError):
            raise Problem() from None
        changes["quiet"] = quiet
    local = {
        key: value
        for key, value in changes.items()
        if key.startswith("in_app_") or key == "badge_enabled"
    }
    if local:
        require(len(local) == len(changes))
        key = digest("device", request.install.device_id.lower())
        pref.values.setdefault("_devices", {}).setdefault(key, {}).update(local)
    pref.values.update(
        {key: value for key, value in changes.items() if key not in local}
    )
    pref.revision += 1
    pref.save()
    frame(request.user.pk, "policy.changed", change_rev=str(pref.revision))
    return dict(**current(request, {}), applied_at=now().isoformat())


def room_policy(request, data, id):
    fields(data, "mode expected_rev", "membership_epoch")
    room = _room(request.user, id, lock=True)
    row = Inbox.objects.select_for_update().filter(room=room, user=request.user).first()
    if not row and room.destination_id:
        row = Inbox(user=request.user, room=room, folder="main", revision=0)
    if not row:
        missing()
    modes = {v: k for k, v in ROOM_MODES.items()}
    mode = data["mode"]
    require(
        isinstance(mode, str)
        and mode in modes
        and not (mode == "mentions" and room.type == "direct")
    )
    if revision(data["expected_rev"]) != row.revision or (
        room.plan_id
        and revision(data.get("membership_epoch")) != room.member.membership_epoch
    ):
        raise Problem("REV_CONFLICT", 409, "会话已变化", current_rev=str(row.revision))
    if room.destination_id and row.mute_preference != modes[mode]:
        row.subscription_after_seq = room.last_seq
    row.mute_preference = modes[mode]
    row.muted = mode in ("mute", "mentions") or (
        mode == "inherit" and row.folder == "requests"
    )
    row.revision += 1
    row.save()
    notify_user(request.user.pk, "inbox.changed", room_id=str(room.uuid))
    return {
        "mode": mode,
        "effective": effective(request.user.pk, room.uuid)["room_mode"],
        "revision": str(row.revision),
        "counters": counters(request.user.pk),
    }


def consent(request, data, topic):
    fields(data, "granted copy_rev source expected_rev")
    require(topic in TOPIC_LIST and type(data["granted"]) is bool)
    require(
        isinstance(data["source"], str)
        and re.fullmatch("[A-Za-z0-9_.-]{1,64}", data["source"])
    )
    row, _ = Consent.objects.select_for_update().get_or_create(
        user=request.user, topic=topic
    )
    if data["granted"] and (
        str(data["copy_rev"]) != "1" or revision(data["expected_rev"]) != row.revision
    ):
        raise Problem(
            "REV_CONFLICT", 409, "请重新确认最新订阅说明", current_rev=str(row.revision)
        )
    row.granted = data["granted"]
    row.revision += 1
    row.save()
    ConsentEvent.objects.create(
        consent=row,
        revision=row.revision,
        granted=row.granted,
        copy_rev="1",
        source=data["source"],
    )
    if not row.granted:
        for notice in service_rows(request.user.pk).filter(
            intent__scene=f"operation.{topic}", hidden_at=None
        ):
            touch(notice, {"hidden_at": now()})
    frame(request.user.pk, "policy.changed", change_rev=str(row.revision))
    return {
        "consent_rev": str(row.revision),
        "effective_at": row.effective_at.isoformat(),
        "granted": row.granted,
    }
