"""Only local commands read the workspace .env file."""
import os
from copy import deepcopy as _deepcopy
from urllib.parse import urlsplit

from dotenv import dotenv_values, load_dotenv

from .shared import BASE_DIR

load_dotenv(BASE_DIR / ".env")
# Local-only shared SMTP file. Do not import another project's DB, signing keys or backend class.
if mail_env := os.getenv("HIKING_SMTP_ENV_FILE"):
    mail = dotenv_values(mail_env, interpolate=False)
    for key in ("EMAIL_HOST", "EMAIL_PORT", "EMAIL_HOST_USER", "EMAIL_HOST_PASSWORD",
                "EMAIL_USE_SSL", "EMAIL_USE_TLS", "DEFAULT_FROM_EMAIL", "EMAIL_TIMEOUT"):
        if mail.get(key):
            os.environ.setdefault(key, mail[key])
    del mail
from .base import *  # noqa: E402,F403

if "HIKING_CACHE_PROJECTIONS" not in os.environ:
    HIKING_CACHE_PROJECTIONS = frozenset({"files", "routes"})

SECURE_SSL_REDIRECT = os.getenv("SECURE_SSL_REDIRECT", "false").lower() in ("1", "true", "yes")

# Keep production and the shared base LOGGING dictionary unchanged.
LOGGING = _deepcopy(LOGGING)  # noqa: F405
LOGGING["filters"]["local_beat_dispatch"] = {
    "()": "common.logging.BeatDispatchFilter",
    "interval": os.getenv("LOG_BEAT_DISPATCH_INTERVAL", "60"),
}
LOGGING["loggers"]["celery.beat"] = {
    "handlers": [], "propagate": True, "filters": ["local_beat_dispatch"],
}

# Only the dedicated local development stack may publish synthetic positions.
_loopback = {"localhost", "127.0.0.1", "::1"}
FIELD_SIMULATOR = (
    os.getenv("HIKING_ISOLATED_SIMULATOR", "1") == "1"
    and DATABASES["default"]["NAME"] == "hiking_local"  # noqa: F405
    and DATABASES["default"]["HOST"] in _loopback  # noqa: F405
    and urlsplit(IM_REDIS_URL).hostname in _loopback  # noqa: F405
    and HIKING_OSS_ENV == "dev" and APNS_USE_SANDBOX  # noqa: F405
)
