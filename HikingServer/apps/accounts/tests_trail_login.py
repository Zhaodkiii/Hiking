import re
import time
from unittest.mock import patch

import httpx
import jwt
from cryptography.hazmat.primitives.asymmetric import rsa
from django.conf import settings
from django.core import mail
from rest_framework.test import APITestCase

from accounts.models import EmailOTP, SocialIdentity
from notification_center.models import NotificationOutbox
from notification_center.services import NotificationCenterService


class TrailLoginTests(APITestCase):
    device = {"bundle_id": "cn.zhaodk.DreamHua", "device_id": "trail-ios-test"}

    def post(self, path, **data):
        return self.client.post("/api/v1/" + path + "/", {**self.device, **data}, format="json")

    def test_email_delivery_login_and_replay(self):
        email = "hiker@example.com"
        sent = self.post("otp/email/request", email=email)
        self.assertEqual(sent.status_code, 200, sent.data.get("msg"))
        otp_id = sent.data["data"]["otp_id"]
        event = NotificationOutbox.objects.get(event_type="notification.email_otp.dispatch")
        NotificationCenterService.execute_email_otp_intent(**event.payload)
        self.assertEqual(len(mail.outbox), 1)
        code = re.search(r"\b\d{6}\b", mail.outbox[0].body).group()
        args = dict(email=email, otp_id=otp_id, code=code)
        self.assertNotEqual(self.post("otp/email/verify", device_id="another", **args).status_code, 200)
        wrong = str((int(code)+1) % 1000000).zfill(6)
        self.assertNotEqual(self.post("otp/email/verify", **{**args,"code":wrong}).status_code, 200)
        self.assertEqual(EmailOTP.objects.get(otp_id=otp_id).attempts, 1)
        response = self.post("otp/email/verify", **args)
        self.assertEqual(response.status_code, 200, response.data.get("msg"))
        self.assertTrue(response.data["data"]["access_token"])
        for key_name in ("user_id", "access_token", "refresh_token", "expires_in", "token_type"):
            self.assertTrue(response.data["data"].get(key_name), key_name)
        self.assertEqual(response.data["data"]["sign_in_method"], "email")
        self.assertNotEqual(self.post("otp/email/verify", **args).status_code, 200)

    def test_email_cooldown_and_scene_isolation(self):
        email = "other@example.org"
        sent = self.post("otp/email/request", email=email, scene="identity_bind")
        self.assertEqual(sent.status_code, 200)
        event = NotificationOutbox.objects.get(event_type="notification.email_otp.dispatch")
        NotificationCenterService.execute_email_otp_intent(**event.payload)
        code = re.search(r"\b\d{6}\b", mail.outbox[0].body).group()
        self.assertNotEqual(self.post("otp/email/request", email=email, device_id="other-device").status_code, 200)
        response = self.post("otp/email/verify", email=email, otp_id=sent.data["data"]["otp_id"], code=code)
        self.assertNotEqual(response.status_code, 200)
        self.assertFalse(SocialIdentity.objects.filter(provider_uid=email).exists())

    @patch("accounts.auth.google._keys.get_signing_key_from_jwt")
    @patch("accounts.auth.google.httpx.post")
    def test_google(self, post, jwk):
        key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        jwk.return_value.key = key.public_key()
        params = dict(authorization_code="test-code", code_verifier="x"*43, nonce="n"*43)
        claims = dict(sub="test-google-user", aud=settings.GOOGLE_IOS_CLIENT_ID, nonce=params["nonce"],
                      exp=int(time.time())+300, iat=int(time.time()), iss="https://accounts.google.com")
        def login(**override):
            token = jwt.encode({**claims, **override}, key, algorithm="RS256")
            post.return_value = httpx.Response(200, request=httpx.Request("POST", "https://example.org"),
                                               json={"id_token":token})
            return self.post("auth/google/login", **params)
        for invalid in [dict(aud="other"),dict(iss="other"),dict(nonce="other"),dict(exp=1),dict(azp="other")]:
            self.assertEqual(login(**invalid).status_code, 401)
        self.assertFalse(SocialIdentity.objects.filter(provider="google").exists())
        params["device_secret"] = "local-secret-without-a-guest-account"
        first = login()
        self.assertEqual(first.status_code, 200, first.data.get("msg"))
        for key_name in ("user_id", "access_token", "refresh_token", "expires_in", "token_type"):
            self.assertTrue(first.data["data"].get(key_name), key_name)
        self.assertEqual(first.data["data"]["sign_in_method"], "google")
        self.assertTrue(first.data["data"]["refresh_token"])
        self.assertEqual(login().data["data"]["user_id"], first.data["data"]["user_id"])
