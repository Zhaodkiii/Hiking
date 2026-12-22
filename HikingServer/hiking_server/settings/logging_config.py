import os
from pathlib import Path

from .shared import BASE_DIR

# -------------------------
# Logging
# -------------------------
LOG_LEVEL = os.getenv("LOG_LEVEL", "INFO").upper()
LOG_FORMAT = os.getenv("LOG_FORMAT", "console")
if LOG_FORMAT not in {"console", "json"}:
    LOG_FORMAT = "console"
LOG_BACKUP_COUNT = int(os.getenv("LOG_BACKUP_COUNT", "30"))
LOG_RETENTION_DAYS = int(os.getenv("LOG_RETENTION_DAYS", "30"))
LOG_ROOT = Path(os.getenv("LOG_ROOT", BASE_DIR / "logs"))
# Optional host path hint for backoffice display only; never used for file reads.
LOG_HOST_PATH_HINT = os.getenv("LOG_HOST_PATH_HINT", "").strip()
LOG_DIR = LOG_ROOT / os.getenv("LOG_DATE", "")
if not os.getenv("LOG_DATE"):
    from datetime import datetime

    LOG_DIR = LOG_ROOT / datetime.now().strftime("%Y-%m-%d")
os.makedirs(LOG_DIR, exist_ok=True)

LOGGING = {
    "version": 1,
    "disable_existing_loggers": False,
    "filters": {
        "request_id": {
            "()": "common.logging.RequestIdFilter",
        }
    },
    "formatters": {
        "console": {
            "format": "%(levelname)s %(asctime)s %(name)s [request_id=%(request_id)s] %(message)s",
        },
        "json": {
            "()": "common.logging.JsonFormatter",
        }
    },
    "handlers": {
        "console": {
            "class": "logging.StreamHandler",
            "formatter": LOG_FORMAT,
            "level": LOG_LEVEL,
            "filters": ["request_id"],
        },
        "app_file": {
            "class": "common.logging.DateFolderTimedRotatingFileHandler",
            "filename": "app.log",
            "log_root": str(LOG_ROOT),
            "when": "midnight",
            "backupCount": LOG_BACKUP_COUNT,
            "encoding": "utf-8",
            "formatter": LOG_FORMAT,
            "level": LOG_LEVEL,
            "filters": ["request_id"],
        },
        "access_file": {
            "class": "common.logging.DateFolderTimedRotatingFileHandler",
            "filename": "access.log",
            "log_root": str(LOG_ROOT),
            "when": "midnight",
            "backupCount": LOG_BACKUP_COUNT,
            "encoding": "utf-8",
            "formatter": LOG_FORMAT,
            "level": LOG_LEVEL,
            "filters": ["request_id"],
        },
        "access_api_io_file": {
            "class": "common.logging.DateFolderTimedRotatingFileHandler",
            "filename": "access_api_io.log",
            "log_root": str(LOG_ROOT),
            "when": "midnight",
            "backupCount": LOG_BACKUP_COUNT,
            "encoding": "utf-8",
            "formatter": LOG_FORMAT,
            "level": LOG_LEVEL,
            "filters": ["request_id"],
        },
        "celery_file": {
            "class": "common.logging.DateFolderTimedRotatingFileHandler",
            "filename": "celery.log",
            "log_root": str(LOG_ROOT),
            "when": "midnight",
            "backupCount": LOG_BACKUP_COUNT,
            "encoding": "utf-8",
            "formatter": LOG_FORMAT,
            "level": LOG_LEVEL,
            "filters": ["request_id"],
        },
        "file_manager_file": {
            "class": "common.logging.DateFolderTimedRotatingFileHandler",
            "filename": "file_manager.log",
            "log_root": str(LOG_ROOT),
            "when": "midnight",
            "backupCount": LOG_BACKUP_COUNT,
            "encoding": "utf-8",
            "formatter": LOG_FORMAT,
            "level": LOG_LEVEL,
            "filters": ["request_id"],
        },
        "notification_center_file": {
            "class": "common.logging.DateFolderTimedRotatingFileHandler",
            "filename": "notification_center.log",
            "log_root": str(LOG_ROOT),
            "when": "midnight",
            "backupCount": LOG_BACKUP_COUNT,
            "encoding": "utf-8",
            "formatter": LOG_FORMAT,
            "level": LOG_LEVEL,
            "filters": ["request_id"],
        },
    },
    "loggers": {
        "django": {"handlers": ["console", "app_file"], "level": LOG_LEVEL, "propagate": True},
        "accounts": {"handlers": ["console", "app_file"], "level": LOG_LEVEL, "propagate": True},
        "accounts.infrastructure.sms_provider": {
            "handlers": ["console", "notification_center_file", "app_file"],
            "level": LOG_LEVEL,
            "propagate": False,
        },
        "map_chat.urls": {"handlers": ["console", "app_file"], "level": LOG_LEVEL, "propagate": False},
        "accounts.request": {"handlers": ["console", "access_file"], "level": LOG_LEVEL, "propagate": False},
        "accounts.api_io": {
            "handlers": ["console", "access_api_io_file"],
            "level": LOG_LEVEL,
            "propagate": False,
        },
        "accounts.flow": {"handlers": ["console", "access_file", "app_file"], "level": LOG_LEVEL, "propagate": False},
        "celery": {"handlers": ["console", "celery_file"], "level": LOG_LEVEL, "propagate": True},
        "notification_center": {
            "handlers": ["console", "notification_center_file", "app_file"],
            "level": LOG_LEVEL,
            "propagate": False,
        },
        "file_manager": {"handlers": ["console", "file_manager_file", "app_file"], "level": LOG_LEVEL, "propagate": False},
        "file_manager.api_io": {"handlers": ["console", "file_manager_file"], "level": LOG_LEVEL, "propagate": False},
    },
}
