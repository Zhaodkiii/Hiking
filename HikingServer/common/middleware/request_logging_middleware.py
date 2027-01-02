import logging
import time
import json
import os

from django.conf import settings


logger = logging.getLogger("accounts.request")
io_logger = logging.getLogger("accounts.api_io")
API_IO_ENABLED = os.getenv("LOG_API_IO_ENABLED", "true").lower() in (
    "1",
    "true",
    "yes",
    "y",
)


def _api_io_max_body_len() -> int | None:
    """
    None = log full body/headers string. Set LOG_API_IO_MAX_BODY_LEN=1024 to restore old truncation.
    """
    raw = os.getenv("LOG_API_IO_MAX_BODY_LEN")
    if raw is None:
        return None
    s = raw.strip().lower()
    if s in ("", "0", "full", "none", "unlimited", "off", "false", "no"):
        return None
    try:
        n = int(s)
        return None if n <= 0 else n
    except ValueError:
        return None


_LOG_IO_MAX_BODY_LEN: int | None = _api_io_max_body_len()


def _short_repr(obj, max_len: int | None = None) -> str:
    """
    将请求/响应头和报文压缩为单行字符串；默认完整输出，可通过 LOG_API_IO_MAX_BODY_LEN 限制长度。
    """
    limit = max_len if max_len is not None else _LOG_IO_MAX_BODY_LEN
    try:
        if isinstance(obj, (dict, list)):
            text = json.dumps(obj, ensure_ascii=False)
        else:
            text = str(obj)
    except Exception:
        text = repr(obj)
    if limit is not None and len(text) > limit:
        return text[: limit - 20] + "...(truncated)"
    return text


def _headers_for_log(headers: dict | None, *, redact_sensitive: bool = True) -> dict:
    if not headers:
        return {}
    result = {str(k): str(v) for k, v in headers.items()}
    if redact_sensitive:
        for key in list(result):
            if key.lower() in {
                "authorization",
                "proxy-authorization",
                "cookie",
                "set-cookie",
                "etag",
                "if-none-match",
                "if-match",
                "if-range",
                "idempotency-key",
                "x-api-key",
                "x-interaction-claim",
                "x-download-ref",
                "x-csrftoken",
                "x-device-token",
                "x-push-token",
                "referer",
                "location",
            }:
                result[key] = "<redacted>"
    return result


def _log_level_by_status(status_code: int):
    if status_code >= 500:
        return logging.ERROR
    if status_code >= 400:
        return logging.WARNING
    return logging.INFO


def _safe_decode_bytes(raw: bytes | None) -> str:
    if not raw:
        return ""
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError:
        return f"<binary:{len(raw)} bytes>"


def _body_for_log(raw: bytes | None, content_type: str | None = None):
    text = _safe_decode_bytes(raw)
    if not text:
        return ""

    content_type = (content_type or "").lower()
    if "application/json" in content_type:
        try:
            return json.loads(text)
        except Exception:
            return text
    return text


def _redact_chat_ai_body(value):
    """Keep AI request shape observable without logging user/medical content."""
    sensitive_keys = {
        "content",
        "prompt",
        "full_prompt",
        "request_snapshot",
        "attachments",
        "references",
        "arguments",
        "free_text",
        "answers",
        "response",
        "claim_token",
        "healthkit_raw_samples",
        "ticket",
        "access_token",
        "refresh",
        "access",
        "refresh_token",
    }
    if isinstance(value, dict):
        redacted = {}
        for key, child in value.items():
            if str(key).lower() in sensitive_keys:
                if isinstance(child, (list, dict)):
                    redacted[key] = (
                        {"count": len(child)}
                        if isinstance(child, list)
                        else "<redacted>"
                    )
                else:
                    redacted[key] = "<redacted>"
            else:
                redacted[key] = _redact_chat_ai_body(child)
        return redacted
    if isinstance(value, list):
        return [_redact_chat_ai_body(child) for child in value]
    return value


def _is_sensitive_auth_path(path: str) -> bool:
    return path.startswith(("/api/auth/", "/api/v1/auth/", "/api/admin/v1/auth/"))


def _redact_sensitive_auth_body(value):
    """Keep authentication request shape while removing reusable credentials."""
    sensitive_keys = {
        "authorization",
        "authorization_code",
        "code_verifier", "device_secret", "authorizationcode", "codeverifier", "devicesecret",
        "code",
        "cookie",
        "id_token",
        "identity_token",
        "nonce",
        "password",
        "refresh",
        "access",
        "refresh_token",
        "access_token",
        "token",
    }
    if isinstance(value, dict):
        redacted = {}
        for key, child in value.items():
            if str(key).lower() in sensitive_keys:
                redacted[key] = "<redacted>"
            else:
                redacted[key] = _redact_sensitive_auth_body(child)
        return redacted
    if isinstance(value, list):
        return [_redact_sensitive_auth_body(child) for child in value]
    return value


class RequestLoggingMiddleware:
    """Log the final status after authentication, response rendering and cache handling."""

    def __init__(self, get_response):
        self.get_response = get_response

    def __call__(self, request):
        start = time.perf_counter()
        path = request.path_info.rstrip("/") + "/"
        grouped = next(
            (
                prefix
                for prefix in (
                    "/api/v1/notifications/",
                    "/api/admin/v1/notification-center/",
                    "/api/v1/device/register/",
                )
                if path.startswith(prefix)
            ),
            None,
        )
        health = path == "/health/"
        raw_map_window = path == "/api/v1/hiking/map-window/" and request.method == "GET"
        log_path = grouped or request.path
        if raw_map_window:
            log_path = request.get_full_path()
        io_enabled = (
            API_IO_ENABLED and not health and io_logger.isEnabledFor(logging.INFO)
        )
        detailed = io_enabled and not grouped
        base = {
            "path": log_path,
            "method": request.method,
            "client_ip": request.META.get("HTTP_X_FORWARDED_FOR")
            or request.META.get("REMOTE_ADDR", ""),
            "user_agent": request.META.get("HTTP_USER_AGENT", ""),
        }
        if detailed:
            omit = _is_sensitive_auth_path(path) or path.startswith(
                (
                    "/api/v1/otp/",
                    "/api/otp/",
                    "/api/v1/accounts/",
                    "/api/v1/deactivation/",
                    "/api/v1/hiking/",
                    "/api/v1/oss/",
                    "/api/v1/files/",
                    "/api/admin/",
                    "/admin/",
                )
            )
            if raw_map_window:
                omit = False
            ai = path.startswith("/api/v1/ai/chat/")
            if raw_map_window:
                headers = dict(request.headers)
                body = _safe_decode_bytes(request.body)
            else:
                headers = {} if omit else _headers_for_log(dict(request.headers))
                body = (
                    "<redacted>"
                    if omit
                    else _body_for_log(request.body, request.content_type)
                )
            if ai:
                body = _redact_chat_ai_body(body)
            io_logger.info(
                "HTTP 请求进入: %s %s headers=%s body=%s",
                request.method,
                log_path,
                json.dumps(headers, ensure_ascii=False) if raw_map_window else _short_repr(headers),
                body if raw_map_window else _short_repr(body),
                extra={
                    **base,
                    "content_type": request.content_type or "",
                    "request_headers": headers,
                    "request_body": body,
                },
            )
        try:
            response = self.get_response(request)
        except Exception:
            logger.exception(
                "HTTP 请求处理异常: %s %s status=500",
                request.method,
                log_path,
                extra={
                    **base,
                    "status_code": 500,
                    "duration_ms": int((time.perf_counter() - start) * 1000),
                },
            )
            raise

        duration = int((time.perf_counter() - start) * 1000)
        status = response.status_code
        threshold = settings.LOG_SLOW_REQUEST_MS
        slow = threshold > 0 and duration >= threshold
        if health and status == 200 and not slow and not settings.LOG_HEALTH_REQUESTS:
            return response

        user = getattr(request, "user", None)
        user_id = (
            getattr(user, "id", None)
            if getattr(user, "is_authenticated", False)
            else None
        )
        streaming = getattr(response, "streaming", False)
        # Avoid joining a potentially large response just to count its bytes.
        size = None
        if not streaming:
            length = response.headers.get("Content-Length")
            if (
                length
                and str(length).isascii()
                and str(length).isdigit()
                and len(str(length)) <= 20
            ):
                size = int(length)
            else:
                size = len(getattr(response, "content", b"") or b"")
        match = getattr(request, "resolver_match", None)
        extra = {
            **base,
            "status_code": status,
            "duration_ms": duration,
            "response_bytes": size,
            "user_id": user_id,
            "slow": slow,
            "streaming": streaming,
            "route": getattr(match, "route", None),
        }
        level = _log_level_by_status(status)
        logger.log(
            max(level, logging.WARNING) if slow else level,
            "HTTP 请求摘要: %s %s status=%s duration_ms=%s bytes=%s%s",
            request.method,
            log_path,
            status,
            duration,
            size if size is not None else "-",
            " slow=true" if slow else "",
            extra=extra,
        )
        if io_enabled and grouped:
            io_logger.info(
                "notification.api method=%s status=%s",
                request.method,
                status,
                extra=extra,
            )
        elif detailed:
            if raw_map_window:
                out_headers = dict(response.headers)
            else:
                out_headers = {} if omit else _headers_for_log(dict(response.headers))
            out_body = ""
            if not streaming:
                if raw_map_window:
                    out_body = _safe_decode_bytes(response.content)
                else:
                    out_body = (
                        "<redacted>"
                        if omit
                        else _body_for_log(
                            response.content, out_headers.get("Content-Type", "")
                        )
                    )
                if ai:
                    out_body = _redact_chat_ai_body(out_body)
            details = {
                **extra,
                "response_headers": out_headers,
                "response_body": out_body,
            }
            suffix = ""
            if status >= 400:
                details["request_body"] = body
                suffix = f" request_body={_short_repr(body)}"
            io_logger.log(
                level,
                "HTTP 响应摘要: %s %s status=%s duration_ms=%s bytes=%s headers=%s body=%s%s",
                request.method,
                log_path,
                status,
                duration,
                size,
                json.dumps(out_headers, ensure_ascii=False) if raw_map_window else _short_repr(out_headers),
                out_body if raw_map_window else _short_repr(out_body),
                suffix,
                extra=details,
            )
        return response
