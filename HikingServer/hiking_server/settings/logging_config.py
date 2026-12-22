"""Shared logging destinations. Each logger owns its output exactly once."""

import os
from pathlib import Path

from .shared import BASE_DIR, TIME_ZONE

LOG_LEVEL = os.getenv("LOG_LEVEL", "INFO").upper()
LOG_FORMAT = os.getenv("LOG_FORMAT", "console").lower()
if LOG_FORMAT not in {"console", "json"}:
    LOG_FORMAT = "console"
LOG_ROOT = Path(os.getenv("LOG_ROOT", BASE_DIR / "logs"))
LOG_HOST_PATH_HINT = os.getenv("LOG_HOST_PATH_HINT", "").strip()
LOG_SLOW_REQUEST_MS = int(os.getenv("LOG_SLOW_REQUEST_MS", "1000"))
LOG_HEALTH_REQUESTS = os.getenv("LOG_HEALTH_REQUESTS", "false").lower() in (
    "1",
    "true",
    "yes",
)
CELERY_WORKER_HIJACK_ROOT_LOGGER = False


def _file_handler(filename):
    return {
        "class": "common.logging.DateFolderTimedRotatingFileHandler",
        "filename": filename,
        "log_root": str(LOG_ROOT),
        "timezone_name": TIME_ZONE,
        "encoding": "utf-8",
        "delay": True,
        "formatter": LOG_FORMAT,
        "level": LOG_LEVEL,
        "filters": ["request_id"],
    }


def _route(*files):
    return {"handlers": ["console", *files], "level": LOG_LEVEL, "propagate": False}


LOGGING = {
    "version": 1,
    "disable_existing_loggers": False,
    "filters": {"request_id": {"()": "common.logging.RequestIdFilter"}},
    "formatters": {
        "console": {
            "format": "%(levelname)s %(asctime)s %(name)s [request_id=%(request_id)s] %(message)s"
        },
        "json": {"()": "common.logging.JsonFormatter"},
    },
    "handlers": {
        "console": {
            "class": "logging.StreamHandler",
            "formatter": LOG_FORMAT,
            "level": LOG_LEVEL,
            "filters": ["request_id"],
        },
        **{
            f"{name}_file": _file_handler(f"{name}.log")
            for name in (
                "app",
                "access",
                "access_api_io",
                "celery",
                "file_manager",
                "notification_center",
            )
        },
    },
    "loggers": {
        **{
            name: _route("app_file")
            for name in (
                "django",
                "accounts",
                "common",
                "backoffice",
                "hiking_server",
                "hiking",
                "hiking_routes",
                "hiking_plans",
                "hiking_records",
                "map_chat",
                "push_admin",
                "push_core",
                "push_mobile",
            )
        },
        "accounts.infrastructure.sms_provider": _route(
            "notification_center_file", "app_file"
        ),
        "accounts.request": _route("access_file"),
        "accounts.api_io": _route("access_api_io_file"),
        "accounts.flow": _route("access_file", "app_file"),
        "celery": _route("celery_file"),
        "notification_center": _route("notification_center_file", "app_file"),
        "file_manager": _route("file_manager_file", "app_file"),
        "file_manager.api_io": _route("file_manager_file"),
    },
}
