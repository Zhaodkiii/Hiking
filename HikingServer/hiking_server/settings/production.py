"""Production is configured exclusively by the deployment environment."""

import os

from cryptography.fernet import Fernet
from django.core.exceptions import ImproperlyConfigured

from . import base
from .base import *  # noqa: F403


def require(condition, message):
    if not condition:
        raise ImproperlyConfigured(message)


require(not base.DEBUG and base.SECURE_SSL_REDIRECT, "Disable DEBUG and enforce HTTPS")
require(
    len(os.getenv("DJANGO_SECRET_KEY", "")) >= 50
    and not base.SECRET_KEY.startswith("django-insecure-"),
    "Set a strong DJANGO_SECRET_KEY",
)
require(len(base.SIMPLE_JWT["SIGNING_KEY"]) >= 32, "Invalid JWT signing key")
require(
    base.ALLOWED_HOSTS
    and "*" not in base.ALLOWED_HOSTS
    and "127.0.0.1" in base.ALLOWED_HOSTS,
    "Set explicit hosts including 127.0.0.1 for health checks",
)
require(
    not base.CORS_ALLOW_ALL_ORIGINS and not base.OTP_WHITELIST_PHONES,
    "Disable wildcard CORS and OTP test accounts",
)
require(
    base.DB_ENGINE == "django.db.backends.mysql"
    and os.getenv("DB_NAME", "").strip()
    and base.DATABASES["default"]["NAME"]
    not in {
        "hiking_local",
        "hiking_test",
        "sparkservice",
        "mysql",
        "sys",
        "performance_schema",
        "information_schema",
    }
    and os.getenv("DB_USER") not in {None, "", "root"}
    and os.getenv("DB_PASSWORD"),
    "Configure an independent MySQL database and non-root credentials",
)
require(
    base.HIKING_OSS_ENV == "prod"
    and os.getenv("ALIYUN_OSS_BUCKET", "").strip()
    and base.ALIYUN_OSS_BUCKET != "spark-oss",
    "Set a dedicated production OSS bucket",
)
require(not base.IM_LOCAL_QUEUE, "IM_LOCAL_QUEUE is reserved for local development")
require(not base.APNS_USE_SANDBOX, "Production must not use sandbox APNs")
for key in ("PUSH_ENDPOINT_KEY", "IM_PIN_KEY"):
    try:
        Fernet(os.getenv(key, ""))
    except (ValueError, TypeError) as exc:
        raise ImproperlyConfigured(f"Invalid {key}") from exc
require(base.IM_PIN_KEY != base.PUSH_ENDPOINT_KEY, "Use separate IM and push keys")

CORS_ALLOWED_ORIGINS = [
    url.strip()
    for url in os.getenv("CORS_ALLOWED_ORIGINS", "").split(",")
    if url.strip()
]
ACCOUNT_IDENTITY_SCOPE_ALIASES = {}
WEB_AUTH_SERVICE_ID = os.getenv("WEB_AUTH_SERVICE_ID", "")
HIKING_COMPOSE_MANAGED = True

# Only allow imported catalog references to read existing development objects.
HIKING_READ_SHARED_CATALOG = os.getenv("HIKING_READ_SHARED_CATALOG") == "1"
