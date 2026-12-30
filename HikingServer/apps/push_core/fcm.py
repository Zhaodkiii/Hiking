"""FCM v1 transport for approved Android installations in the existing leased outbox."""
import re
from threading import Lock
from time import time

import httpx
from django.conf import settings

from accounts.infrastructure.apns_provider import Result


def configured():
    return bool(re.fullmatch(r"[a-z][a-z0-9-]{4,28}[a-z0-9]", settings.FCM_PROJECT_ID))


class FCMProvider:
    # A worker reuses short-lived credentials. Credentials never enter delivery payloads.
    _lock = Lock()
    _credentials = None

    @classmethod
    def _authorization(cls):
        import google.auth
        from google.auth.transport.requests import Request

        with cls._lock:
            if cls._credentials is None:
                cls._credentials, _ = google.auth.default(
                    scopes=["https://www.googleapis.com/auth/firebase.messaging"]
                )
            if not cls._credentials.valid:
                cls._credentials.refresh(Request())
            return "Bearer " + cls._credentials.token

    @classmethod
    def send(cls, *, device_token, payload, expiration, priority, environment, topic, **_):
        if not configured() or not settings.PUSH_EXTERNAL_ENABLED:
            return Result(403, "ChannelDisabled")
        if environment != settings.PUSH_ENVIRONMENT or topic != settings.APNS_TOPIC:
            return Result(403, "InvalidScope")
        ttl = min(2419200, expiration - int(time()))
        if ttl <= 0:
            return Result(400, "Expired")
        # Data only. The app validates the active binding before creating a local notification.
        aps = payload["aps"]
        message = {
            "token": device_token,
            "data": {
                "event_ref": payload["event_ref"],
                "binding_rev": str(payload["binding_rev"]),
                "expires_at": str(expiration),
                "sound": "1" if aps.get("sound") else "0",
                "title": aps["alert"]["title"],
                "body": aps["alert"]["body"],
            },
            "android": {
                "ttl": f"{ttl}s",
                "priority": "high" if priority == 10 else "normal",
            },
        }
        try:
            auth = cls._authorization()
        except Exception:
            return Result(503, "ProviderAuthentication")
        try:
            response = httpx.post(
                f"https://fcm.googleapis.com/v1/projects/{settings.FCM_PROJECT_ID}/messages:send",
                headers={"Authorization": auth},
                json={"message": message},
                timeout=8,
                follow_redirects=False,
            )
        except (httpx.ConnectTimeout, httpx.ConnectError):
            return Result(503, "NotWritten")
        except httpx.HTTPError:
            return Result(0, "ResponseUnknown")
        if response.status_code == 200:
            return Result(200)
        if response.status_code == 429:
            return Result(429, "TooManyRequests")
        try:
            details = response.json()["error"]["details"]
            if any(
                d.get("@type") == "type.googleapis.com/google.firebase.fcm.v1.FcmError"
                and d.get("errorCode") == "UNREGISTERED"
                for d in details
            ):
                return Result(410, "Unregistered")
        except (ValueError, AttributeError, KeyError, TypeError):
            pass
        return Result(response.status_code, "FcmRejected")
