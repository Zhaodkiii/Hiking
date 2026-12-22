"""Account journal correctness independent of WebSocket and cache delivery."""

from datetime import timedelta

from django.db import transaction
from django.test import TestCase
from django.utils.timezone import now

from .core import Failure
from .journal import collect, prune, record, snapshot
from .models import AccountInboxClock, Inbox, InboxChange
from .test_chat import Base, public, uid


class JournalTests(Base, TestCase):
    def test_notify_writes_rollback_with_mutation(self):
        with self.assertRaises(ValueError), transaction.atomic():
            self.call(self.r + "me/", {"followed": True}, "patch")
            self.assertTrue(InboxChange.objects.filter(user=self.a).exists())
            raise ValueError("rollback")
        self.assertFalse(AccountInboxClock.objects.exists())
        self.assertFalse(Inbox.objects.filter(user=self.a).exists())
        self.assertFalse(InboxChange.objects.exists())

    def test_batch_deduplicates_and_keeps_strongest_invalidations(self):
        room_id = str(self.room.uuid)
        with transaction.atomic(), collect():
            for user in [self.b, self.a]:
                record(user.pk, "inbox.changed", room_id)
                record(user.pk, "access.revoked", room_id)
                with collect():
                    record(user.pk, "inbox.changed", room_id)
                    record(user.pk, "services.changed")
                    record(user.pk, "services.changed")
        self.assertEqual(InboxChange.objects.count(), 4)
        for user in [self.a, self.b]:
            version, boundary, dirty, events = snapshot(user, 0)
            self.assertEqual(boundary, 1)
            self.assertEqual(dirty, {room_id})
            self.assertEqual(
                {(x["scope"], x["action"]) for x in events},
                {("service", "revalidate"), ("room", "drop")},
            )
            new_version, after, dirty, events = snapshot(user, boundary)
            self.assertGreater(new_version, version)
            self.assertEqual(after, boundary)
            self.assertFalse(dirty or events)

    def test_retention_refuses_old_baselines_and_preserves_newer_change(self):
        with collect():
            record(self.a.pk, "relationship.changed")
            record(self.a.pk, "services.changed")
        InboxChange.objects.update(created_at=now() - timedelta(days=10))
        record(self.a.pk, "inbox.changed", self.room.uuid)
        self.assertEqual(prune(now(), limit=1), 2)
        with self.assertRaises(Failure) as expired:
            snapshot(self.a, 0)
        self.assertEqual(expired.exception.code, "CURSOR_EXPIRED")
        self.assertEqual(snapshot(self.a, 1)[2], {str(self.room.uuid)})

    def test_destination_does_not_fan_out_or_double_log_replayed_command(self):
        self.login(self.b)
        self.call(self.r + "me/", {"followed": True}, "patch")
        self.login(self.a)
        command = public()
        self.call(self.msg, command, status=201)
        self.call(self.msg, command)
        self.assertEqual(InboxChange.objects.filter(user=self.b).count(), 1)
        self.assertEqual(InboxChange.objects.filter(user=self.a).count(), 1)

    def test_sync_invalidation_on_permissionless_service_change(self):
        path = "inbox/sync/"
        base = self.call(path, {"mode": "bootstrap", "request_id": uid()})
        command = {"mode": "delta", "request_id": uid(), "token": base["next_token"]}
        self.assertEqual(self.call(path, command)["state"], "unchanged")
        record(self.a.pk, "services.changed")
        delta = self.call(path, dict(command, request_id=uid()))
        self.assertEqual(delta["invalidations"][0]["scope"], "service")
        self.assertEqual(delta["upserts"], [])
        self.assertIn("services", delta)
        self.assertEqual(
            self.call(
                path,
                {"mode": "delta", "token": delta["next_token"], "request_id": uid()},
            )["state"],
            "unchanged",
        )

    def test_fresh_installation_matches_schema_guard(self):
        from io import StringIO

        from django.core.management import call_command

        result = StringIO()
        call_command("check_im_schema", stdout=result)
        self.assertIn("verified", result.getvalue())
