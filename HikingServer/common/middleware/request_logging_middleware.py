import logging
import time
import json
import os


logger = logging.getLogger("accounts.request")
io_logger = logging.getLogger("accounts.api_io")
API_IO_ENABLED = os.getenv("LOG_API_IO_ENABLED", "true").lower() in ("1", "true", "yes", "y")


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
                "authorization", "proxy-authorization", "cookie", "set-cookie",
                "etag", "if-none-match", "if-match", "if-range", "idempotency-key", "x-api-key", "x-interaction-claim", "x-download-ref",
                "x-csrftoken", "x-device-token", "x-push-token", "referer", "location",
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
                    redacted[key] = {"count": len(child)} if isinstance(child, list) else "<redacted>"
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
    """
    Emit one structured access log per request.
    """

    def __init__(self, get_response):
        self.get_response = get_response

    def __call__(self, request):
        start = time.perf_counter()
        request_io_logger = self._io_logger_for_path(request.path)
        # Include slashless redirects and malformed JSON/form submissions. Never
        # try to parse credentials out of these requests before deciding to omit.
        path = request.path_info.rstrip("/") + "/"
        is_chat_ai_path = path.startswith("/api/v1/ai/chat/")
        if path.startswith((
            "/api/v1/notifications/", "/api/admin/v1/notification-center/",
            "/api/v1/device/register/",
        )):
            response = self.get_response(request)
            if API_IO_ENABLED:
                request_io_logger.info(
                    "notification.api method=%s status=%s", request.method, response.status_code
                )
            return response

        # Identity, administration, uploads and conversation content can also
        # appear in error responses, nested values, or non-JSON requests.
        omit_payload = _is_sensitive_auth_path(path) or path.startswith((
            "/api/v1/otp/", "/api/otp/", "/api/v1/accounts/", "/api/v1/deactivation/",
            "/api/v1/hiking/", "/api/v1/oss/", "/api/v1/files/",
            "/api/admin/", "/admin/",
        ))
        request_headers = {} if omit_payload else _headers_for_log(dict(request.headers))
        request_body = "<redacted>" if omit_payload else _body_for_log(request.body, request.content_type)
        if is_chat_ai_path:
            request_body = _redact_chat_ai_body(request_body)
        user_id = None
        client_ip = request.META.get("HTTP_X_FORWARDED_FOR", request.META.get("REMOTE_ADDR", "")) or ""
        user_agent = request.META.get("HTTP_USER_AGENT", "") or ""
        user = getattr(request, "user", None)
        if user is not None and getattr(user, "is_authenticated", False):
            user_id = user.id

        if API_IO_ENABLED:
            request_io_logger.info(
                "HTTP 请求进入: %s %s headers=%s body=%s"
                % (
                    request.method,
                    request.path,
                    _short_repr(request_headers),
                    _short_repr(request_body),
                ),
                extra={
                    "path": request.path,
                    "method": request.method,
                    "user_id": user_id,
                    "client_ip": client_ip,
                    "user_agent": user_agent,
                    "content_type": request.content_type or "",
                    "request_headers": request_headers,
                    "request_body": request_body,
                },
            )
        try:
            response = self.get_response(request)
            status_code = response.status_code
        except Exception:
            status_code = 500
            duration_ms = int((time.perf_counter() - start) * 1000)
            logger.exception(
                "HTTP 请求处理异常: %s %s"
                % (
                    request.method,
                    request.path,
                ),
                extra={
                    "path": request.path,
                    "method": request.method,
                    "status_code": status_code,
                    "duration_ms": duration_ms,
                    "client_ip": client_ip,
                    "user_agent": user_agent,
                },
            )
            if API_IO_ENABLED:
                request_io_logger.exception(
                    "HTTP 响应发送异常: %s %s headers=%s body=%s"
                    % (
                        request.method,
                        request.path,
                        _short_repr(request_headers),
                        _short_repr(request_body),
                    ),
                    extra={
                        "path": request.path,
                        "method": request.method,
                        "status_code": status_code,
                        "duration_ms": duration_ms,
                        "user_id": user_id,
                        "client_ip": client_ip,
                        "user_agent": user_agent,
                        "request_headers": request_headers,
                        "request_body": request_body,
                    },
                )
            raise

        duration_ms = int((time.perf_counter() - start) * 1000)

        response_headers = {} if omit_payload else _headers_for_log(dict(response.headers))
        response_content_type = response_headers.get("Content-Type", "")
        response_body = ""
        response_bytes = 0
        if hasattr(response, "streaming") and not getattr(response, "streaming", False):
            response_content = getattr(response, "content", b"")
            response_body = "<redacted>" if omit_payload else _body_for_log(response_content, response_content_type)
            if is_chat_ai_path:
                response_body = _redact_chat_ai_body(response_body)
            response_bytes = len(response_content or b"")

        summary_level = _log_level_by_status(status_code)
        logger.log(
            summary_level,
            "HTTP 请求摘要: %s %s status=%s duration_ms=%s bytes=%s"
            % (
                request.method,
                request.path,
                status_code,
                duration_ms,
                response_bytes,
            ),
            extra={
                "path": request.path,
                "method": request.method,
                "status_code": status_code,
                "duration_ms": duration_ms,
                "user_id": user_id,
                "client_ip": client_ip,
                "user_agent": user_agent,
                "response_bytes": response_bytes,
            },
        )
        if API_IO_ENABLED:
            response_msg = (
                "HTTP 响应摘要: %s %s status=%s duration_ms=%s bytes=%s headers=%s body=%s"
                % (
                    request.method,
                    request.path,
                    status_code,
                    duration_ms,
                    response_bytes,
                    _short_repr(response_headers),
                    _short_repr(response_body),
                )
            )
            response_extra = {
                "path": request.path,
                "method": request.method,
                "status_code": status_code,
                "duration_ms": duration_ms,
                "user_id": user_id,
                "client_ip": client_ip,
                "user_agent": user_agent,
                "response_bytes": response_bytes,
                "response_headers": response_headers,
                "response_body": response_body,
            }
            if status_code >= 400:
                response_msg += " request_body=%s" % (_short_repr(request_body),)
                response_extra["request_body"] = request_body
            request_io_logger.log(summary_level, response_msg, extra=response_extra)
        return response

    @staticmethod
    def _io_logger_for_path(path: str):
        return io_logger
