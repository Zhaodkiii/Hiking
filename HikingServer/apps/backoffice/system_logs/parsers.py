import json
import re
from datetime import datetime

from django.conf import settings


CONSOLE_RE = re.compile(
    r"^(?P<level>DEBUG|INFO|WARNING|ERROR|CRITICAL)\s+"
    r"(?P<ts>\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2},\d{3})\s+"
    r"(?P<logger>[^\s]+)\s+"
    r"\[request_id=(?P<request_id>[^\]]+)\]\s+"
    r"(?P<message>.*)$"
)
STATUS_RE = re.compile(r"\bstatus(?:_code)?=(?P<status_code>\d{3})\b")
DURATION_RE = re.compile(r"\bduration_ms=(?P<duration_ms>\d+)\b")
METHOD_PATH_RE = re.compile(
    r"\b(?P<method>GET|POST|PUT|PATCH|DELETE|OPTIONS)\s+(?P<path>/[^\s]+)"
)
ERROR_CODE_RE = re.compile(r'"code"\s*:\s*(?P<error_code>\d+)')
ERROR_MSG_RE = re.compile(r'"msg"\s*:\s*"(?P<error_message>[^"]+)"')


def _is_slow(duration):
    return (
        isinstance(duration, (int, float))
        and settings.LOG_SLOW_REQUEST_MS > 0
        and duration >= settings.LOG_SLOW_REQUEST_MS
    )


def parse_console_line(line: str) -> dict:
    raw = line.rstrip("\n")
    if not raw:
        return {"parse_status": "empty", "raw": raw}

    match = CONSOLE_RE.match(raw)
    if not match:
        return {"parse_status": "unparsed", "message": raw, "raw": raw}

    row = match.groupdict()
    message = row["message"]
    try:
        row["timestamp"] = datetime.strptime(
            row.pop("ts"), "%Y-%m-%d %H:%M:%S,%f"
        ).isoformat()
    except ValueError:
        return {"parse_status": "unparsed", "message": raw, "raw": raw}
    row["parse_status"] = "parsed"
    row["raw"] = raw

    for regex, key, caster in (
        (STATUS_RE, "status_code", int),
        (DURATION_RE, "duration_ms", int),
        (ERROR_CODE_RE, "error_code", int),
        (ERROR_MSG_RE, "error_message", str),
    ):
        found = regex.search(message)
        if found:
            row[key] = caster(found.group(key))

    method_path = METHOD_PATH_RE.search(message)
    if method_path:
        row["method"] = method_path.group("method")
        row["path"] = method_path.group("path")

    row["slow"] = " slow=true" in message or (
        bool(row.get("method")) and _is_slow(row.get("duration_ms"))
    )
    return row


def parse_log_line(line: str) -> dict:
    raw = line.rstrip("\n")
    if not raw:
        return {"parse_status": "empty", "raw": raw}

    if raw.startswith("{"):
        try:
            payload = json.loads(raw)
        except (ValueError, RecursionError):
            pass
        else:
            if not isinstance(payload, dict):
                return {"parse_status": "unparsed", "message": raw, "raw": raw}
            return {
                "parse_status": "parsed",
                "slow": payload.get(
                    "slow",
                    bool(payload.get("method"))
                    and _is_slow(payload.get("duration_ms")),
                )
                is True,
                "error_code": payload.get("error_code"),
                "timestamp": payload.get("ts"),
                "level": payload.get("level"),
                "logger": payload.get("logger"),
                "request_id": payload.get("request_id"),
                "method": payload.get("method"),
                "path": payload.get("path"),
                "status_code": payload.get("status_code"),
                "duration_ms": payload.get("duration_ms"),
                "error_message": payload.get("error_message"),
                "message": payload.get("message") or "",
                "raw": payload,
            }

    return parse_console_line(raw)


def match_status(row: dict, status: str) -> bool:
    if not status:
        return True

    if status == "slow":
        return bool(row.get("slow"))
    code = row.get("status_code")
    try:
        code = int(code) if code is not None else None
    except (TypeError, ValueError, OverflowError):
        code = None
    level = (str(row.get("level") or "")).upper()
    message = str(row.get("message") or "")

    if status.endswith("xx") and len(status) == 3 and status[0].isdigit():
        if code is None:
            return False
        start = int(status[0]) * 100
        return start <= int(code) < start + 100
    if status.isdigit():
        return int(code or 0) == int(status)
    if status == "failed":
        if code is not None:
            return code >= 400
        return (
            level in {"WARNING", "ERROR", "CRITICAL"}
            or "failed" in message.lower()
            or "失败" in message
        )
    return True
