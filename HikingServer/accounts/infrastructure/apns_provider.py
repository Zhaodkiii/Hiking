"""Bounded, environment-specific APNs transport. No message text or URLs in diagnostics."""

import logging
import os
import re
import threading
import time
from dataclasses import dataclass
from pathlib import Path

import httpx
import jwt
from django.conf import settings


# httpx INFO normally includes the request path (the device token).
class _HidePushPath(logging.Filter):
    def filter(self, record):
        return "/3/device/" not in record.getMessage()


logging.getLogger("httpx").addFilter(_HidePushPath())
for _name in ("httpcore.http2", "httpcore.connection"):
    logging.getLogger(_name).setLevel(logging.WARNING)


@dataclass(frozen=True)
class Result:
    code: int
    reason: str = ""
    timestamp_ms: int | None = None


class APNsProvider:
    _lock = threading.RLock()
    _auth = None
    _pool = None
    _pool_key = None

    @staticmethod
    def _base_url():
        return (
            "https://api.sandbox.push.apple.com"
            if settings.APNS_USE_SANDBOX
            else "https://api.push.apple.com"
        )

    @staticmethod
    def _load_private_key():
        path = Path(settings.APNS_AUTH_KEY_PATH)
        if not path.is_file() or path.stat().st_mode & 0o077:
            return None
        return path.read_bytes()

    @classmethod
    def _credentials(cls):
        return (
            os.getpid(),
            cls._base_url(),
            settings.APNS_TOPIC,
            settings.APNS_KEY_ID,
            settings.APNS_TEAM_ID,
            settings.APNS_AUTH_KEY_PATH,
        )

    @classmethod
    def _build_jwt(cls):
        scope = cls._credentials()
        if not all(scope):
            return None
        with cls._lock:
            stamp = int(time.time())
            if cls._auth and cls._auth[0] == scope and 0 <= stamp - cls._auth[1] < 2700:
                return cls._auth[2]
            pem = cls._load_private_key()
            if not pem:
                return None
            token = jwt.encode(
                {"iss": settings.APNS_TEAM_ID, "iat": stamp},
                pem,
                algorithm="ES256",
                headers={"kid": settings.APNS_KEY_ID},
            )
            cls._auth = scope, stamp, token
            return token

    @classmethod
    def _client(cls):
        with cls._lock:
            scope = cls._credentials()
            if cls._pool is None or cls._pool_key != scope:
                cls._pool = httpx.Client(
                    http2=True,
                    http1=False,
                    timeout=10,
                    trust_env=False,
                    limits=httpx.Limits(
                        max_connections=8,
                        max_keepalive_connections=4,
                        keepalive_expiry=300,
                    ),
                )
                cls._pool_key = scope
            return cls._pool

    @classmethod
    def send(
        cls,
        *,
        device_token,
        payload,
        apns_id,
        expiration,
        environment,
        topic,
        priority=10,
        collapse=""
    ):
        if not settings.PUSH_EXTERNAL_ENABLED:
            return Result(0, "ChannelDisabled")
        env = "sandbox" if settings.APNS_USE_SANDBOX else "production"
        if (
            environment != env
            or topic != settings.APNS_TOPIC
            or topic != "cn.zhaodk.DreamHua"
        ):
            return Result(0, "ScopeMismatch")
        if not re.fullmatch(r"(?:[0-9a-fA-F]{2})+", device_token or ""):
            return Result(400, "BadDeviceToken")
        from push_core.payload import encode

        try:
            data = encode(payload)
        except ValueError:
            return Result(400, "BadPayload")
        if len(data) > 4096:
            return Result(413, "PayloadTooLarge")
        if len(collapse.encode()) > 64 or priority not in {5, 10}:
            return Result(400, "BadHeaders")
        try:
            auth = cls._build_jwt()
        except Exception:
            return Result(0, "CredentialUnavailable")
        if not auth:
            return Result(0, "CredentialUnavailable")
        headers = {
            "authorization": "bearer " + auth,
            "apns-topic": topic,
            "apns-push-type": "alert",
            "apns-expiration": str(expiration),
            "apns-id": str(apns_id),
            "apns-priority": str(priority),
            "content-type": "application/json",
        }
        if collapse:
            headers["apns-collapse-id"] = collapse
        try:
            resp = cls._client().post(
                cls._base_url() + "/3/device/" + device_token,
                content=data,
                headers=headers,
            )
        except (httpx.ConnectError, httpx.ConnectTimeout, httpx.PoolTimeout):
            return Result(0, "NotWritten")
        except Exception:
            return Result(0, "ResponseUnknown")
        if resp.status_code == 200:
            return Result(200)
        try:
            error = resp.json()
            reason = error.get("reason")
            timestamp = error.get("timestamp")
            if not isinstance(reason, str) or not re.fullmatch(
                r"[A-Za-z]{1,64}", reason
            ):
                reason = "ProviderError"
            return Result(
                resp.status_code, reason, timestamp if type(timestamp) is int else None
            )
        except (ValueError, AttributeError):
            return Result(resp.status_code, "ProviderError")
