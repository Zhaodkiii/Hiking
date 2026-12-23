"""HK-30 T01–T26. Isolated domain/API tests, never a claim of physical delivery.

JWTs and application logic are genuine. Transport is intercepted before any I/O;
chat and hiking fixture helpers use their normal service routes. Every test owns
its own database transaction and local cache.
"""

from datetime import datetime, timedelta
from hashlib import sha256
from io import BytesIO
from types import SimpleNamespace
from unittest.mock import patch
from uuid import uuid4
from zoneinfo import ZoneInfo

from django.conf import settings
from django.core.cache import caches
from django.core.cache.backends.locmem import LocMemCache
from django.db import transaction
from django.test import TestCase, override_settings
from django.utils.timezone import now
from PIL import Image
from rest_framework.test import APIClient

from accounts.infrastructure.apns_provider import APNsProvider, Result
from accounts.services.device_login_service import DeviceLoginService
from accounts.services.device_session_service import DeviceSessionService
from hiking_plans import test_outings, test_plans
from hiking_plans.models import OutingInvite, Participant, Plan
from hiking_routes.models import Destination, HikingProfile
from map_chat import test_relationships
from map_chat.core import author_for
from map_chat.models import Inbox, Media, Message, Room
from map_chat.relationships import lock_pair
from map_chat.tasks import process_media
from map_chat.test_chat import Base, public, text, uid
from push_admin import tests as admin
from push_core import dispatch, reminders
from push_core.events import emit
from push_core.models import Attempt, Delivery, Notice, ReminderJob
from push_core.tasks import expand_places, pump, pump_bulk, pump_chat

from .bridge import endpoints
from .models import Endpoint


class _Mobile:
    def isolate(self):
        for alias in ("map_chat",):
            self.assertIsInstance(caches[alias], LocMemCache)
            caches[alias].clear()
        provider = patch.object(APNsProvider, "send", return_value=Result(200))
        self.outgoing = provider.start()
        self.addCleanup(provider.stop)

    def session(self, user, installation=None):
        installation = installation or uid()
        auth = DeviceSessionService.activate_and_issue_tokens(
            user=user, bundle_id=settings.APNS_TOPIC, device_id=installation
        )
        mobile = APIClient()
        mobile.credentials(HTTP_AUTHORIZATION="Bearer " + auth["access_token"])
        mobile.install = installation
        mobile.test_token = uuid4().hex * 2
        return mobile

    def u(self, mobile, path, data=None, method="post", code=200, key=None):
        result = getattr(mobile, method)(
            "/api/v1/notifications/" + path,
            data,
            format="json",
            HTTP_IDEMPOTENCY_KEY=key or uid(),
        )
        self.assertEqual(result.status_code, code, result.content[:350])
        return result.data["error" if code >= 400 else "data"]

    def bind(self, mobile, rev=1, code=200, **kw):
        body = {
            "installation_id": mobile.install,
            "environment": "sandbox",
            "permission": "authorized",
            "topic": settings.APNS_TOPIC,
            "client_build": "test",
            "registration_rev": str(rev),
            "capabilities": {
                "alert": "enabled",
                "badge": "enabled",
                "sound": "enabled",
            },
            "token_hex": mobile.test_token,
        }
        return self.u(mobile, "endpoints/current/", dict(body, **kw), "put", code)

    def permission(self, mobile, rev, value, **caps):
        return self.u(
            mobile,
            "endpoints/current/permission/",
            {
                "permission": value,
                "registration_rev": str(rev),
                "observed_at": now().isoformat(),
                "capabilities": caps,
            },
            "patch",
        )

    def resolve(self, mobile, ref, code=200):
        return self.u(
            mobile,
            "resolve/",
            {"route_ref": ref, "installation_id": mobile.install, "intent": "open"},
            code=code,
        )

    def drain(self):
        expand_places()
        Delivery.objects.filter(status="waiting").update(
            next_at=now() - timedelta(seconds=1)
        )
        pump()
        pump_chat()
        pump_bulk()

    def security(self, user):
        return emit(
            "account.security",
            user_id=user.pk,
            key=uid(),
            source_type="service",
            source_id=uid(),
        )


@override_settings(
    PUSH_EXTERNAL_ENABLED=True, PUSH_ENVIRONMENT="sandbox", IM_TRAIL_TEAMS=True
)
class MobileJourney(_Mobile, Base, TestCase):
    def setUp(self):
        super().setUp()
        self.isolate()
        self.b_phone = self.session(self.b)

    def dm(self, unlocked=True):
        pair = lock_pair(self.a, self.b)
        if unlocked:
            pair.dialogue_opened_at = now()
            pair.save()
        room = Room.objects.create(
            type="direct", pair=pair, state="open", timezone="Asia/Shanghai"
        )
        return room, f"rooms/{room.uuid}/messages/"

    def team(self):
        team = self.live_plan()
        root = "plan-live/" + team["plan_id"] + "/"
        self.login(self.b)
        self.assertEqual(
            self.call("plan-live/join/", {"code": team["code"], "action": "apply"})[
                "status"
            ],
            "pending",
        )
        self.login(self.a)
        request = self.call(root)["requests"][0]
        self.call(root, {"action": "approve", "target_id": request["id"]})
        return root, team

    def test_t01_authorization_optional_for_membership(self):
        self.u(APIClient(), "diagnostics/", method="get", code=401)
        self.assertFalse(Endpoint.objects.exists())
        self.permission(self.b_phone, 1, "denied")
        root, _ = self.team()
        self.login(self.b)
        self.assertEqual(self.call(root)["role"], "member")
        self.drain()
        self.assertFalse(endpoints().exists())
        self.outgoing.assert_not_called()

    def test_t02_denied_then_alert_only(self):
        for revision in range(1, 4):
            self.assertFalse(
                self.permission(self.b_phone, revision, "denied")["refresh_required"]
            )
        self.assertEqual(Endpoint.objects.count(), 1)
        caps = {"alert": "enabled", "sound": "disabled", "badge": "disabled"}
        self.assertTrue(
            self.permission(self.b_phone, 4, "authorized", **caps)["refresh_required"]
        )
        self.bind(self.b_phone, 4, capabilities=caps)
        self.security(self.b)
        self.drain()
        self.outgoing.assert_called_once()
        aps = self.outgoing.call_args.kwargs["payload"]["aps"]
        self.assertIn("alert", aps)
        self.assertNotIn("sound", aps)
        self.assertNotIn("badge", aps)

    def test_t03_interleaved_callbacks_and_no_tokens_in_io_logs(self):
        p = self.b_phone
        with self.assertLogs("accounts.api_io", level="INFO") as log:
            self.permission(
                p, 1, "authorized", alert="enabled", sound="enabled", badge="enabled"
            )
            for rev in (1, 2, 4, 3, 5, 7, 6, 10, 8, 9):
                result = self.bind(p, rev, 409 if rev in (3, 6, 8, 9) else 200)
                if rev == 10:
                    handle = result["revoke_handle"]
            marker = uuid4().hex
            before = Endpoint.objects.get()
            response = p.post(
                "/api/v1/device/register/",
                {
                    "device_id": p.install,
                    "bundle_id": settings.APNS_TOPIC,
                    "push_token": marker,
                    "notifications_enabled": False,
                },
                format="json",
            )
            self.assertEqual(response.status_code, 200, response.content[:100])
        for secret in (p.test_token, marker, handle):
            self.assertNotIn(secret, str(log.output))
        ep = endpoints().get()
        self.assertEqual(
            (ep.registration_rev, ep.token_generation, ep.token_cipher),
            (10, 1, before.token_cipher),
        )

    def test_t04_late_unregistered_receipt_after_rotation(self):
        p = self.b_phone
        for rev in range(1, 9):
            p.test_token = uuid4().hex
            self.bind(p, rev)
        self.security(self.b)

        def rotate(**_):
            p.test_token = uuid4().hex
            self.bind(p, 9)
            return Result(410, "Unregistered", int(now().timestamp() * 1000))

        self.outgoing.side_effect = rotate
        self.drain()
        self.assertEqual(self.bind(p, 9)["token_generation"], "9")
        self.assertEqual(endpoints().get().token_generation, 9)
        self.assertEqual(Attempt.objects.get().reason, "Unregistered")
        self.assertEqual(Delivery.objects.get().token_generation, 8)

    def test_t05_old_commands_after_offline_user_switch(self):
        p = self.b_phone
        old = self.bind(p)
        _, path = self.dm()
        self.call(path, text(), status=201)
        self.drain()
        packet = self.outgoing.call_args.kwargs["payload"]
        replacement = self.session(self.c, p.install)
        replacement.test_token = p.test_token
        current = self.bind(replacement)
        self.resolve(p, packet["route_ref"], 401)
        self.resolve(replacement, packet["route_ref"], 404)
        self.u(
            replacement,
            "actions/",
            {
                "action": "reply",
                "client_message_id": uid(),
                "text": "invalid",
                "action_ref": packet["action_ref"],
            },
            code=404,
        )
        self.u(
            APIClient(),
            "endpoints/revoke/",
            {"binding_rev": old["binding_rev"], "revoke_handle": old["revoke_handle"]},
            code=202,
        )
        self.assertEqual(str(endpoints().get().pk), current["endpoint_id"])
        self.assertEqual(Message.objects.count(), 1)
        self.assertEqual(self.u(replacement, "counters/", method="get")["chat_main"], 0)

    def test_t06_session_revocation_stops_delayed_worker(self):
        p = self.b_phone
        self.bind(p)
        self.security(self.b)
        DeviceLoginService.revoke_active_sessions_for_user(
            user=self.b, reason="account_banned"
        )
        self.drain()
        self.outgoing.assert_not_called()
        self.assertFalse(Endpoint.objects.get().token_cipher)
        self.u(p, "diagnostics/", method="get", code=401)
        replacement = self.session(self.b, p.install)
        self.assertFalse(self.u(replacement, "diagnostics/", method="get")["readiness"])
        self.bind(replacement)
        self.drain()
        self.outgoing.assert_not_called()

    def probe(self):
        from django.contrib.auth import get_user_model

        self.user = get_user_model().objects.create_user(
            username="operator", is_staff=True, is_superuser=True
        )
        self.api = APIClient()
        ref = self.bind(self.b_phone)["endpoint_id"]
        data = {"endpoint_ref": ref, "ticket": "T07-simulation", "nonce": uid()}
        return data, {ref: (now() + timedelta(hours=1)).isoformat()}

    @patch("push_admin.operations.checks", return_value={"key_file": True})
    def test_t07_simulated_probe_acceptance_is_not_observation(self, _checks):
        data, allowed = self.probe()
        with override_settings(PUSH_PROBE_WHITELIST=allowed):
            probe = admin.AdminFlow.call(self, "M02", data)
            self.drain()
            state = admin.AdminFlow.call(self, "M03", ref=probe["probe_id"])
            self.assertTrue(state["accepted_at"])
            self.assertFalse(state["observation"])
            payload = self.outgoing.call_args.kwargs
            self.assertEqual(payload["expiration"], payload["payload"]["expires_at"])
            self.assertGreater(payload["expiration"], now().timestamp())
            self.assertLessEqual(payload["expiration"], now().timestamp() + 120)
            self.assertNotIn("badge", payload["payload"]["aps"])
            self.assertNotIn("counter_rev", payload["payload"])
            self.assertEqual(
                self.resolve(self.b_phone, payload["payload"]["route_ref"])["target"][
                    "kind"
                ],
                "settings",
            )

    @patch("push_admin.operations.checks", return_value={"key_file": True})
    def test_t08_probe_allowlist_nonce_and_key(self, _checks):
        data, allowed = self.probe()
        call = admin.AdminFlow.call
        with override_settings(PUSH_PROBE_WHITELIST={}):
            call(self, "M02", data, status=404)
        with override_settings(PUSH_PROBE_WHITELIST=allowed):
            key = uid()
            first = call(self, "M02", data, key=key)
            again = call(self, "M02", data, key=key)
            self.assertEqual(first["probe_id"], again["probe_id"])
            call(self, "M02", data, status=409)
            self.assertNotIn(self.b_phone.test_token, str(call(self, "M01")))
            self.drain()
        self.outgoing.assert_called_once()
        self.assertEqual(Notice.objects.count(), 1)

    def test_t09_replay_direct_and_open_preserves_unread(self):
        p = self.b_phone
        self.bind(p)
        room, path = self.dm()
        data = text("路上见")
        sent = self.call(path, data, status=201)
        self.assertEqual(self.call(path, data), sent)
        self.drain()
        self.outgoing.assert_called_once()
        self.assertEqual(Message.objects.count(), 1)
        n = Notice.objects.get()
        self.assertEqual(n.intent.source_id, sent["message_id"])
        resolved = self.resolve(p, n.route_ref)
        self.assertEqual(resolved["anchor"]["message_ref"], sent["message_id"])
        self.assertEqual(Inbox.objects.get(user=self.b, room=room).last_read_seq, 0)
        self.assertEqual(self.u(p, "counters/", method="get")["chat_main"], 1)

    def test_t10_block_after_enqueue_prevents_delivery(self):
        self.bind(self.b_phone)
        room, path = self.dm()
        self.call(path, text(), status=201)
        n = Notice.objects.get()
        self.assertEqual(Delivery.objects.get().status, "waiting")
        self.call("me/denies/", {"contact_id": str(room.pair.uuid)})
        self.drain()
        self.outgoing.assert_not_called()
        self.resolve(self.b_phone, n.route_ref, 404)
        self.assertEqual(
            self.u(self.b_phone, "counters/", method="get")["chat_main"], 0
        )

    def test_t11_request_reply_follow_unfollow(self):
        self.bind(self.b_phone)
        room, path = self.dm(unlocked=False)
        for i in range(3):
            self.assertEqual(self.call(path, text(), status=201)["remaining"], 2 - i)
        self.call(path, text(), status=403)
        self.assertEqual(Notice.objects.filter(intent__scene="im.request").count(), 3)
        self.drain()
        self.outgoing.assert_not_called()
        self.assertEqual(self.u(self.b_phone, "counters/", method="get")["requests"], 3)
        self.login(self.b)
        self.call(path, text("收到"), status=201)
        self.assertFalse(self.call("friends/")["items"])
        self.assertEqual(Inbox.objects.get(room=room, user=self.b).folder, "main")
        self.login(self.a)
        self.call(path, text(), status=201)
        self.profiles = {
            user: HikingProfile.objects.get(user=user) for user in (self.a, self.b)
        }
        follow = test_relationships.RelationshipTests.follow
        follow(self, self.a, self.b)
        self.assertTrue(follow(self, self.b, self.a)["is_mutual"])
        self.assertEqual(len(self.call("friends/")["items"]), 1)
        follow(self, self.b, self.a, False)
        self.assertFalse(self.call("friends/")["items"])
        self.login(self.a)
        self.call(path, text(), status=201)
        self.drain()
        self.assertFalse(
            Delivery.objects.filter(
                notice__intent__scene="im.request", status="accepted"
            ).exists()
        )
        self.assertTrue(
            Delivery.objects.filter(
                notice__intent__scene="im.direct", status="accepted"
            ).exists()
        )

    def test_t12_51st_place_without_active_socket(self):
        self.bind(self.b_phone)
        self.bind(self.session(self.c))
        for i in range(50):
            dest = Destination.objects.create(
                name=f"地点{i}", region_code="CN", status="published"
            )
            Inbox.objects.create(
                room=Room.objects.get(destination=dest),
                user=self.b,
                folder="main",
                followed=True,
            )
        self.login(self.b)
        self.call(self.r + "me/", {"followed": True}, "patch")
        self.assertEqual(Inbox.objects.filter(user=self.b, followed=True).count(), 51)
        policy = self.u(
            self.b_phone,
            "preferences/",
            {"scope": "room", "scope_id": str(self.room.uuid)},
            "get",
        )
        self.u(
            self.b_phone,
            f"rooms/{self.room.uuid}/policy/",
            {"mode": "all", "expected_rev": policy["revision"]},
            "put",
        )
        Inbox.objects.create(room=self.room, user=self.c, folder="main")
        self.login(self.a)
        sent = self.call(self.msg, public(), status=201)
        self.drain()
        self.outgoing.assert_called_once()
        self.assertEqual(Notice.objects.get().user, self.b)
        self.login(self.b)
        self.assertEqual(self.call(self.msg)["items"][0]["id"], sent["message_id"])
        self.assertEqual(
            self.resolve(self.b_phone, Notice.objects.get().route_ref)["target"]["id"],
            str(self.room.uuid),
        )

    def test_t13_readonly_team_and_removed_member(self):
        root, team = self.team()
        self.login(self.c)
        self.call("plan-live/join/", {"code": team["code"], "action": "apply"})
        self.login(self.a)
        req = self.call(root)["requests"][0]
        self.call(root, {"action": "approve", "target_id": req["id"]})
        self.login(self.c)
        target = self.call(root)["my_id"]
        c = self.session(self.c)
        self.login(self.a)
        path = "rooms/" + team["room_id"] + "/"
        sent = self.call(path + "messages/", text(), status=201)
        notices = Notice.objects.filter(intent__source_id=sent["message_id"])
        old_b = notices.get(user=self.b).route_ref
        old_c = notices.get(user=self.c).route_ref
        self.call(root, {"action": "remove", "target_id": target})
        self.call(root, {"action": "end"})
        self.assertEqual(
            self.resolve(self.b_phone, old_b)["target"]["id"], team["room_id"]
        )
        self.login(self.b)
        self.assertEqual(self.call(path)["capabilities"], ["read"])
        self.call(path + "messages/", text(), status=403)
        self.resolve(c, old_c, 404)
        self.login(self.c)
        self.call(path, status=403)

    @patch("map_chat.media.bucket")
    def test_t14_structured_mention_and_approved_media(self, mock_bucket):
        self.bind(self.b_phone)
        self.login(self.b)
        quoted = self.call(self.msg, public(), status=201)
        ref = str(author_for(self.room, self.b).public_uuid)
        rev = Inbox.objects.get(room=self.room, user=self.b).revision
        self.u(
            self.b_phone,
            f"rooms/{self.room.uuid}/policy/",
            {"mode": "mentions", "expected_rev": rev},
            "put",
        )
        self.login(self.a)
        self.call(self.msg, public("@b"), status=201)
        self.drain()
        self.outgoing.assert_not_called()
        sent = self.call(
            self.msg,
            dict(
                public("收到"),
                mention_author_ids=[ref],
                reply_to_id=quoted["message_id"],
            ),
            status=201,
        )
        self.drain()
        self.outgoing.assert_called_once()
        self.assertEqual(
            Notice.objects.get(intent__source_id=sent["message_id"]).intent.scene,
            "im.mention",
        )
        oss = mock_bucket.return_value
        oss.sign_url.return_value = "https://test.invalid/fixture"
        buf = BytesIO()
        Image.new("RGB", (40, 60), "blue").save(buf, "JPEG")
        data = buf.getvalue()
        checksum = sha256(data).hexdigest()
        media = self.call(
            self.r + "media/",
            {
                "client_media_id": uid(),
                "mime": "image/jpeg",
                "source": "album",
                "quality": "standard",
                "width": 40,
                "height": 60,
                "bytes": len(data),
                "sha256": checksum,
            },
        )
        oss.head_object.return_value = SimpleNamespace(
            etag="etag", headers={}, content_type="image/jpeg", content_length=len(data)
        )
        oss.get_object.return_value = BytesIO(data)
        self.call(
            "media/" + media["media_id"] + "/complete/",
            {"checksum": checksum, "generation": media["generation"]},
            status=202,
        )
        command = dict(
            public("照片"),
            kind="image_text",
            media_ids=[media["media_id"]],
            mention_author_ids=[ref],
        )
        # Unverified bytes and the media worker alone must not publish or push.
        self.call(self.msg, command, status=409)
        self.drain()
        self.outgoing.assert_called_once()
        item = Media.objects.get()
        process_media(item.pk, item.generation)
        process_media(item.pk, item.generation)
        self.drain()
        self.outgoing.assert_called_once()
        accepted = self.call(self.msg, command, status=201)
        self.assertEqual(accepted["message"]["attachments"][0]["sender_preview"]["sha256"], checksum)
        self.assertEqual(self.call(self.msg, command)["message_id"], accepted["message_id"])
        self.drain()
        self.assertEqual(
            Notice.objects.filter(intent__source_id=accepted["message_id"]).count(), 1
        )
        self.assertEqual(self.outgoing.call_count, 2)
        self.assertNotIn(checksum, str(self.outgoing.call_args.kwargs["payload"]))

    def test_t15_claim_is_per_install_and_does_not_move_read_cursor(self):
        first = self.bind(self.b_phone)
        other = self.session(self.b)
        second = self.bind(other)
        room, path = self.dm()
        self.call(path, text(), status=201)
        n = Notice.objects.get()
        self.assertEqual(Delivery.objects.count(), 2)
        self.assertGreaterEqual(
            (Delivery.objects.first().next_at - n.intent.created_at).total_seconds(),
            0.8,
        )
        events = [str(n.id)]
        claim = {
            "events": events,
            "foreground_epoch": first["binding_rev"],
            "presentation": "visible",
        }
        self.assertEqual(
            self.u(self.b_phone, "claims/", claim)["accepted_refs"], events
        )
        self.drain()
        self.outgoing.assert_called_once()
        self.assertEqual(
            self.outgoing.call_args.kwargs["payload"]["binding_rev"],
            second["binding_rev"],
        )
        self.assertEqual(
            self.u(
                other, "claims/", dict(claim, foreground_epoch=second["binding_rev"])
            )["stale_refs"],
            events,
        )
        self.assertEqual(Inbox.objects.get(user=self.b, room=room).last_read_seq, 0)

    def test_t16_banner_does_not_navigate_or_mark_read(self):
        ep = self.bind(self.b_phone)
        room, path = self.dm()
        self.call(path, text("不能进入事件帧的内容"), status=201)
        n = Notice.objects.get()
        self.u(
            self.b_phone,
            "claims/",
            {
                "events": [str(n.pk)],
                "foreground_epoch": ep["binding_rev"],
                "presentation": "banner",
            },
        )
        self.u(
            self.b_phone,
            "events/",
            {
                "items": [
                    {
                        "kind": "foreground_presented",
                        "ref": str(n.pk),
                        "event_id": uid(),
                        "at": now().isoformat(),
                    }
                ]
            },
        )
        self.drain()
        self.outgoing.assert_not_called()
        self.assertEqual(Inbox.objects.get(user=self.b, room=room).last_read_seq, 0)
        self.assertNotIn("不能进入事件帧的内容", str(n.intent.meta))
        self.assertFalse(n.read_at)

    def test_t17_rollback_and_recovery_with_no_commit_callback_execution(self):
        self.bind(self.b_phone)
        _, path = self.dm()
        with transaction.atomic():
            self.call(path, text("回滚"), status=201)
            transaction.set_rollback(True)
        self.assertFalse(Message.objects.exists())
        self.assertFalse(Notice.objects.exists())
        self.assertFalse(Delivery.objects.exists())
        with self.captureOnCommitCallbacks(execute=False):
            self.call(path, text("恢复"), status=201)
        self.login(self.b)
        self.assertEqual(len(self.call(path)["items"]), 1)
        self.outgoing.assert_not_called()
        self.drain()
        self.drain()
        self.assertEqual(Notice.objects.count(), 1)
        self.outgoing.assert_called_once()

    def test_t18_stale_lease_vs_unknown_send(self):
        self.bind(self.b_phone)
        self.security(self.b)
        pk = Delivery.objects.get().pk
        Delivery.objects.filter(pk=pk).update(
            status="leased", lease_id=uuid4(), lease_until=now() - timedelta(seconds=2)
        )
        dispatch.recover()
        self.assertTrue(dispatch.process(pk))
        self.assertFalse(dispatch.process(pk))
        self.security(self.b)
        second = Delivery.objects.exclude(pk=pk).get()
        Delivery.objects.filter(pk=second.pk).update(
            status="sending", lease_id=uuid4(), lease_until=now() - timedelta(seconds=2)
        )
        self.drain()
        second.refresh_from_db()
        self.assertEqual(second.status, "unknown")
        self.assertFalse(dispatch.retry(second.pk))
        self.outgoing.assert_called_once()

    def test_t24_transfer_and_location_no_notification(self):
        self.bind(self.b_phone)
        former = self.session(self.a)
        self.bind(former)
        root, team = self.team()
        live = "teams/" + team["plan_id"] + "/live/"
        self.login(self.b)
        detail = self.call(root)
        target = detail["my_id"]
        before = Notice.objects.count()
        lease = self.call(
            live,
            {
                "takeover": False,
                "policy_version": 1,
                "client_session_id": uid(),
                "member_revision": detail["member_revision"],
                "itinerary_revision": 1,
            },
        )
        self.call(
            live + lease["session_id"] + "/",
            {
                "generation": lease["generation"],
                "seq": "1",
                "sampled_at": now().isoformat(),
                "member_revision": detail["member_revision"],
                "point": {"lon": 110, "lat": 30},
                "accuracy_m": 10,
            },
            method="put",
        )
        self.assertEqual(Notice.objects.count(), before)
        self.login(self.c)
        self.call("plan-live/join/", {"code": team["code"], "action": "apply"})
        self.login(self.a)
        pending = self.call(root)["requests"][0]["id"]
        notice = Notice.objects.get(
            intent__scene="trail.applied", intent__meta__request_id=pending
        )
        self.assertEqual(
            self.resolve(former, notice.route_ref)["target"]["kind"], "trail"
        )
        self.call(root, {"action": "transfer", "target_id": target})
        offer = Notice.objects.get(
            intent__scene="trail.transfer_requested", user=self.b
        )
        self.assertEqual(
            self.resolve(self.b_phone, offer.route_ref)["target"]["kind"], "trail"
        )
        self.login(self.b)
        self.call(root, {"action": "accept_transfer"})
        self.assertEqual(
            self.resolve(self.b_phone, offer.route_ref)["target"]["kind"], "service"
        )
        self.login(self.a)
        self.call(root, {"action": "approve", "target_id": pending}, status=403)
        self.assertNotEqual(
            self.resolve(former, notice.route_ref)["target"]["kind"], "trail"
        )
        self.drain()
        self.assertFalse(
            Delivery.objects.filter(notice=notice, status="accepted").exists()
        )
        self.assertTrue(self.outgoing.called)
        for call in self.outgoing.call_args_list:
            self.assertNotIn("'lon'", str(call.kwargs["payload"]))
            self.assertNotIn("'lat'", str(call.kwargs["payload"]))

    def test_t25_cold_resolve_twice_then_switch_account(self):
        p = self.b_phone
        _, path = self.dm()
        self.call(path, text(), status=201)
        n = Notice.objects.get()
        expected = self.resolve(p, n.route_ref)
        again = self.resolve(p, n.route_ref)
        self.assertEqual(expected["target"], again["target"])
        self.assertEqual(expected["anchor"], again["anchor"])
        other = self.session(self.c, p.install)
        self.resolve(p, n.route_ref, 401)
        self.resolve(other, n.route_ref, 404)
        self.assertFalse(Notice.objects.filter(user=self.c).exists())

    def test_t26_withdrawn_expired_and_closed_targets(self):
        self.bind(self.b_phone)
        room, path = self.dm()
        sent = self.call(path, text(), status=201)
        old = Notice.objects.get().route_ref
        self.call(path + sent["message_id"] + "/", method="delete")
        self.assertNotIn("anchor", self.resolve(self.b_phone, old))
        msg = self.call(path, text("即将过期"), status=201)["message_id"]
        latest = Notice.objects.get(intent__source_id=msg).route_ref
        Message.objects.filter(uuid=msg).update(expires_at=now() - timedelta(hours=1))
        self.assertNotIn("anchor", self.resolve(self.b_phone, latest))
        room.state = "closed"
        room.save(update_fields=["state"])
        self.resolve(self.b_phone, latest, 404)
        self.drain()
        self.outgoing.assert_not_called()


@override_settings(
    PUSH_EXTERNAL_ENABLED=True, PUSH_ENVIRONMENT="sandbox", IM_TRAIL_TEAMS=True
)
class HikingJourney(_Mobile, TestCase):
    setUpTestData = classmethod(test_plans.PlanWorkflowTests.setUpTestData.__func__)
    write = test_plans.PlanWorkflowTests.write
    get = test_plans.PlanWorkflowTests.get
    create_plan = test_plans.PlanWorkflowTests.create_plan
    draft_data = test_plans.PlanWorkflowTests.draft_data
    apply = test_plans.PlanWorkflowTests.apply
    register = test_outings.OutingTests.register

    def setUp(self):
        test_plans.PlanWorkflowTests.setUp(self)
        self.isolate()
        self.phone = self.session(self.reader)
        self.bind(self.phone)

    def plan_with_approval(self, check_pending=None):
        live, path = self.create_plan()
        item = self.apply(self.member_api, path, live["itinerary_revision"])
        decision = path + "applications/" + item["application_id"] + "/decision/"
        if check_pending:
            pending = Notice.objects.get(intent__source_type="approval")
            self.assertEqual(
                self.resolve(check_pending, pending.route_ref)["target"]["kind"],
                "approval",
            )
        accepted = self.write(
            self.host_api,
            "post",
            decision,
            {"decision": "approve", "revision": item["revision"]},
        )
        return path, decision, item, accepted

    def test_t19_opposing_decisions_stale_revision(self):
        host_phone = self.session(self.host)
        self.bind(host_phone)
        other_host = self.session(self.host)
        path, decision, item, approved = self.plan_with_approval(host_phone)
        response = other_host.post(
            "/api/v1/hiking/" + decision,
            {"decision": "reject", "revision": item["revision"]},
            format="json",
            HTTP_IDEMPOTENCY_KEY=uid(),
        )
        self.assertEqual(response.status_code, 409, response.content)
        self.assertEqual(Participant.objects.get().status, approved["status"])
        self.assertEqual(
            self.get(self.host_api, path + "applications/?status=pending")["items"], []
        )
        self.drain()
        self.outgoing.assert_called_once()
        self.assertEqual(
            Notice.objects.filter(
                user=self.reader,
                intent__scene__in=[
                    "plan.application_approved",
                    "plan.application_rejected",
                ],
            ).count(),
            1,
        )
        pending = Notice.objects.get(intent__source_type="approval")
        self.assertNotEqual(
            self.resolve(host_phone, pending.route_ref)["target"]["kind"], "approval"
        )

    def test_t20_itinerary_change_then_cancel_discards_stale_work(self):
        path, _, _, approved = self.plan_with_approval()
        confirmed = self.write(
            self.host_api,
            "post",
            path + "confirm/",
            {"revision": approved["revision"]},
        )
        self.write(
            self.host_api, "post", path + "announcements/", {"body": "带雨具"}, 201
        )
        plan = Plan.objects.get()
        reminders.reschedule(plan)
        self.assertTrue(ReminderJob.objects.filter(state="pending").exists())
        old = self.u(self.phone, "reminders/", method="get")["items"][0]
        updated = self.write(
            self.host_api,
            "patch",
            path,
            {
                "revision": confirmed["revision"],
                "meeting": {"address": "新集合处"},
                "change_reason": "施工调整",
            },
        )
        self.write(
            self.host_api,
            "post",
            path + "cancel/",
            {"revision": updated["revision"], "reason": "天气变化"},
        )
        reminders.fire(plan.pk)
        reminders.fire(plan.pk)
        self.drain()
        self.assertFalse(ReminderJob.objects.filter(state="pending").exists())
        self.assertFalse(
            Delivery.objects.filter(
                status="accepted",
                notice__intent__scene__in=[
                    "plan.meet_reminder",
                    "plan.announcement",
                    "plan.confirmed",
                ],
            ).exists()
        )
        self.resolve(self.phone, old["route_ref"], 404)
        n = Notice.objects.get(user=self.reader, intent__scene="plan.cancelled")
        self.assertEqual(
            self.resolve(self.phone, n.route_ref)["target"]["kind"], "plan"
        )
        self.assertEqual(
            Delivery.objects.filter(notice=n, status="accepted").count(), 1
        )
        self.get(self.member_api, path + "briefing/", 404)

    def test_t21_shanghai_sunday_alarm_utc_and_no_duplicate(self):
        shanghai = ZoneInfo("Asia/Shanghai")
        start = now().astimezone(shanghai)
        sunday = (start + timedelta(days=13 - start.weekday())).replace(
            hour=9, minute=0, second=0, microsecond=0
        )
        plan = Plan.objects.create(
            organizer=self.reader,
            lifecycle="confirmed",
            meet_at=sunday,
            timezone="Asia/Shanghai",
            client_uuid=uuid4(),
        )
        reminders.reschedule(plan)
        trigger = ReminderJob.objects.get().trigger_utc
        self.assertEqual(trigger.astimezone(shanghai).weekday(), 5)
        self.assertEqual(trigger.astimezone(shanghai).hour, 9)
        self.assertEqual(trigger.hour, 1)
        local = self.u(self.phone, "reminders/", method="get")["items"][0]
        self.assertEqual(local["slots"].count("local_2h"), 1)
        due = datetime.fromisoformat(local["meet_at"]) - timedelta(hours=2)
        self.assertEqual(due.astimezone(shanghai).hour, 7)
        self.assertEqual(
            due.astimezone(ZoneInfo("America/New_York")).timestamp(), due.timestamp()
        )
        with patch("push_core.reminders.now", return_value=trigger):
            reminders.fire(plan.pk)
            reminders.fire(plan.pk)
        self.drain()
        self.assertEqual(
            Notice.objects.filter(intent__scene="plan.meet_reminder").count(), 1
        )
        self.outgoing.assert_called_once()

    def test_t22_reconcile_33_alarms_and_stale_routes(self):
        start = now() + timedelta(days=3)
        plans = [
            Plan.objects.create(
                organizer=self.reader,
                lifecycle="confirmed",
                meet_at=start + timedelta(hours=i),
                client_uuid=uuid4(),
            )
            for i in range(33)
        ]

        def pages():
            first = self.u(self.phone, "reminders/", method="get")
            second = self.u(
                self.phone, "reminders/", {"cursor": first["next_cursor"]}, method="get"
            )
            self.assertIsNone(second["next_cursor"])
            return first["items"] + second["items"], first["sync_cursor"]

        old, token = pages()
        self.assertEqual(len(old), 33)
        plans[0].lifecycle = "cancelled"
        plans[0].save()
        plans[1].itinerary_revision += 1
        plans[1].meet_at += timedelta(days=2)
        plans[1].save()
        latest, _ = pages()
        self.assertEqual(len(latest), 32)
        self.assertIn(old[32]["plan_ref"], {row["plan_ref"] for row in latest})
        removed = self.u(self.phone, "reminders/", {"cursor": token}, method="get")[
            "removed"
        ]
        self.assertEqual(
            {row["plan_ref"] for row in removed},
            {old[0]["plan_ref"], old[1]["plan_ref"]},
        )
        for item in old[:2]:
            self.resolve(self.phone, item["route_ref"], 404)

    def test_t23_invitation_message_replay_accept_then_revoke(self):
        outing = self.register(self.member_api)
        token = self.write(self.host_api, "post", "outings/contact/", {"id": outing})[
            "token"
        ]
        room = self.write(
            self.host_api, "post", "map-chat/direct/", {"contact_token": token}
        )["room_id"]
        body = {"id": outing, "revision": 1, "room_id": room}
        key = uid()
        results = [
            self.write(self.host_api, "post", "outings/invite/", body, key=key)
            for _ in range(2)
        ]
        self.assertEqual(*results)
        invitation = results[0]["id"]
        self.drain()
        self.outgoing.assert_called_once()
        self.assertEqual(Message.objects.filter(uuid=invitation).count(), 1)
        self.assertEqual(Notice.objects.filter(user=self.reader).count(), 1)
        self.assertEqual(self.u(self.phone, "counters/", method="get")["pending"], 1)
        self.write(self.member_api, "post", "outings/accept/", {"id": invitation})
        self.write(self.host_api, "post", "outings/revoke/", {"id": invitation}, 409)
        self.assertEqual(OutingInvite.objects.get().state, "accepted")
        self.assertEqual(self.u(self.phone, "counters/", method="get")["pending"], 0)
        self.assertEqual(
            self.get(self.member_api, "outings/chat/?room_id=" + room)["cards"][0][
                "state"
            ],
            "accepted",
        )
