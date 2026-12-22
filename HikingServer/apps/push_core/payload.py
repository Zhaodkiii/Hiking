import hashlib
import json
from pathlib import Path

from jsonschema import Draft202012Validator

validator = Draft202012Validator(
    json.loads(Path(__file__).with_name("apns.schema.json").read_text())
)


def encode(payload):
    if not validator.is_valid(payload):
        raise ValueError("invalid_alert")
    return json.dumps(payload, separators=(",", ":"), ensure_ascii=False).encode(
        "utf-8"
    )


def digest(*parts):
    return hashlib.sha256(":".join(map(str, parts)).encode()).hexdigest()[:40]


def build(delivery, prefs, rule, counts, action="HK_OPEN"):
    notice = delivery.notice
    intent, endpoint = notice.intent, delivery.endpoint
    scope = intent.meta.get("room_id") or intent.source_id
    title = "徒步"
    body = (
        "你有一条新消息"
        if notice.group in ("chat", "requests")
        else "请打开徒步查看最新安排"
    )
    if prefs.get("preview") == "type" or intent.scene == "device.probe":
        title = rule.get("title") or notice.title
        body = rule.get("body") or notice.summary
    aps = {
        "alert": {"title": title, "body": body},
        "category": action,
        "thread-id": digest(endpoint.id, endpoint.binding_rev, notice.group, scope),
    }
    data = {
        "v": 1,
        "aps": aps,
        "event_ref": str(notice.id),
        "route_ref": notice.route_ref,
        "binding_rev": str(delivery.binding_rev),
        "expires_at": int(intent.expires_at.timestamp()),
    }
    if action != "HK_OPEN":
        data["action_ref"] = delivery.action_ref
    if (
        not delivery.silent
        and prefs.get("sound", True)
        and endpoint.permission == "authorized"
        and endpoint.capabilities.get("sound") == "enabled"
    ):
        aps["sound"] = "default"
    if (
        counts
        and prefs.get("badge_enabled", True)
        and endpoint.capabilities.get("badge") == "enabled"
    ):
        aps["badge"] = counts["chat_main"]
        data["counter_rev"] = str(counts["counter_rev"])
    return data
