"""Only local commands read the workspace .env file."""
import os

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
