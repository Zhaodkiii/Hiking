"""Only the outbound provider is mocked. Both clients use actual device JWTs."""

from datetime import timedelta
from unittest.mock import patch
from uuid import uuid4

from django.conf import settings
from django.contrib.auth import get_user_model
from django.core.cache import caches
from django.core.cache.backends.locmem import LocMemCache
from django.test import TestCase, override_settings
from django.utils.timezone import now
from rest_framework.test import APIClient

from accounts.infrastructure.apns_provider import APNsProvider, Result
from accounts.services.device_session_service import DeviceSessionService
from hiking_plans.extras_models import PlanNotification
from hiking_plans.models import Plan
from map_chat.inbox_sync import plan_service
from map_chat.models import Inbox, Message, Room
from map_chat.relationships import lock_pair
from push_core.models import Delivery, Notice
from push_core.sources import plan_event
from push_core.tasks import pump_chat


@override_settings(APNS_TOPIC="test.pipeline", PUSH_EXTERNAL_ENABLED=True)
class Pipeline(TestCase):
    base = "/api/v1/notifications/"

    def setUp(self):
        self.assertIsInstance(caches["map_chat"], LocMemCache)
        caches["map_chat"].clear()
        self.a, self.b = [
            get_user_model().objects.create_user(username=f"pipeline-{n}")
            for n in (1, 2)
        ]
        self.sender = self.login(self.a, str(uuid4()))
        self.installation = str(uuid4()).upper()
        self.recipient = self.login(self.b, self.installation)
        self.provider = patch.object(APNsProvider, "send", return_value=Result(200))
        self.send = self.provider.start()
        self.addCleanup(self.provider.stop)

    def login(self, user, installation):
        auth = DeviceSessionService.activate_and_issue_tokens(
            user=user, bundle_id=settings.APNS_TOPIC, device_id=installation
        )
        client = APIClient()
        client.credentials(HTTP_AUTHORIZATION="Bearer " + auth["access_token"])
        return client

    def call(self, path, body=None, method="post", status=200, key=None):
        response = getattr(self.recipient, method)(
            self.base + path,
            body,
            format="json",
            HTTP_IDEMPOTENCY_KEY=str(key or uuid4()),
        )
        self.assertEqual(response.status_code, status, response.data)
        return response.data["data"] if status == 200 else response.data["error"]

    def test_live_paths_and_only_mock_apns(self):
        reg = self.call(
            "endpoints/current/",
            {
                "installation_id": self.installation,
                "token_hex": "AE" * 32,
                "environment": "sandbox",
                "topic": settings.APNS_TOPIC,
                "client_build": "100",
                "registration_rev": "1",
                "permission": "authorized",
                "capabilities": {
                    "sound": "enabled",
                    "alert": "enabled",
                    "badge": "enabled",
                },
            },
            "put",
        )
        pair = lock_pair(self.a, self.b)
        pair.dialogue_opened_at = now()
        pair.save()
        room = Room.objects.create(
            pair=pair, type="direct", state="open", timezone="Asia/Shanghai"
        )
        path = f"/api/v1/hiking/map-chat/rooms/{room.uuid}/messages/"

        def post():
            key = str(uuid4())
            response = self.sender.post(
                path,
                {"kind": "text", "client_message_id": key, "body": "secret body"},
                format="json",
                HTTP_IDEMPOTENCY_KEY=key,
            )
            self.assertEqual(response.status_code, 201, response.data)
            return response.data["data"]["message_id"]

        first = post()
        Delivery.objects.filter(status="waiting").update(
            next_at=now() - timedelta(seconds=1)
        )
        pump_chat()
        self.send.assert_called_once()
        packet = self.send.call_args.kwargs["payload"]
        self.assertNotIn("secret body", str(packet))
        self.assertEqual(packet["binding_rev"], reg["binding_rev"])
        self.assertEqual(packet["aps"]["category"], "HK_CHAT")
        self.assertEqual(packet["aps"]["badge"], 1)
        post()
        link = self.call(
            "resolve/",
            {
                "route_ref": packet["route_ref"],
                "intent": "open",
                "installation_id": self.installation,
            },
        )
        self.assertEqual(link["anchor"]["message_ref"], first)
        self.assertEqual(link["target"]["id"], str(room.uuid))
        self.assertEqual(self.call("counters/", method="get")["chat_main"], 2)
        self.call("actions/", {"action": "read", "action_ref": packet["action_ref"]})
        self.assertEqual(Inbox.objects.get(user=self.b, room=room).last_read_seq, 1)
        self.assertEqual(self.call("counters/", method="get")["chat_main"], 1)
        cmd = str(uuid4())
        reply = {
            "action": "reply",
            "action_ref": packet["action_ref"],
            "client_message_id": cmd,
            "text": "answer",
        }
        result = self.call("actions/", reply, key=cmd)
        replay = self.call("actions/", reply, key=cmd)
        self.assertEqual(result["operation_id"], replay["operation_id"])
        self.assertEqual(
            Message.objects.filter(room=room, author__user=self.b).count(), 1
        )
        self.assertEqual(self.call("counters/", method="get")["chat_main"], 1)
        self.assertEqual(
            self.call(
                "events/",
                {
                    "items": [
                        {
                            "kind": "opened",
                            "at": now().isoformat(),
                            "ref": packet["event_ref"],
                            "event_id": str(uuid4()),
                        }
                    ]
                },
            )["accepted_count"],
            1,
        )
        self.assertEqual(
            self.call("actions/", dict(reply, text="again"), status=409, key=cmd)[
                "code"
            ],
            "KEY_REUSED",
        )

    def test_hidden_plan_across_legacy_entry_and_center(self):
        plan = Plan.objects.create(
            client_uuid=uuid4(), organizer=self.b, lifecycle="cancelled"
        )
        row = PlanNotification.objects.create(
            recipient=self.b, plan=plan, kind="cancelled", plan_revision=1
        )
        plan_event(plan, row)
        notice = Notice.objects.get()
        self.assertEqual(plan_service(self.b)["unread"], 1)
        path = f"items/{notice.id}/visibility/"
        undo = self.call(path, {"revision": "1", "hidden": True})
        self.assertIsNone(plan_service(self.b))
        self.assertEqual(self.call("counters/", method="get")["service_unread"], 0)
        result = self.recipient.get("/api/v1/hiking/me/plan-notifications/")
        self.assertEqual(result.status_code, 200, result.data)
        self.assertFalse(result.data["data"]["items"])
        self.call(
            path,
            {
                "revision": undo["revision"],
                "hidden": False,
                "undo_ref": undo["undo_ref"],
            },
        )
        self.assertEqual(plan_service(self.b)["unread"], 1)
        row.refresh_from_db()
        self.assertIsNone(row.read_at)
