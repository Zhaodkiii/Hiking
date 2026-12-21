import unittest
from types import SimpleNamespace
from unittest.mock import patch

from common.middleware import request_logging_middleware as middleware

from common.middleware.request_logging_middleware import _headers_for_log, _redact_sensitive_auth_body


class RequestLoggingSensitiveAuthTests(unittest.TestCase):
    @patch.object(middleware, "API_IO_ENABLED", True)
    def test_phone_login_never_logs_request_or_response_secrets(self):
        for endpoint, status in (("request", 200), ("verify", 200), ("verify", 400)):
            path = f"/api/v1/otp/phone/{endpoint}/"
            request = SimpleNamespace(path=path, path_info=path, method="POST", META={},
                                      content_type="application/json", headers={"Cookie": "secret-cookie"},
                                      body=b'{"code":"secret-code","phone_number":"secret-number"}')
            response = SimpleNamespace(status_code=status, streaming=False,
                                       headers={"Content-Type": "application/json", "Set-Cookie": "secret-cookie"},
                                       content=b'{"data":{"access_token":"secret-token"}}')
            with patch.object(middleware, "io_logger") as logs, patch.object(middleware, "logger"):
                result = middleware.RequestLoggingMiddleware(lambda _: response)(request)
            self.assertIs(result, response)
            self.assertNotIn("secret-", repr(logs.mock_calls))
            self.assertEqual(logs.info.call_args.kwargs["extra"]["request_body"], "<redacted>")
            summary = logs.log.call_args.kwargs["extra"]
            self.assertEqual(summary["response_body"], "<redacted>")
            self.assertEqual(summary["status_code"], status)
            self.assertEqual(summary["response_bytes"], len(response.content))

    def test_auth_body_redacts_apple_credentials_recursively(self):
        body = {
            "identity_token": "apple-id-token",
            "authorization_code": "one-time-code",
            "nonce": "raw-nonce",
            "nested": {"refresh_token": "refresh-token"},
            "service_id": "cn.Zhaodk.Health.web",
        }

        redacted = _redact_sensitive_auth_body(body)

        self.assertEqual(redacted["identity_token"], "<redacted>")
        self.assertEqual(redacted["authorization_code"], "<redacted>")
        self.assertEqual(redacted["nonce"], "<redacted>")
        self.assertEqual(redacted["nested"]["refresh_token"], "<redacted>")
        self.assertEqual(redacted["service_id"], body["service_id"])

    def test_token_aliases_are_redacted(self):
        values = _redact_sensitive_auth_body({"refresh": "one", "access": "two"})
        self.assertEqual(values, {"refresh": "<redacted>", "access": "<redacted>"})

    def test_auth_headers_redact_cookie_and_authorization(self):
        redacted = _headers_for_log(
            {"Cookie": "session=secret", "Authorization": "Bearer secret", "Content-Type": "application/json"},
            redact_sensitive=True,
        )

        self.assertEqual(redacted["Cookie"], "<redacted>")
        self.assertEqual(redacted["Authorization"], "<redacted>")
        self.assertEqual(redacted["Content-Type"], "application/json")


if __name__ == "__main__":
    unittest.main()
