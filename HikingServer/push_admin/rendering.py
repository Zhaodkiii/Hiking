"""Safe content binding. No template expressions, user strings, URLs, or plan metadata."""

from datetime import datetime, timezone
import json
import re
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from .common import ensure

TAGS = frozenset(("brand", "category", "date", "time"))
CATEGORY = {
    "im": ("消息", "訊息", "Messages"),
    "plan": ("行程", "行程", "Plans"),
    "outing": ("同行邀请", "同行邀請", "Invitations"),
    "trail": ("途中队伍", "途中隊伍", "Teams"),
    "account": ("账号安全", "帳號安全", "Security"),
    "system": ("服务公告", "服務公告", "Service"),
    "social": ("互动", "互動", "Social"),
    "operation": ("订阅动态", "訂閱動態", "Subscriptions"),
}
SAMPLE = datetime(2026, 12, 22, 1, 30, tzinfo=timezone.utc)
TAG = re.compile(r"\{([a-z_]+)\}")


def variables(title, body):
    source = title + " " + body
    names = set(TAG.findall(source))
    stripped = TAG.sub("", source)
    ensure(
        names <= TAGS
        and not re.search(
            r"[:：<>/{}@\[\]\\]|\d{6}|[a-zA-Z0-9]+\.[a-zA-Z]|[\x00-\x1f]", stripped
        ),
        "仅允许品牌、通知类别、事件日期和时间，不支持任意变量、地址、链接或脚本",
    )
    return sorted(names)


def render(doc, stamp, zone="Asia/Shanghai", *, missing=False):
    if not doc:
        return {}, []
    locale = doc["locale"]
    lang = ("zh-Hans", "zh-Hant", "en").index(locale)
    values = {
        "brand": "Hiking" if lang == 2 else "徒步",
        "category": CATEGORY[doc["scene"].split(".")[0]][lang],
    }
    if not missing and stamp and zone:
        try:
            local = stamp.astimezone(ZoneInfo(zone))
            values.update(date=local.strftime("%Y-%m-%d"), time=local.strftime("%H:%M"))
        except (ZoneInfoNotFoundError, ValueError):
            pass
    unresolved = set(doc.get("variables", [])) - values.keys()
    if missing and doc.get("variables"):
        unresolved.add(doc["variables"][0])
    if unresolved:
        return {
            "title": values["brand"],
            "body": "New notification" if lang == 2 else "请打开徒步查看最新通知",
        }, sorted(unresolved)
    return {k: TAG.sub(lambda m: values[m[1]], doc[k]) for k in ("title", "body")}, []


def preview(doc, privacy, fixture):
    ensure(
        privacy in ("generic", "type") and fixture in ("synthetic", "missing", "max"),
        "仅支持合成预览",
    )
    hidden = privacy == "generic"
    alert, unresolved = render(doc, SAMPLE, missing=fixture == "missing")
    if hidden:
        alert = {"title": "徒步", "body": "你有一条新消息"}
    if fixture == "max" and not hidden:
        alert = {
            k: v.ljust(n, "山")
            for (k, n) in [("title", 32), ("body", 90)]
            for v in [alert[k]]
        }
    # Include maximum-width references for a conservative sample payload size.
    payload = {
        "aps": {
            "alert": alert,
            "thread-id": "a" * 64,
            "category": "HK_CHAT",
            "badge": 999,
            "sound": "default",
        },
        "v": 1,
        "event_ref": "b" * 64,
        "action_ref": "c" * 64,
        "route_ref": "d" * 64,
        "binding_rev": "9" * 18,
        "counter_rev": "9" * 18,
        "expires_at": 1893456000,
    }
    count = len(json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode())
    ensure(count <= 4096, "推送载荷过长")
    return dict(
        redacted_preview=alert,
        byte_size=count,
        unresolved=unresolved,
        fallback=bool(unresolved or hidden),
    )
