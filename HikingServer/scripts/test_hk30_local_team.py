"""Isolated SQLite checks. No use of developer credentials, sessions or active servers."""

from datetime import timedelta
from types import SimpleNamespace
from unittest.mock import patch
from uuid import uuid4

from django.contrib.auth import get_user_model
from django.db import connection
from django.test import TestCase, override_settings
from django.utils.timezone import now

from hiking_plans.models import Outing, Plan, PlanInvite
from hiking_plans.presentation import can_read, public_plans
from hiking_plans.test_extras import finishable_route
from map_chat.models import Deny, Message
from push_core import reminders
from push_core.models import Delivery, Notice, ReminderJob
from push_mobile.actions import destination
from scripts.hk30_local_team import create, check_database, Refused, ZONE


@override_settings(PUSH_ENVIRONMENT="sandbox", PUSH_EXTERNAL_ENABLED=False)
class Fixture(TestCase):
    def setUp(self):
        self.assertEqual(connection.vendor, "sqlite")
        self.assertIn("memory", str(connection.settings_dict["NAME"]))
        self.a, self.b, self.c = [
            get_user_model().objects.create_user(pk=i, username=f"local-{i}")
            for i in (38, 39, 40)
        ]
        self.destination, self.version = finishable_route()
        self.args = SimpleNamespace(
            leader=38,
            member=39,
            run=uuid4(),
            delay_seconds=150,
            route_version=None,
            apply=True,
        )

    def test_plan_access_reminder_dedupe_and_real_route(self):
        self.args.apply = False
        self.assertEqual(create(self.args)["status"], "preflight_only")
        self.assertFalse(Plan.objects.exists())
        self.args.apply = True
        result = create(self.args)
        self.assertEqual(result["status"], "created")
        self.assertEqual(create(self.args)["status"], "unchanged")
        plan = Plan.objects.get()
        self.assertTrue(can_read(plan, self.a))
        self.assertTrue(can_read(plan, self.b))
        self.assertFalse(can_read(plan, self.c))
        self.assertFalse(public_plans(now()).exists())
        self.assertFalse(PlanInvite.objects.filter(revoked_at=None).exists())
        self.assertFalse(Message.objects.exists())
        self.assertFalse(
            Delivery.objects.exclude(status__in=["suppressed", "cancelled"]).exists()
        )
        self.assertFalse(Notice.objects.filter(user=self.c).exists())
        jobs = ReminderJob.objects.filter(plan=plan)
        self.assertEqual(jobs.count(), 2)
        reminders.fire(plan.pk)
        self.assertEqual(jobs.filter(state="pending").count(), 2)
        with patch("push_core.reminders.now", return_value=jobs.first().trigger_utc):
            reminders.fire(plan.pk)
            reminders.fire(plan.pk)
        notices = Notice.objects.filter(intent__scene="plan.meet_reminder")
        self.assertEqual(notices.count(), 2)
        for who in [self.a, self.b]:
            n = notices.get(user=who)
            self.assertTrue(n.route_ref)
            self.assertEqual(
                destination(who, n)["target"], dict(kind="plan", id=str(plan.uuid))
            )
        self.assertEqual(jobs.filter(state="fired").count(), 2)

    def test_guard_no_real_data_changes(self):
        for name in ("production", "hiking_local_test"):
            with self.assertRaises(Refused):
                check_database(
                    dict(
                        ENGINE="django.db.backends.mysql",
                        HOST="127.0.0.1",
                        PORT=3306,
                        NAME=name,
                    )
                )
        self.args.member = 40
        with self.assertRaises(Refused):
            create(self.args)
        self.args.member = 39
        Deny.objects.create(actor=self.a, target=self.b)
        with self.assertRaises(Refused):
            create(self.args)
        self.assertFalse(Plan.objects.exists())

    def test_existing_outing_left_alone(self):
        day = (
            (now() + timedelta(hours=24, minutes=15, seconds=150))
            .astimezone(ZONE)
            .date()
        )
        entry = Outing.objects.create(
            user=self.a, day=day, destination=self.destination
        )
        with self.assertRaises(Refused):
            create(self.args)
        self.assertTrue(Outing.objects.filter(pk=entry.pk).exists())
        self.assertFalse(Plan.objects.exists())

    def test_late_failure_rolls_everything_back(self):
        with patch(
            "scripts.hk30_local_team.inspect_plan", side_effect=Refused("injected")
        ):
            with self.assertRaises(Refused):
                create(self.args)
        self.assertFalse(Plan.objects.exists())
        self.assertFalse(Notice.objects.exists())
        self.assertFalse(ReminderJob.objects.exists())

    def test_authenticated_handoff_from_empty_inbox_to_one_message(self):
        from django.conf import settings
        from django.core.cache import caches
        from django.core.cache.backends.locmem import LocMemCache
        from rest_framework.test import APIClient
        from accounts.services.device_session_service import DeviceSessionService
        from push_mobile.bridge import counters

        self.assertIsInstance(caches["map_chat"], LocMemCache)
        result = create(self.args)
        room_id = result["room_id"]
        chat = "/api/v1/hiking/map-chat/"
        path = chat + "rooms/" + room_id + "/"
        guests = []
        for user in [self.a, self.b, self.c]:
            client = APIClient()
            auth = DeviceSessionService.activate_and_issue_tokens(
                user=user, bundle_id=settings.APNS_TOPIC, device_id=str(uuid4())
            )
            client.credentials(HTTP_AUTHORIZATION="Bearer " + auth["access_token"])
            guests.append(client)
        owner, member, third = guests
        for client in (owner, member):
            self.assertEqual(client.get(path).status_code, 200)
            rows = client.get(chat + "inbox/").json()["data"]["items"]
            self.assertTrue(any(x["room_id"] == room_id for x in rows))
        self.assertIn(third.get(path).status_code, (403, 404))
        key = str(uuid4())
        command = dict(client_message_id=key, body="HK30 验收 · 队伍消息", kind="text")
        for _ in range(2):
            r = owner.post(
                path + "messages/", command, format="json", HTTP_IDEMPOTENCY_KEY=key
            )
            self.assertIn(r.status_code, (200, 201))
        self.assertEqual(Message.objects.count(), 1)
        self.assertEqual(counters(self.a.pk)["chat_main"], 0)
        self.assertEqual(counters(self.b.pk)["chat_main"], 1)
        self.assertEqual(counters(self.c.pk)["chat_main"], 0)
        team = Notice.objects.get(intent__scene="im.team")
        self.assertEqual(team.user_id, self.b.pk)
        self.assertEqual(destination(self.b, team)["target"]["id"], room_id)
