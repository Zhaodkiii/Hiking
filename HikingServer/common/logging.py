import json
import logging
import math
import os
from datetime import datetime, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

from common.request_context import request_id_var, task_id_var


_STANDARD_FIELDS = set(logging.makeLogRecord({}).__dict__) | {
    "message",
    "asctime",
    "request_id",
}


def _json_safe(value, depth=0):
    """Keep even unusual logging extras serializable without walking cyclic objects."""
    if depth >= 12:
        return "<max-depth>"
    if isinstance(value, dict):
        return {str(k): _json_safe(v, depth + 1) for k, v in value.items()}
    if isinstance(value, (list, tuple, set)):
        return [_json_safe(v, depth + 1) for v in value]
    if isinstance(value, float) and not math.isfinite(value):
        return str(value)
    if value is None or isinstance(value, (str, int, float, bool)):
        return value
    try:
        return str(value)
    except Exception:
        return f"<{type(value).__name__}>"


class RequestIdFilter(logging.Filter):
    """
    Inject request_id from contextvars into every log record.
    """

    def filter(self, record: logging.LogRecord) -> bool:
        record.request_id = (
            request_id_var.get()
            or getattr(record, "request_id", None)
            or getattr(getattr(record, "request", None), "request_id", None)
            or "-"
        )
        if task_id_var.get() and not getattr(record, "task_id", None):
            record.task_id = task_id_var.get()
        return True


class JsonFormatter(logging.Formatter):
    """
    Render logs as compact JSON for ingestion by log systems.
    """

    def format(self, record: logging.LogRecord) -> str:
        payload = {
            "ts": datetime.fromtimestamp(record.created, timezone.utc).isoformat(),
            "level": record.levelname,
            "logger": record.name,
            "message": record.getMessage(),
            "request_id": getattr(record, "request_id", "-"),
            "module_name": record.module,
            "file": record.filename,
            "function": record.funcName,
            "line": record.lineno,
            "pid": record.process,
            "thread": record.threadName,
        }

        if record.exc_info:
            payload["exc_info"] = self.formatException(record.exc_info)
        for key, value in record.__dict__.items():
            if (
                key not in _STANDARD_FIELDS
                and not key.startswith("_")
                and key not in payload
                and value is not None
            ):
                payload[key] = _json_safe(value)
        return json.dumps(payload, ensure_ascii=False, separators=(",", ":"))


class DateFolderTimedRotatingFileHandler(logging.FileHandler):
    """
    Rotate daily logs into LOG_ROOT/YYYY-MM-DD/<filename>.
    """

    def __init__(
        self,
        filename: str,
        log_root: str,
        encoding: str | None = None,
        delay: bool = False,
        utc: bool = False,
        timezone_name: str | None = None,
    ):
        self.log_root = Path(log_root)
        self.base_filename = Path(filename).name
        self.zone = (
            timezone.utc if utc else ZoneInfo(timezone_name) if timezone_name else None
        )
        self.current_date = self._date_name()
        super().__init__(
            str(self._dated_filename()), mode="a", encoding=encoding, delay=delay
        )

    def _date_name(self) -> str:
        now = datetime.now(self.zone)
        return now.strftime("%Y-%m-%d")

    def _dated_filename(self, day=None) -> Path:
        log_dir = self.log_root / (day or self.current_date)
        log_dir.mkdir(parents=True, exist_ok=True)
        return log_dir / self.base_filename

    def _switch_date_if_needed(self) -> None:
        date_name = self._date_name()
        if date_name == self.current_date:
            return
        filename = self._dated_filename(date_name).absolute()
        self.current_date = date_name
        self.baseFilename = os.fspath(filename)
        if self.stream:
            self.stream.close()
            self.stream = None
        if not self.delay:
            self.stream = self._open()

    def emit(self, record: logging.LogRecord) -> None:
        try:
            self._switch_date_if_needed()
            super().emit(record)
        except OSError:
            # A full volume or failed midnight rollover must not fail the HTTP request.
            self.handleError(record)


class BeatDispatchFilter(logging.Filter):
    """Limit identical Beat announcements in development, before handler fan-out."""

    def __init__(self, interval=60):
        super().__init__()
        from threading import Lock
        self.interval = max(0, int(interval))
        self._lock = Lock()
        self._next = {}

    def filter(self, record):
        if (not self.interval or record.name != "celery.beat"
                or record.levelno != logging.INFO or record.exc_info):
            return True
        message = record.getMessage()
        if not message.startswith("Scheduler: Sending due task "):
            return True
        with self._lock:
            if self._next.get(message, -1) > record.created:
                return False
            if len(self._next) >= 1024:
                self._next.clear()
            self._next[message] = record.created + self.interval
        return True
