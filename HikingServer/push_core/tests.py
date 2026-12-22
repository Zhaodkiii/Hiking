"""Offline integration tests. Never initialize a network client outside mocks."""

import json
from datetime import timedelta
from unittest.mock import Mock, patch
from uuid import uuid4

from cryptography.fernet import Fernet
from django.conf import settings
from django.db import transaction
from django.test import TestCase, override_settings
from django.utils.timezone import now

from accounts.infrastructure.apns_provider import APNsProvider, Result
from accounts.models import AccountDeviceSession, TrustedDevice
from map_chat.core import author_for
from map_chat.messages import publish, remove
from map_chat.models import Inbox, Message, Room
from map_chat.relationships import lock_pair
from map_chat.test_chat import Base
from push_mobile.models import Consent, Endpoint, Preference

from . import dispatch, sources
from .events import emit, touch
from .models import Attempt, Delivery, Notice, PlaceFanout
from .payload import encode
from .policy import preference_reason
from .tasks import pump, pump_chat, pump_bulk, expand_places


@override_settings(PUSH_EXTERNAL_ENABLED=True)
class Pipeline(Base, TestCase):
    def setUp(self):
        super().setUp()
        self.api_send = Mock(return_value=Result(200))
        mock = patch.object(APNsProvider, "send", self.api_send)
        mock.start()
        self.addCleanup(mock.stop)
        self.ep = self.install()
        pair = lock_pair(self.a, self.b)
        pair.dialogue_opened_at = now()
        pair.save()
        self.dm = Room.objects.create(
            type="direct", pair=pair, state="open", timezone="Asia/Shanghai"
        )

    def install(self):
        install = uuid4()
        device = TrustedDevice.objects.create(
            user=self.b, device_id=str(install), bundle_id=settings.APNS_TOPIC
        )
        session = AccountDeviceSession.objects.create(
            trusted_device=device,
            user=self.b,
            device_id=str(install),
            bundle_id=settings.APNS_TOPIC,
        )
        return Endpoint.objects.create(
            user=self.b,
            session=session,
            installation_id=install,
            active=True,
            permission="authorized",
            capabilities={"alert": "enabled", "sound": "enabled", "badge": "enabled"},
            lease_until=now() + timedelta(days=1),
            registered_at=now(),
            token_generation=1,
            binding_rev=3,
            topic=settings.APNS_TOPIC,
            environment="sandbox",
            token_hmac=uuid4().hex,
            token_cipher=Fernet(settings.PUSH_ENDPOINT_KEY).encrypt(b"ab12").decode(),
        )

    def send(self, room=None, extension=None):
        msg = Message.objects.create(
            room=room or self.dm,
            author=author_for(room or self.dm, self.a),
            client_message_id=uuid4(),
            kind="text",
            entry_kind="general",
            body="Private data 1234",
            state="pending",
            extension=extension,
        )
        publish(msg)
        return msg

    def due(self):
        Delivery.objects.filter(status="waiting").update(
            next_at=now() - timedelta(seconds=1)
        )
        pump()
        pump_chat()
        pump_bulk()
        expand_places()

    def test_isolated_lanes(self):
        self.send()
        emit(
            "account.security",
            key=uuid4(),
            source_type="service",
            source_id=uuid4(),
            user_id=self.b.pk,
        )
        Delivery.objects.update(next_at=now() - timedelta(seconds=1))
        pump_bulk()
        self.api_send.assert_not_called()
        pump()
        self.assertEqual(Delivery.objects.get(lane="urgent").status, "accepted")
        self.assertEqual(Delivery.objects.get(lane="chat").status, "waiting")
        pump_chat()
        self.assertEqual(Delivery.objects.get(lane="chat").status, "accepted")
        self.assertEqual(self.api_send.call_count, 2)

    def test_accepted_not_seen(self):
        msg = self.send()
        sources.published(msg)
        self.assertEqual(Notice.objects.count(), 1)
        self.due()
        self.due()
        row = Delivery.objects.get()
        self.assertEqual(row.status, "accepted")
        self.assertIsNone(row.notice.read_at)
        self.api_send.assert_called_once()
        packet = self.api_send.call_args.kwargs["payload"]
        self.assertNotIn(msg.body.encode(), encode(packet))
        self.assertEqual(packet["aps"]["badge"], 1)
        self.assertEqual(packet["action_ref"], row.action_ref)
        self.assertEqual(packet["aps"]["category"], "HK_CHAT")
        self.assertEqual(Attempt.objects.get().code, 200)
        self.assertFalse(dispatch.retry(row.pk))

    def test_rollback_leaves_no_outbox(self):
        with transaction.atomic():
            self.send()
            transaction.set_rollback(True)
        self.assertFalse(Delivery.objects.exists())
        self.assertFalse(Notice.objects.exists())

    def test_per_install_claim_and_read(self):
        self.install()
        self.send()
        Delivery.objects.filter(endpoint=self.ep).update(
            status="claimed", claimed_at=now()
        )
        self.due()
        self.api_send.assert_called_once()
        self.send()
        sources.read_chat(self.b.pk, self.dm, 99)
        self.due()
        self.api_send.assert_called_once()

    def test_revocation_and_stale_epoch(self):
        msg = self.send()
        remove(msg)
        self.send()
        Endpoint.objects.update(binding_rev=5)
        self.due()
        self.assertEqual(Delivery.objects.filter(status="cancelled").count(), 2)
        self.api_send.assert_not_called()

    def test_grouping_and_permission(self):
        for _ in range(4):
            self.send()
        self.assertEqual(Delivery.objects.filter(status="superseded").count(), 2)
        self.due()
        self.assertEqual(self.api_send.call_count, 2)
        self.assertEqual(
            sum(
                "sound" in c.kwargs["payload"]["aps"]
                for c in self.api_send.call_args_list
            ),
            1,
        )
        Preference.objects.create(user=self.b, values={"push_enabled": False})
        self.send()
        self.due()
        self.assertEqual(Delivery.objects.filter(reason="account_disabled").count(), 1)

    def test_withdraw_latest_in_window_reselects_unread_and_skips_retracted(self):
        self.send()
        kept = self.send()
        removed = self.send()
        last = self.send()
        due = Delivery.objects.get(status="waiting", silent=True).next_at
        remove(removed)
        remove(last)
        pending = Delivery.objects.get(status="waiting", silent=True)
        self.assertEqual(pending.notice.intent.source_id, str(kept.uuid))
        self.assertEqual(pending.next_at, due)
        self.due()
        self.assertEqual(self.api_send.call_count, 2)
        self.assertEqual(
            sum(
                "sound" in c.kwargs["payload"]["aps"]
                for c in self.api_send.call_args_list
            ),
            1,
        )

    def test_withdraw_last_after_read_does_not_rearm_read_summary(self):
        self.send()
        kept = self.send()
        last = self.send()
        sources.read_chat(self.b.pk, self.dm, kept.publish_seq)
        remove(last)
        self.assertFalse(Delivery.objects.filter(status="waiting").exists())
        self.due()
        self.api_send.assert_not_called()

    def test_place_snapshot_and_mentions(self):
        Inbox.objects.create(
            room=self.room,
            user=self.b,
            folder="main",
            mute_preference="mentions",
            muted=True,
        )
        ref = author_for(self.room, self.b).public_uuid
        msg = self.send(self.room, sources.mentions(self.room, self.a, [str(ref)]))
        Inbox.objects.create(room=self.room, user=self.c, folder="main")
        sources.expand(msg.pk)
        self.assertTrue(PlaceFanout.objects.get().done)
        self.assertEqual(Notice.objects.get().intent.scene, "im.mention")
        self.assertEqual(Notice.objects.get().user, self.b)
        self.due()
        self.api_send.assert_called_once()
        self.assertEqual(
            self.api_send.call_args.kwargs["payload"]["aps"]["category"], "HK_READ"
        )

    def test_place_excludes_visitors_late_subscribers_and_refollows(self):
        visitor = Inbox.objects.create(room=self.room, user=self.c, folder="main")
        self.send(self.room)
        self.assertFalse(PlaceFanout.objects.exists())
        sub = Inbox.objects.create(
            room=self.room, user=self.b, folder="main", mute_preference="notify"
        )
        msg = self.send(self.room)
        visitor.mute_preference = "notify"
        visitor.subscription_after_seq = msg.publish_seq
        visitor.save()
        sources.expand(msg.pk)
        self.assertEqual(Notice.objects.get().user_id, self.b.pk)
        sub.subscription_after_seq = msg.publish_seq
        sub.save()
        self.due()
        self.api_send.assert_not_called()
        self.assertEqual(Delivery.objects.get().reason, "subscription_changed")

    def test_authentication_circuit_breaker(self):
        from push_admin.models import ActiveRule, Audit

        self.api_send.return_value = Result(403, "InvalidProviderToken")
        for _ in range(4):
            emit(
                "account.security",
                key=uuid4(),
                source_type="service",
                source_id=uuid4(),
                user_id=self.b.pk,
            )
            self.due()
        self.assertEqual(self.api_send.call_count, 3)
        self.assertFalse(ActiveRule.objects.get(scope="gate:apns").enabled)
        self.assertEqual(Audit.objects.filter(action="automatic_stop").count(), 1)
        self.assertTrue(Delivery.objects.filter(reason="gate_closed").exists())

    def test_transport_unknown_no_retry(self):
        self.api_send.return_value = Result(0, "ResponseUnknown")
        self.send()
        self.due()
        self.due()
        self.assertEqual(Delivery.objects.get().status, "unknown")
        self.api_send.assert_called_once()

    def test_410_stale_does_not_disable_current(self):
        self.api_send.return_value = Result(
            410, "Unregistered", int((now() - timedelta(minutes=1)).timestamp() * 1000)
        )
        self.send()
        self.due()
        self.ep.refresh_from_db()
        self.assertTrue(self.ep.active)
        self.api_send.return_value = Result(
            410, "Unregistered", int((now() + timedelta(seconds=1)).timestamp() * 1000)
        )
        self.send()
        self.due()
        self.ep.refresh_from_db()
        self.assertFalse(self.ep.active)
        self.assertFalse(self.ep.token_cipher)

    def test_retry_and_lease_recovery(self):
        self.api_send.return_value = Result(503, "Shutdown")
        self.send()
        self.due()
        row = Delivery.objects.get()
        self.assertEqual(row.status, "retry_wait")
        self.assertGreater(row.next_at, now() + timedelta(minutes=14))
        Delivery.objects.update(
            status="sending", lease_until=now() - timedelta(seconds=10)
        )
        dispatch.recover()
        self.assertEqual(Delivery.objects.get().status, "unknown")
        self.assertFalse(dispatch.retry(row.id))

    def test_marketing_and_hidden_no_outbound(self):
        args = dict(
            key="test", source_type="campaign", source_id=uuid4(), user_id=self.b.pk
        )
        self.assertIsNone(emit("operation.route", **args))
        Consent.objects.create(user=self.b, topic="route", granted=True)
        notice = emit("operation.route", **args)
        touch(notice, {"hidden_at": now()})
        self.due()
        self.api_send.assert_not_called()
        self.assertEqual(Notice.objects.get().revision, 2)

    def test_quiet_boundaries(self):
        self.send()
        item = Notice.objects.get().intent
        prefs = {
            "push_enabled": True,
            "room_mode": "all",
            "topics": {"chat": True},
            "quiet": {"zone": "UTC", "start": "22:00", "end": "08:00", "enabled": True},
        }
        for h, m, expected in (
            (21, 59, ""),
            (22, 0, "quiet_hours"),
            (7, 59, "quiet_hours"),
            (8, 0, ""),
        ):
            self.assertEqual(
                preference_reason(item, prefs, now().replace(hour=h, minute=m)),
                expected,
            )

    @override_settings(PUSH_EXTERNAL_ENABLED=False)
    def test_gate_does_not_lose_business_event(self):
        self.send()
        self.due()
        self.api_send.assert_not_called()
        self.assertEqual(Delivery.objects.get().reason, "channel_disabled")
        self.assertEqual(Message.objects.count(), 1)


@override_settings(PUSH_EXTERNAL_ENABLED=True)
class Protocol(TestCase):
    @patch.object(APNsProvider, "_build_jwt", return_value="test")
    @patch.object(APNsProvider, "_client")
    def test_headers_and_validation(self, client, auth):
        response = client.return_value.post.return_value
        response.status_code = 200
        packet = dict(
            aps={
                "alert": {"title": "徒步", "body": "有新消息"},
                "thread-id": "t" * 32,
                "category": "HK_OPEN",
            },
            v=1,
            event_ref=str(uuid4()),
            route_ref="a" * 32,
            binding_rev="1",
            expires_at=2000000000,
        )
        args = dict(
            device_token="aa55",
            payload=packet,
            apns_id=str(uuid4()),
            expiration=2000000000,
            environment="sandbox",
            topic=settings.APNS_TOPIC,
        )
        self.assertEqual(APNsProvider.send(**args).code, 200)
        called = client.return_value.post.call_args
        self.assertIn("api.sandbox", called.args[0])
        self.assertEqual(called.kwargs["headers"]["apns-expiration"], "2000000000")
        self.assertEqual(called.kwargs["headers"]["apns-push-type"], "alert")
        self.assertEqual(json.loads(called.kwargs["content"]), packet)
        packet["raw"] = "forbidden"
        self.assertEqual(APNsProvider.send(**args).reason, "BadPayload")
        args["environment"] = "production"
        self.assertEqual(APNsProvider.send(**args).reason, "ScopeMismatch")
        client.return_value.post.assert_called_once()


class Reminders(Base, TestCase):
    def setUp(self):
        super().setUp()
        from hiking_plans.models import Plan

        self.plan = Plan.objects.create(
            organizer=self.a,
            client_uuid=uuid4(),
            lifecycle="confirmed",
            meet_at=now() + timedelta(hours=23, minutes=50),
            max_people=4,
        )

    def test_scan_replay_title_change_and_new_time(self):
        from hiking_plans.extras import record_event
        from hiking_plans.models import PlanNotification
        from hiking_plans.tasks import scan_plan_reminders
        from push_core.models import ReminderJob
        from push_core.reminders import fire, reschedule
        from push_core.tasks import fire_reminders

        reschedule(self.plan)
        scan_plan_reminders()
        self.plan.revision += 1
        self.plan.title = "计划更名"
        self.plan.save()
        reschedule(self.plan)
        fire_reminders()
        self.assertEqual(
            PlanNotification.objects.filter(kind="meet_reminder").count(), 1
        )
        self.assertEqual(
            Notice.objects.filter(intent__scene="plan.meet_reminder").count(), 1
        )
        self.plan.itinerary_revision += 1
        self.plan.meet_at = now() + timedelta(days=2)
        self.plan.save()
        reschedule(self.plan)
        fire(self.plan.pk)
        self.assertEqual(ReminderJob.objects.filter(state="pending").count(), 1)
        self.plan.lifecycle = "cancelled"
        self.plan.save()
        reschedule(self.plan)
        record_event(self.plan, "cancelled", [self.a.pk])
        self.assertFalse(ReminderJob.objects.filter(state="pending").exists())
        self.assertEqual(
            Notice.objects.filter(intent__scene="plan.cancelled").count(), 1
        )

    def test_new_member_and_late_scan(self):
        from hiking_plans.models import Participant
        from push_core.models import ReminderJob
        from push_core.reminders import fire, reschedule

        Participant.objects.create(
            plan=self.plan,
            user=self.b,
            status="accepted",
            confirmed_revision=1,
            requested_at=now(),
        )
        reschedule(self.plan)
        self.assertEqual(ReminderJob.objects.filter(state="pending").count(), 2)
        Participant.objects.filter(plan=self.plan).update(status="removed")
        fire(self.plan.pk)
        self.assertEqual(
            list(Notice.objects.values_list("user_id", flat=True)), [self.a.id]
        )
        self.plan.itinerary_revision += 1
        self.plan.meet_at = now() + timedelta(hours=1)
        self.plan.save()
        reschedule(self.plan)
        fire(self.plan.pk)
        self.assertEqual(ReminderJob.objects.filter(state="expired").count(), 1)
        self.assertEqual(Notice.objects.count(), 1)
