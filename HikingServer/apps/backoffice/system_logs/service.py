from array import array
from collections import deque
from dataclasses import dataclass
from os import fstat

from common.exceptions import APIError

from .exposure import expose_log_value, raw_preview
from .parsers import match_status, parse_log_line
from .registry import (
    LOG_MODULES,
    MAX_FILE_BYTES,
    build_log_context,
    list_module_dates,
    resolve_log_file,
)


MAX_SCAN_LINES = 200_000
MAX_PAGE_SIZE = 200


@dataclass
class SystemLogQuery:
    date: str
    module: str
    level: str = ""
    status: str = ""
    request_id: str = ""
    path: str = ""
    keyword: str = ""
    page: int = 1
    page_size: int = 50
    order: str = "desc"


def _scan_window(fp, newest):
    """Keep physical offsets, never a list of parsed log objects. Snapshot the file length."""
    size = fstat(fp.fileno()).st_size
    end = size if newest else min(size, MAX_FILE_BYTES)
    start = max(0, end - MAX_FILE_BYTES)
    skipped = 0
    # Preserve absolute line numbers for the detail API, even when reading the tail.
    while start:
        chunk = fp.read(min(start, 1024 * 1024))
        if not chunk:
            return [], 0, True
        skipped += chunk.count(b"\n")
        start -= len(chunk)
        if not start and not chunk.endswith(b"\n"):
            while block := fp.readline(min(65536, end - fp.tell())):
                if block.endswith(b"\n"):
                    skipped += 1
                    break
    positions = deque(maxlen=MAX_SCAN_LINES)
    count = 0
    limited = size > MAX_FILE_BYTES
    offset = fp.tell()
    while offset < end:
        if not newest and count == MAX_SCAN_LINES:
            limited = True
            break
        line = fp.readline(end - offset)
        if not line or (not line.endswith(b"\n") and end < size):
            break
        positions.append(offset)
        count += 1
        offset += len(line)
    return (
        positions,
        skipped + count - len(positions),
        limited or count > len(positions),
    )


class SystemLogService:
    @staticmethod
    def list_modules() -> dict:
        items = []
        for item in LOG_MODULES.values():
            items.append(
                {
                    "value": item.value,
                    "label": item.label,
                    "file": item.filename,
                    "available_dates": list_module_dates(item.value),
                }
            )
        return {
            **build_log_context(),
            "items": items,
        }

    @staticmethod
    def query(query: SystemLogQuery) -> dict:
        path = resolve_log_file(date=query.date, module=query.module)
        page_size = min(max(query.page_size, 1), MAX_PAGE_SIZE)
        page = max(query.page, 1)

        if not path.exists():
            return {
                "items": [],
                "pagination": {
                    "page": page,
                    "page_size": page_size,
                    "total": 0,
                    "total_pages": 0,
                },
                "scan_limited": False,
                "context": {
                    **build_log_context(date=query.date, module=query.module),
                    "file_exists": False,
                },
            }

        newest = query.order == "desc"
        start = (page - 1) * page_size
        page_rows = []
        with path.open("rb") as fp:
            positions, skipped, scan_limited = _scan_window(fp, newest)
            # Only store the offsets and line numbers of matches. A 200k-line
            # search must not retain 200k decoded JSON dictionaries.
            offsets = array("Q")
            numbers = array("Q")
            filtered = any(
                (query.level, query.status, query.request_id, query.path, query.keyword)
            )
            if positions:
                fp.seek(positions[0])
            for number, offset in enumerate(positions, skipped + 1):
                raw = fp.readline()
                if not raw.strip():
                    continue
                if filtered and not SystemLogService._match(
                    parse_log_line(raw.decode("utf-8", "replace")), query
                ):
                    continue
                offsets.append(offset)
                numbers.append(number)
            total = len(offsets)
            indexes = range(total - 1, -1, -1) if newest else range(total)
            for index in indexes[start : start + page_size]:
                fp.seek(offsets[index])
                row = parse_log_line(fp.readline().decode("utf-8", "replace"))
                row.update(
                    line_no=numbers[index],
                    date=query.date,
                    module=query.module,
                    file=path.name,
                )
                page_rows.append(row)

        return {
            "items": [SystemLogService._serialize_list_item(row) for row in page_rows],
            "pagination": {
                "page": page,
                "page_size": page_size,
                "total": total,
                "total_pages": (total + page_size - 1) // page_size if total else 0,
            },
            "scan_limited": scan_limited,
            "context": {
                **build_log_context(date=query.date, module=query.module),
                "file_exists": True,
            },
        }

    @staticmethod
    def detail(*, date: str, module: str, line_no: int) -> dict:
        path = resolve_log_file(date=date, module=module)
        if not path.exists():
            raise APIError("log_file_not_found", code=40471, status_code=404)
        if line_no < 1:
            raise APIError("invalid_line_no", code=40075, status_code=400)

        with path.open("r", encoding="utf-8", errors="replace") as fp:
            for current, line in enumerate(fp, start=1):
                if current == line_no:
                    row = parse_log_line(line)
                    return SystemLogService._serialize_detail(
                        row, date=date, module=module, line_no=line_no, file=path.name
                    )
        raise APIError("log_line_not_found", code=40472, status_code=404)

    @staticmethod
    def _match(row: dict, query: SystemLogQuery) -> bool:
        if query.level and (row.get("level") or "").upper() != query.level.upper():
            return False
        if query.request_id and row.get("request_id") != query.request_id:
            return False
        if query.path:
            path_value = row.get("path") or ""
            message = row.get("message") or ""
            if query.path not in path_value and query.path not in message:
                return False
        if query.keyword:
            haystack = str(row.get("raw", "")).lower()
            if query.keyword.lower() not in haystack:
                return False
        return match_status(row, query.status)

    @staticmethod
    def _serialize_list_item(row: dict) -> dict:
        date = row.get("date", "")
        module = row.get("module", "")
        line_no = row.get("line_no", 0)
        raw = row.get("raw", "")
        return {
            "id": f"{date}:{module}:{line_no}",
            "date": date,
            "module": module,
            "file": row.get("file", ""),
            "line_no": line_no,
            "timestamp": row.get("timestamp"),
            "level": row.get("level") or "",
            "logger": row.get("logger") or "",
            "request_id": row.get("request_id") or "",
            "method": row.get("method"),
            "path": row.get("path"),
            "status_code": row.get("status_code"),
            "duration_ms": row.get("duration_ms"),
            "slow": row.get("slow", False),
            "error_code": row.get("error_code"),
            "error_message": row.get("error_message"),
            "message": row.get("message") or "",
            "raw_preview": raw_preview(raw),
        }

    @staticmethod
    def _serialize_detail(
        row: dict, *, date: str, module: str, line_no: int, file: str
    ) -> dict:
        raw = row.get("raw", "")
        raw_text = raw if isinstance(raw, str) else str(raw)
        parsed = expose_log_value(
            {
                "level": row.get("level"),
                "timestamp": row.get("timestamp"),
                "logger": row.get("logger"),
                "request_id": row.get("request_id"),
                "method": row.get("method"),
                "path": row.get("path"),
                "status_code": row.get("status_code"),
                "duration_ms": row.get("duration_ms"),
                "error_code": row.get("error_code"),
                "error_message": row.get("error_message"),
                "message": row.get("message"),
                "parse_status": row.get("parse_status"),
            }
        )
        if isinstance(raw, dict):
            parsed.update(expose_log_value(raw))

        request_id = row.get("request_id") or ""
        return {
            "date": date,
            "module": module,
            "file": file,
            "line_no": line_no,
            "parsed": parsed,
            "raw": raw_text if isinstance(raw, str) else expose_log_value(raw),
            "related_query": {"request_id": request_id} if request_id else {},
        }
