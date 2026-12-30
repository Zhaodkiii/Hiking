"""No credentials or external sends are used in these transport tests."""
from time import time
from unittest.mock import patch
from uuid import uuid4

import httpx
from django.conf import settings
from django.test import SimpleTestCase, override_settings

from .fcm import FCMProvider


@override_settings(FCM_PROJECT_ID="hiking-qa", PUSH_EXTERNAL_ENABLED=True)
class AndroidPush(SimpleTestCase):
    def setUp(self):
        self.args = dict(
            environment=settings.PUSH_ENVIRONMENT, topic=settings.APNS_TOPIC,
            priority=10, device_token="test-only", expiration=int(time()) + 300,
            payload={"event_ref": str(uuid4()), "binding_rev": "15",
                     "route_ref": "private", "aps": {"alert": {"title": "Hiking", "body": "Notice"}}},
        )

    @patch("push_core.fcm.httpx.post")
    @patch.object(FCMProvider, "_authorization", return_value="Bearer test")
    def test_transport(self, auth, post):
        post.return_value = httpx.Response(200)
        self.assertEqual(FCMProvider.send(**self.args).code, 200)
        packet = post.call_args.kwargs["json"]["message"]
        self.assertNotIn("notification", packet)
        self.assertNotIn("route_ref", packet["data"])
        self.assertEqual(packet["data"]["binding_rev"], "15")
        self.assertTrue(all(isinstance(v, str) for v in packet["data"].values()))
        post.return_value = httpx.Response(404, json={"error": {"details": [{
            "@type": "type.googleapis.com/google.firebase.fcm.v1.FcmError", "errorCode": "UNREGISTERED"
        }]}})
        self.assertEqual(FCMProvider.send(**self.args).reason, "Unregistered")
        post.return_value = httpx.Response(429)
        self.assertEqual(FCMProvider.send(**self.args).reason, "TooManyRequests")
        post.side_effect = httpx.ReadTimeout("timeout")
        self.assertEqual(FCMProvider.send(**self.args).reason, "ResponseUnknown")

    @patch.object(FCMProvider, "_authorization")
    def test_wrong_environment_or_disabled(self, auth):
        with override_settings(PUSH_EXTERNAL_ENABLED=False):
            self.assertEqual(FCMProvider.send(**self.args).code, 403)
        self.args["environment"] = "invalid"
        self.assertEqual(FCMProvider.send(**self.args).code, 403)
        auth.assert_not_called()
