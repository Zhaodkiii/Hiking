import base64
import hashlib
import json
import re
import secrets
import tempfile
import time
from pathlib import Path
from typing import ClassVar
from unittest.mock import patch

import jwt
from cryptography.hazmat.primitives.asymmetric import rsa
from django.conf import settings
from django.core import mail
from notification_center.models import NotificationOutbox
from notification_center.services import NotificationCenterService
from rest_framework.test import APITestCase

from accounts.models import EmailOTP, SocialIdentity


class TrailLoginTests(APITestCase):
    device: ClassVar = {
        "bundle_id": "cn.zhaodk.DreamHua",
        "device_id": "trail-ios-test",
    }

    def post(self, path, **data):
        if path == "auth/google/login":
            data.setdefault("code_verifier", self.verifier)
        return self.client.post(
            "/api/v1/" + path + "/", {**self.device, **data}, format="json"
        )

    def setUp(self):
        super().setUp()
        # The in-memory mail backend needs no DNS. A slow hostname lookup when
        # generating Message-ID can otherwise outlast the entire OTP cooldown.
        self.enterContext(patch("django.core.mail.utils.DNS_NAME", "localhost"))
        self.enterContext(patch("django.core.mail.message.DNS_NAME", "localhost"))

    def test_email_delivery_login_and_replay(self):
        email = "hiker@example.com"
        sent = self.post("otp/email/request", email=email)
        self.assertEqual(sent.status_code, 200, sent.data.get("msg"))
        otp_id = sent.data["data"]["otp_id"]
        event = NotificationOutbox.objects.get(
            event_type="notification.email_otp.dispatch"
        )
        NotificationCenterService.execute_email_otp_intent(**event.payload)
        self.assertEqual(len(mail.outbox), 1)
        code = re.search(r"\b\d{6}\b", mail.outbox[0].body).group()
        args = {"email": email, "otp_id": otp_id, "code": code}
        self.assertNotEqual(
            self.post("otp/email/verify", device_id="another", **args).status_code, 200
        )
        wrong = str((int(code) + 1) % 1000000).zfill(6)
        self.assertNotEqual(
            self.post("otp/email/verify", **{**args, "code": wrong}).status_code, 200
        )
        self.assertEqual(EmailOTP.objects.get(otp_id=otp_id).attempts, 1)
        response = self.post("otp/email/verify", **args)
        self.assertEqual(response.status_code, 200, response.data.get("msg"))
        self.assertTrue(response.data["data"]["access_token"])
        for key_name in (
            "user_id",
            "access_token",
            "refresh_token",
            "expires_in",
            "token_type",
        ):
            self.assertTrue(response.data["data"].get(key_name), key_name)
        self.assertEqual(response.data["data"]["sign_in_method"], "email")
        self.assertNotEqual(self.post("otp/email/verify", **args).status_code, 200)

    def test_email_cooldown_and_scene_isolation(self):
        email = "other@example.org"
        sent = self.post("otp/email/request", email=email, scene="identity_bind")
        self.assertEqual(sent.status_code, 200)
        event = NotificationOutbox.objects.get(
            event_type="notification.email_otp.dispatch"
        )
        NotificationCenterService.execute_email_otp_intent(**event.payload)
        code = re.search(r"\b\d{6}\b", mail.outbox[0].body).group()
        self.assertEqual(
            self.post(
                "otp/email/request", email=email, device_id="other-device"
            ).status_code,
            429,
        )
        response = self.post(
            "otp/email/verify",
            email=email,
            otp_id=sent.data["data"]["otp_id"],
            code=code,
        )
        self.assertNotEqual(response.status_code, 200)
        self.assertFalse(SocialIdentity.objects.filter(provider_uid=email).exists())

    def test_android_audience_is_separate_and_bound_to_presenter(self):
        self.configure_keys()
        nonce = self.challenge()
        valid = self.token(nonce, aud="android-web", azp="android-signed")
        with self.settings(GOOGLE_ANDROID_WEB_CLIENT_ID="", GOOGLE_ANDROID_CLIENT_IDS=set()):
            self.assertEqual(self.post("auth/google/login", platform="android", id_token=valid).status_code, 403)
        with self.settings(GOOGLE_ANDROID_WEB_CLIENT_ID="android-web", GOOGLE_ANDROID_CLIENT_IDS={"android-signed"}):
            self.assertEqual(self.post("auth/google/login", id_token=valid).status_code, 401)
            for token in (self.token(nonce), self.token(nonce, aud="android-web", azp="unlisted")):
                self.assertEqual(self.post("auth/google/login", platform="android", id_token=token).status_code, 401)
            self.assertEqual(self.post("auth/google/login", platform="android", id_token=valid).status_code, 200)
            self.assertEqual(self.post("auth/google/login", platform="android", id_token=valid).status_code, 401)

    def configure_keys(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        path = Path(directory.name) / "jwks.json"
        self.enterContext(self.settings(GOOGLE_JWKS_FILE=str(path)))
        self.key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        jwk = json.loads(jwt.algorithms.RSAAlgorithm.to_jwk(self.key.public_key()))
        jwk.update(kid="test", alg="RS256", use="sig")
        now = int(time.time())
        self.document = {"keys": [jwk], "fetched_at": now, "expires_at": now + 3600}
        path.write_text(json.dumps(self.document))
        return path

    def challenge(self):
        self.verifier = base64.b64encode(secrets.token_bytes(32)).decode()
        binding = f"cn.zhaodk.DreamHua:trail-ios-test:{self.verifier}"
        return base64.b64encode(hashlib.sha256(binding.encode()).digest()).decode()

    def token(self, nonce, kid="test", **override):
        claims = {
            "sub": "test-google-user",
            "aud": settings.GOOGLE_IOS_CLIENT_ID,
            "nonce": nonce,
            "exp": int(time.time()) + 300,
            "iat": int(time.time()),
            "iss": "https://accounts.google.com",
        }
        return jwt.encode(
            {**claims, **override}, self.key, algorithm="RS256", headers={"kid": kid}
        )

    @patch(
        "socket.create_connection",
        side_effect=AssertionError("Login must work offline"),
    )
    def test_google(self, _connection):
        self.configure_keys()
        nonce = self.challenge()
        for invalid in [
            {"aud": "other"},
            {"iss": "other"},
            {"exp": 1},
            {"azp": "other"},
            {"iat": 9999999999},
            {"iat": int(time.time()) - 301},
        ]:
            self.assertEqual(
                self.post(
                    "auth/google/login", id_token=self.token(nonce, **invalid)
                ).status_code,
                401,
            )
        token = self.token(nonce)
        self.assertEqual(
            self.post("auth/google/login", id_token=self.token("n" * 43)).status_code,
            401,
        )
        self.assertEqual(
            self.post(
                "auth/google/login", id_token=token, device_id="other-device"
            ).status_code,
            401,
        )
        self.assertEqual(
            self.post(
                "auth/google/login", id_token=token, bundle_id="other"
            ).status_code,
            403,
        )
        self.assertFalse(SocialIdentity.objects.filter(provider="google").exists())
        first = self.post(
            "auth/google/login",
            id_token=token,
            device_secret="local-secret-without-a-guest-account",
        )
        self.assertEqual(first.status_code, 200, first.data.get("msg"))
        for key_name in (
            "user_id",
            "access_token",
            "refresh_token",
            "expires_in",
            "token_type",
        ):
            self.assertTrue(first.data["data"].get(key_name), key_name)
        self.assertEqual(first.data["data"]["sign_in_method"], "google")
        self.assertEqual(
            self.post("auth/google/login", id_token=token).status_code, 401
        )
        again = self.post("auth/google/login", id_token=self.token(self.challenge()))
        self.assertEqual(again.data["data"]["user_id"], first.data["data"]["user_id"])

    def test_key_rotation_and_unavailable(self):
        path = self.configure_keys()
        nonce = self.challenge()
        token = self.token(nonce, kid="next")
        self.assertEqual(
            self.post("auth/google/login", id_token=token).status_code, 503
        )
        self.document["keys"][0]["kid"] = "next"
        path.write_text(json.dumps(self.document))
        self.assertEqual(
            self.post("auth/google/login", id_token=token).status_code, 200
        )
        for content in (
            "broken",
            json.dumps({**self.document, "expires_at": 1}),
            '{"keys":[]}',
        ):
            path.write_text(content)
            self.assertEqual(
                self.post("auth/google/login", id_token=token).status_code, 503
            )
        path.unlink()
        self.assertEqual(
            self.post("auth/google/login", id_token=token).status_code, 503
        )

    def test_no_client_supplied_keys_or_legacy_codes(self):
        self.configure_keys()
        nonce = self.challenge()
        self.key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        result = self.post(
            "auth/google/login",
            id_token=self.token(nonce),
            jwk=jwt.algorithms.RSAAlgorithm.to_jwk(self.key.public_key()),
        )
        self.assertEqual(result.status_code, 401)
        self.assertEqual(
            self.post("auth/google/login", authorization_code="old").status_code, 400
        )

    def test_sync_cache_policy(self):
        import httpx

        from scripts.sync_google_keys import snapshot

        self.configure_keys()
        now = 1780000000
        from email.utils import formatdate

        def response(policy):
            return httpx.Response(
                200,
                request=httpx.Request("GET", "https://example.org"),
                headers={
                    "Date": formatdate(now - 40, usegmt=True),
                    "Age": "60",
                    "Cache-Control": policy,
                },
                json=self.document,
            )

        self.assertEqual(
            snapshot(response("public, max-age=120"), now)["expires_at"], now + 60
        )
        for policy in [
            "no-store",
            "max-age=0",
            "max-age=30",
            "private",
            "no-cache, max-age=500",
        ]:
            with self.assertRaises(ValueError):
                snapshot(response(policy), now)
