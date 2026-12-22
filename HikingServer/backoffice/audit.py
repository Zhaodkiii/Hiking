from typing import Any
from datetime import date, datetime

from backoffice.models import AdminAuditLog


SENSITIVE_KEYS = {
    "password", "refresh", "access", "token", "key", "api_key", "access_token",
    "refresh_token", "authorization", "cookie", "private_key", "token_hex",
    "device_token", "push_token", "revoke_handle", "download_ref", "action_ref",
    "route_ref", "otp", "verification_code", "phone", "phone_number", "receiver_phone",
    "latitude", "longitude", "coordinates",
}


def _sanitize(data: Any):
    # Ensure JSONField-safe primitives: datetime/date -> isoformat string.
    if isinstance(data, (datetime, date)):
        return data.isoformat()
    if isinstance(data, dict):
        result = {}
        for key, value in data.items():
            if str(key).lower() in SENSITIVE_KEYS:
                result[key] = "***"
            else:
                result[key] = _sanitize(value)
        return result
    if isinstance(data, list):
        return [_sanitize(item) for item in data]
    return data


def write_audit_log(request, *, action: str, resource_type: str = "", resource_id: str = "", status_code: int = 200, response_payload=None):
    user = request.user if getattr(request, "user", None) and request.user.is_authenticated else None
    payload = None
    if resource_type == "auth":
        # Authentication audit needs the actor and result only. Ignore any
        # extra fields, including aliases unknown to the login serializer.
        response_payload = None
    elif isinstance(getattr(request, "data", None), dict):
        payload = _sanitize(dict(request.data))

    try:
        AdminAuditLog.objects.create(
            user=user,
            action=action,
            resource_type=resource_type,
            resource_id=resource_id,
            method=request.method,
            path=request.path,
            status_code=status_code,
            request_id=getattr(request, "request_id", "") or "",
            ip_address=request.META.get("HTTP_X_FORWARDED_FOR", request.META.get("REMOTE_ADDR", "")) or "",
            user_agent=request.META.get("HTTP_USER_AGENT", "") or "",
            request_payload=payload,
            response_payload=_sanitize(response_payload),
        )
    except Exception:
        # Audit log should never break business endpoints.
        return
