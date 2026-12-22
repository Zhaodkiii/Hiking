"""Actual chat commands drive read and eligibility outcomes; APNs is always mocked."""

from datetime import timedelta

from django.test import TestCase, override_settings
from django.utils.timezone import now

from map_chat.models import Inbox, Message, Room, TeamMember
from map_chat.test_chat import Base, text
from push_core.models import Delivery, Notice

from . import test_cross_device


@override_settings(PUSH_EXTERNAL_ENABLED=True, IM_TRAIL_TEAMS=True)
class ReadProjection(test_cross_device._Mobile, Base, TestCase):
    dm = test_cross_device.MobileJourney.dm
    team = test_cross_device.MobileJourney.team

    def setUp(self):
        super().setUp()
        self.isolate()
        self.mobile = self.session(self.b)
        self.reg = self.bind(self.mobile)

    def read(self, room, user, seq):
        self.login(user)
        self.call(f"rooms/{room.uuid}/me/", {"read_through": str(seq)}, "patch")

    def send(self, path):
        msg = self.call(path, text(), status=201)
        return Notice.objects.get(intent__source_id=msg["message_id"])

    def test_closed_remote_channel_does_not_drop_unread_or_claim_read(self):
        room, path = self.dm()
        other = self.session(self.a)
        self.permission(other, 1, "notDetermined")
        self.login(self.b)
        first = self.send(path)
        self.assertEqual(Delivery.objects.get(notice=first).reason, "no_endpoint")
        self.read(room, self.a, 1)
        first.refresh_from_db()
        self.assertIsNotNone(first.read_at)
        second = self.send(path)
        self.u(
            self.mobile,
            "claims/",
            {
                "events": [str(second.pk)],
                "foreground_epoch": self.reg["binding_rev"],
                "presentation": "banner",
            },
        )
        second.refresh_from_db()
        self.assertIsNone(second.read_at)
        self.read(room, self.b, 2)
        second.refresh_from_db()
        stamp = second.read_at
        self.assertIsNotNone(stamp)
        self.assertEqual(Delivery.objects.get(notice=second).status, "claimed")
        self.login(self.a)
        with override_settings(PUSH_EXTERNAL_ENABLED=False):
            for _ in range(2):
                self.send(path)
                self.drain()
            info = self.u(self.mobile, "diagnostics/", method="get")
            self.assertTrue(info["binding_ready"])
            self.assertFalse(info["readiness"])
            self.assertEqual(info["reason"], "channel_disabled")
        self.outgoing.assert_not_called()
        self.assertEqual(
            Delivery.objects.filter(
                status="suppressed", reason="channel_disabled"
            ).count(),
            2,
        )
        self.assertEqual(Inbox.objects.get(user=self.b, room=room).last_read_seq, 2)
        self.assertEqual(Notice.objects.filter(user=self.b, read_at=None).count(), 2)
        self.assertEqual(self.u(self.mobile, "counters/", method="get")["chat_main"], 2)
        self.read(room, self.b, 4)
        self.read(room, self.b, 2)
        second.refresh_from_db()
        self.assertEqual(stamp, second.read_at)
        self.assertEqual(Notice.objects.filter(read_at=None).count(), 0)
        self.assertEqual(self.u(self.mobile, "counters/", method="get")["chat_main"], 0)
        self.drain()
        self.outgoing.assert_not_called()

    def test_withdraw_latest_cannot_restore_already_read_merged_notification(self):
        room, path = self.dm()
        notices = [self.send(path) for _ in range(3)]
        self.assertEqual(Delivery.objects.get(notice=notices[1]).status, "superseded")
        self.read(room, self.b, 2)
        self.login(self.a)
        self.call(path + notices[2].intent.source_id + "/", method="delete")
        self.drain()
        self.outgoing.assert_not_called()
        self.assertEqual(Notice.objects.filter(read_at__isnull=False).count(), 2)
        self.assertEqual(Delivery.objects.filter(reason="read_elsewhere").count(), 2)
        self.assertFalse(Delivery.objects.filter(status="waiting").exists())

    def test_team_read_only_matches_visible_current_membership_epoch(self):
        _, team = self.team()
        path = "rooms/" + team["room_id"] + "/messages/"
        room = Room.objects.get(uuid=team["room_id"])
        member = TeamMember.objects.get(room=room, user=self.b)
        old = self.send(path)
        member.membership_epoch += 1
        member.save(update_fields=["membership_epoch"])
        hidden = self.send(path)
        expired = self.send(path)
        latest = self.send(path)
        Message.objects.filter(uuid=expired.intent.source_id).update(
            expires_at=now() - timedelta(hours=1)
        )
        member.visible_from_seq = expired.intent.meta["publish_seq"]
        member.save(update_fields=["visible_from_seq"])
        self.read(room, self.b, latest.intent.meta["publish_seq"])
        for row in (old, hidden, expired):
            row.refresh_from_db()
            self.assertIsNone(row.read_at)
        latest.refresh_from_db()
        self.assertIsNotNone(latest.read_at)
        self.assertFalse(
            Notice.objects.filter(group="trip", read_at__isnull=False).exists()
        )

    def test_request_reads_are_not_service_reads(self):
        room, path = self.dm(unlocked=False)
        n = self.send(path)
        self.assertEqual(n.group, "requests")
        self.assertEqual(
            self.u(self.mobile, "read/", {"ids": [str(n.pk)]})["updated"], 0
        )
        self.read(room, self.b, 1)
        n.refresh_from_db()
        self.assertIsNotNone(n.read_at)
        self.assertEqual(self.u(self.mobile, "counters/", method="get")["requests"], 0)
