"""HK-30 T27–T51. Offline integration checks through public HTTP and domain services."""

from datetime import timedelta
from unittest.mock import patch
from uuid import uuid4
from zoneinfo import ZoneInfo

from django.test import TestCase, override_settings
from django.utils.timezone import now
from accounts.infrastructure.apns_provider import Result
from accounts.services.device_session_service import DeviceSessionService
from hiking_plans.models import Plan, Participant
from map_chat.models import Author, Room, Message, Inbox, TeamMember
from map_chat.relationships import lock_pair
from push_core.events import emit
from push_core.models import Clock, Delivery, Intent, Notice, Attempt, RateSlot
from push_core.payload import build
from push_core.policy import reserve_rate
from push_mobile import tests as mobile
from push_mobile.bridge import effective, endpoints, account_event
from push_mobile.models import Endpoint, Consent, Observation
from . import tests as admin
from .models import Change, Audit, Audience
from .tasks import batch

ZONE = "Asia/Shanghai"


@override_settings(APNS_TOPIC="test.push.mobile", PUSH_EXTERNAL_ENABLED=False)
class MobileAcceptance(TestCase):
    root = mobile.MobileContract.root
    setUp = mobile.MobileContract.setUp
    login = mobile.MobileContract.login
    call = mobile.MobileContract.call
    bind = mobile.MobileContract.bind
    notice = mobile.MobileContract.notice

    def pending(self):
        return Participant.objects.create(
            plan=Plan.objects.create(
                client_uuid=uuid4(), organizer=self.user, lifecycle="scheduled"
            ),
            user=self.peer,
            status="pending",
            requested_at=now(),
        )

    def room(self, size, *, team=False, mute=False, request=False, archived=False):
        if team:
            plan = Plan.objects.create(
                client_uuid=uuid4(),
                organizer=self.peer if archived else self.user,
                max_people=5,
                lifecycle="completed" if archived else "scheduled",
            )
            room, _ = Room.objects.update_or_create(
                type="team",
                plan=plan,
                defaults=dict(
                    state="archived" if archived else "open",
                    timezone=ZONE,
                    last_seq=size,
                ),
            )
            TeamMember.objects.update_or_create(
                user=self.user,
                room=room,
                defaults=dict(
                    membership_epoch=1,
                    visible_from_seq=1,
                    itinerary_revision=plan.itinerary_revision,
                    terminal_readable=archived,
                ),
            )
        else:
            pair = lock_pair(self.user, self.peer)
            if not request:
                pair.dialogue_opened_at = now()
                pair.save()
            room = Room.objects.create(
                type="direct", pair=pair, state="open", timezone=ZONE, last_seq=size
            )
            Inbox.objects.create(user=self.peer, room=room, folder="main")
        Inbox.objects.update_or_create(
            user=self.user,
            room=room,
            defaults=dict(folder="requests" if request else "main", muted=mute),
        )
        author, _ = Author.objects.get_or_create(room=room, user=self.peer)
        messages = [
            Message(
                room=room,
                author=author,
                client_message_id=uuid4(),
                kind="text",
                state="published",
                published_at=now(),
                publish_seq=i,
                expires_at=now() + timedelta(hours=2),
                body="HK30 验收消息",
            )
            for i in range(1, size + 1)
        ]
        Message.objects.bulk_create(messages)
        return room, messages

    def chat(self, msg):
        room = msg.room
        n = emit(
            "im." + room.type,
            user_id=self.user.pk,
            key=msg.uuid,
            source_type="chat",
            source_id=msg.uuid,
            meta={
                "room_id": str(room.uuid),
                "room_type": room.type,
                "publish_seq": msg.publish_seq,
                "membership_epoch": 1,
            },
        )
        return Delivery.objects.get(notice=n)

    def action(self, size=1):
        self.bind()
        room, msgs = self.room(size)
        d = self.chat(msgs[0 if size == 1 else -2])
        d.category = "HK_CHAT"
        d.status = "accepted"
        d.save()
        return room, d

    def enable_system(self):
        self.call(
            "preferences/", {"changes": {"topics": {"system": True}}}, "patch", rev=0
        )

    def test_t27_separate_unread_buckets(self):
        self.bind()
        self.enable_system()
        a, b = [self.room(4, team=True, archived=True)[0] for _ in range(2)]
        self.room(9, team=True, archived=True, mute=True)
        self.room(3, request=True)
        self.pending()
        self.notice()
        d = Delivery.objects.get(notice=self.notice())
        for room, n in [(None, 8), (a, 4), (b, 0)]:
            if room:
                Inbox.objects.filter(user=self.user, room=room).update(last_read_seq=4)
            page = self.call("sync/", {"mode": "bootstrap", "page_size": 1})
            self.assertTrue(page["has_more"])
            c = page["counters"]
            self.assertEqual(
                (c["chat_main"], c["requests"], c["service_unread"], c["pending"]),
                (n, 3, 2, 1),
            )
            self.assertEqual(
                build(d, effective(self.user.pk), {}, c)["aps"]["badge"], n
            )

    def test_t28_badge_opt_out_preserves_message_counts(self):
        self.bind()
        self.enable_system()
        room, _ = self.room(101)
        c = self.call("counters/", method="get")
        self.assertEqual(c["chat_main"], 101)
        self.call("preferences/", {"changes": {"badge_enabled": False}}, "patch", rev=1)
        d = Delivery.objects.get(notice=self.notice())
        self.assertNotIn(
            "badge",
            build(d, effective(self.user.id, endpoint=d.endpoint), {}, c)["aps"],
        )
        for upper in [100, 101]:
            Inbox.objects.filter(room=room, user=self.user).update(last_read_seq=upper)
            updated = self.call("counters/", method="get")
            self.assertGreater(int(updated["counter_rev"]), int(c["counter_rev"]))
            self.assertEqual(updated["chat_main"], 101 - upper)
            c = updated

    def test_t29_conditional_2000_and_stable_pagination(self):
        intents = [
            Intent(
                key=str(uuid4()),
                scene="system.announcement",
                source_type="service",
                source_id=str(uuid4()),
                expires_at=now() + timedelta(days=1),
            )
            for _ in range(2000)
        ]
        Intent.objects.bulk_create(intents)
        Clock.objects.create(user=self.user, seq=len(intents))
        Notice.objects.bulk_create(
            [
                Notice(
                    user=self.user,
                    intent=v,
                    group="system",
                    seq=i,
                    title="测试",
                    summary="测试",
                )
                for i, v in enumerate(intents, 1)
            ]
        )
        args = {"mode": "bootstrap", "page_size": 100}
        ids = set()
        for i in range(20):
            page = self.call("sync/", args)
            ids.update(x["id"] for x in page["items"])
            self.assertEqual(page["has_more"], i < 19)
            args = dict(mode="older", cursor=page["next_cursor"], page_size=100)
        self.assertEqual(len(ids), 2000)
        self.assertEqual(page["counters"]["service_unread"], 2000)
        self.call(
            "counters/",
            method="get",
            HTTP_IF_NONE_MATCH='"' + page["counters"]["counter_rev"] + '"',
            status=304,
        )
        self.assertFalse(
            self.call("sync/", dict(mode="delta", cursor=page["delta_cursor"]))["items"]
        )

    def test_t30_cursor_reset_delta_and_read_retry(self):
        old = self.notice()
        second = self.notice()
        self.call("sync/", dict(mode="delta", cursor="stale"), status=410)
        page = self.call("sync/", dict(mode="bootstrap", page_size=1))
        added = self.notice()
        self.assertEqual(page["items"][0]["id"], str(second.pk))
        older = self.call("sync/", dict(mode="older", cursor=page["next_cursor"]))
        self.assertEqual([i["id"] for i in older["items"]], [str(old.pk)])
        delta = self.call("sync/", dict(mode="delta", cursor=older["delta_cursor"]))
        self.assertEqual([i["id"] for i in delta["items"]], [str(added.pk)])
        key = str(uuid4())
        for _ in range(2):
            self.call("read/", dict(ids=[str(old.pk)]), key=key)
        self.assertEqual(self.call("counters/", method="get")["service_unread"], 2)

    def test_t31_snapshot_scopes_read_to_six(self):
        pending = self.pending()
        self.notice()

        def trip():
            return emit(
                "plan.confirmed",
                user_id=self.user.id,
                source_type="plan",
                source_id=pending.plan.uuid,
                key=uuid4(),
            )

        for _ in range(6):
            trip()
        page = self.call("sync/", dict(mode="bootstrap", group="trip", page_size=1))
        new = trip()
        r = self.call("read/", {"snapshot": page["snapshot"]})
        self.assertEqual(r["updated"], 6)
        self.assertEqual(
            (r["counters"]["pending"], r["counters"]["service_unread"]), (1, 2)
        )
        self.assertTrue(Notice.objects.filter(pk=new.pk, read_at=None).exists())

    def test_t32_undo_boundary(self):
        n = self.notice()
        path = f"items/{n.pk}/visibility/"
        for seconds, expected in [(4, 200), (6, 410)]:
            n.refresh_from_db()
            reply = self.call(path, dict(hidden=True, revision=str(n.revision)))
            n.refresh_from_db()
            with patch(
                "push_mobile.inbox.now",
                return_value=n.hidden_at + timedelta(seconds=seconds),
            ):
                self.call(
                    path,
                    dict(
                        hidden=False,
                        revision=reply["revision"],
                        undo_ref=reply["undo_ref"],
                    ),
                    status=expected,
                )
            n.refresh_from_db()
            self.assertEqual(bool(n.hidden_at), expected == 410)
            self.assertIsNone(n.read_at)
            self.assertTrue(Intent.objects.filter(pk=n.intent_id).exists())

    def test_t33_stale_preference_retry_does_not_clobber(self):
        original = self.api
        quiet = dict(enabled=True, start="22:00", end="08:00", zone=ZONE)
        self.login(self.user, str(uuid4()))
        self.call("preferences/", {"changes": {"push_enabled": False}}, "patch", rev=0)
        self.api = original
        update = {"changes": {"quiet": quiet}}
        self.call("preferences/", update, "patch", rev=0, status=412)
        self.assertFalse(effective(self.user.id)["quiet"]["enabled"])
        self.call("preferences/", update, "patch", rev=1)
        prefs = effective(self.user.id)
        self.assertFalse(prefs["push_enabled"])
        self.assertEqual(prefs["quiet"], quiet)

    def test_t34_quiet_hours_no_catch_up(self):
        self.bind()
        quiet = dict(enabled=True, start="22:00", end="08:00", zone=ZONE)
        self.call(
            "preferences/",
            {"changes": {"quiet": quiet, "topics": {"system": True}}},
            "patch",
            rev=0,
        )
        for h, m, expected in [
            (21, 59, "waiting"),
            (22, 0, "suppressed"),
            (7, 59, "suppressed"),
            (8, 0, "waiting"),
        ]:
            stamp = now().astimezone(ZoneInfo(ZONE)).replace(hour=h, minute=m)
            if h < 10:
                stamp += timedelta(days=1)
            with patch("push_core.events.now", return_value=stamp):
                row = Delivery.objects.get(notice=self.notice())
            self.assertEqual(row.status, expected)
        self.assertEqual(
            Delivery.objects.filter(status="suppressed", reason="quiet_hours").count(),
            2,
        )

    def test_t36_security_and_otp_channel_separation(self):
        self.bind()
        self.call("preferences/", {"changes": {"push_enabled": False}}, "patch", rev=0)
        for scene in (
            "account.security",
            "account.deactivation",
            "system.announcement",
        ):
            account_event(self.user.pk, scene, uuid4())
        for scene in ("account.phone_otp", "account.email_otp"):
            with self.assertRaises(ValueError):
                account_event(self.user.pk, scene, uuid4())
        self.assertEqual(Notice.objects.filter(group="system").count(), 3)
        self.assertEqual(Delivery.objects.filter(status="suppressed").count(), 3)
        self.assertFalse(Intent.objects.filter(scene__contains="otp").exists())

    def test_t39_merge_team_preserves_invite_and_partial_reads(self):
        self.bind()
        room, messages = self.room(20, team=True)
        for msg in messages:
            self.chat(msg)
        invitation = emit(
            "outing.invited",
            key=uuid4(),
            user_id=self.user.pk,
            source_type="invite",
            source_id=uuid4(),
            meta={"state": "pending"},
        )
        self.assertEqual(Delivery.objects.filter(status="superseded").count(), 19)
        self.assertEqual(
            Delivery.objects.filter(status="waiting", notice=invitation).count(), 1
        )
        self.assertEqual(self.call("counters/", method="get")["chat_main"], 20)
        Inbox.objects.filter(user=self.user, room=room).update(last_read_seq=10)
        self.assertEqual(self.call("counters/", method="get")["chat_main"], 10)
        final = Delivery.objects.get(status="waiting", notice__group="chat")
        self.assertEqual(final.notice.intent.meta["publish_seq"], 20)

    def test_t40_read_bound_replayed(self):
        room, d = self.action(51)
        for _ in range(2):
            self.call("actions/", dict(action_ref=d.action_ref, action="read"))
        self.assertEqual(Inbox.objects.get(user=self.user, room=room).last_read_seq, 50)
        self.assertEqual(self.call("counters/", method="get")["chat_main"], 1)

    def test_t41_recover_reply_after_lost_response(self):
        room, d = self.action()
        body = dict(
            action_ref=d.action_ref,
            action="reply",
            text="收到",
            client_message_id=str(uuid4()),
        )
        key = str(uuid4())
        first = self.call("actions/", body, key=key)
        for retry in [key, str(uuid4())]:
            again = self.call("actions/", body, key=retry)
            self.assertEqual(first["operation_id"], again["operation_id"])
        self.call("actions/" + first["operation_id"] + "/", method="get")
        self.assertEqual(
            Message.objects.filter(
                room=room, client_message_id=body["client_message_id"]
            ).count(),
            1,
        )

    def test_t42_invalid_and_expired_actions_have_no_side_effects(self):
        room, d = self.action()
        for text, code in [("  ", 422), ("晴" * 501, 422), ("过期", 410)]:
            if code == 410:
                Delivery.objects.filter(pk=d.pk).update(
                    created_at=now() - timedelta(minutes=16)
                )
            reply = self.call(
                "actions/",
                dict(
                    action_ref=d.action_ref,
                    action="reply",
                    text=text,
                    client_message_id=str(uuid4()),
                ),
                status=code,
            )
            self.assertNotIn(text, str(reply))
        self.assertEqual(Message.objects.filter(room=room).count(), 1)
        self.assertEqual(Delivery.objects.count(), 1)

    def test_t42_revoked_member_old_action_fails_closed(self):
        self.bind()
        room, messages = self.room(1, team=True)
        d = self.chat(messages[0])
        d.category = "HK_READ"
        d.status = "accepted"
        d.save()
        TeamMember.objects.filter(room=room, user=self.user).update(revoked_at=now())
        self.call("actions/", dict(action_ref=d.action_ref, action="read"), status=404)
        self.assertEqual(Inbox.objects.get(room=room, user=self.user).last_read_seq, 0)
        self.assertEqual(Delivery.objects.count(), 1)

    def test_t43_two_devices_read_then_disable(self):
        self.bind()
        self.enable_system()
        original = self.api
        install = str(uuid4())
        self.login(self.user, install)
        self.payload.update(installation_id=install, token_hex="ccdd" * 16)
        other = self.bind()
        before = self.notice()
        self.assertEqual(
            Delivery.objects.filter(notice=before, status="waiting").count(), 2
        )
        self.api = original
        self.call("read/", dict(ids=[str(before.id)]))
        self.assertEqual(
            Delivery.objects.filter(notice=before, status="cancelled").count(), 2
        )
        after = self.notice()
        self.call(
            "devices/" + other["endpoint_id"] + "/",
            method="delete",
            rev=other["binding_rev"],
        )
        self.assertEqual(str(endpoints(self.user.pk).get().installation_id), self.id)
        self.assertEqual(
            Delivery.objects.filter(notice=after, status="waiting").count(), 1
        )

    def test_t44_mutual_replay_and_profile(self):
        from hiking_routes.models import HikingFollow, HikingProfile
        from push_core.sources import follow

        HikingFollow.objects.create(follower=self.user, target=self.peer)
        event = HikingFollow.objects.create(follower=self.peer, target=self.user)
        follow(event)
        follow(event)
        n = Notice.objects.get(user=self.user)
        self.assertEqual(n.intent.scene, "social.mutual")
        dest = self.call(
            "resolve/",
            dict(route_ref=n.route_ref, intent="open", installation_id=self.id),
        )
        self.assertEqual(
            dest["target"]["id"],
            str(HikingProfile.objects.get(user=self.peer).public_id),
        )

        from map_chat.models import Deny
        from push_core.policy import permitted

        Deny.objects.create(actor=self.user, target=self.peer)
        self.assertTrue(permitted(n)[0])
        self.call(
            "resolve/",
            dict(route_ref=n.route_ref, intent="open", installation_id=self.id),
            status=404,
        )

    @override_settings(PUSH_EXTERNAL_ENABLED=True)
    @patch("accounts.infrastructure.apns_provider.APNsProvider.send")
    def test_t50_worker_stop_at_expiry_and_no_retry_after_413(self, send):
        from push_core.dispatch import process, retry

        self.bind()
        self.enable_system()
        send.side_effect = [
            Result(429, "TooManyRequests"),
            Result(503, "ServiceUnavailable"),
            Result(413, "PayloadTooLarge"),
        ]
        first = Delivery.objects.get(notice=self.notice())
        before = now()
        self.assertTrue(process(first.pk))
        first.refresh_from_db()
        self.assertEqual(first.status, "retry_wait")
        self.assertGreaterEqual(first.next_at, before + timedelta(seconds=30))
        self.assertFalse(process(first.pk))
        Intent.objects.filter(pk=first.notice.intent_id).update(
            expires_at=first.next_at + timedelta(minutes=1)
        )
        with patch("push_core.dispatch.now", return_value=first.next_at):
            self.assertTrue(process(first.pk))
        first.refresh_from_db()
        self.assertEqual(first.status, "expired")
        self.assertFalse(retry(first.pk))
        second = Delivery.objects.get(notice=self.notice())
        self.assertTrue(process(second.pk))
        second.refresh_from_db()
        self.assertEqual(second.status, "failed")
        self.assertFalse(retry(second.pk))
        with patch("push_core.dispatch.now", return_value=now() + timedelta(days=1)):
            self.assertFalse(process(first.pk))
            self.assertFalse(process(second.pk))
        self.assertEqual(send.call_count, 3)

    def test_t45_topic_and_frequency(self):
        Consent.objects.create(user=self.user, topic="route", granted=True)

        def send(topic):
            return emit(
                "operation." + topic,
                user_id=self.user.pk,
                key=uuid4(),
                source_type="campaign",
                source_id=uuid4(),
            )

        self.assertIsNone(send("campaign"))
        prefs = effective(self.user.pk)
        self.assertTrue(reserve_rate(send("route"), prefs))
        self.assertFalse(reserve_rate(send("route"), prefs))
        RateSlot.objects.update(created_at=now() - timedelta(days=1))
        self.assertTrue(reserve_rate(send("route"), prefs))
        RateSlot.objects.update(created_at=now() - timedelta(days=2))
        self.assertFalse(reserve_rate(send("route"), prefs))
        Consent.objects.update(granted=False)
        self.assertIsNone(send("route"))


@override_settings(
    APNS_TOPIC="cn.zhaodk.DreamHua",
    PUSH_ENVIRONMENT="sandbox",
    PUSH_EXTERNAL_ENABLED=False,
    PUSH_PROBE_WHITELIST={},
)
class ConsoleAcceptance(TestCase):
    setUp = admin.AdminFlow.setUp
    call = admin.AdminFlow.call
    approve = admin.AdminFlow.approve
    submit = admin.AdminFlow.submit
    publish = admin.AdminFlow.publish

    def export(self, report, filters=None):
        ref = self.approve(
            dict(
                target_type="export",
                report=report,
                ticket=self.ticket,
                filters=filters or {},
            )
        )
        row = self.call("M35", dict(approval_ref=ref))
        key = self.call("M36", ref=row["export_id"])["download_ref"]
        return row["export_id"], key

    def people(self, size):
        yield self.member, self.ep
        for i in range(1, size):
            user = admin.User.objects.create_user(username=f"hk30-{i}")
            installation = uuid4()
            session = DeviceSessionService.activate_session_on_login(
                user=user, bundle_id=self.ep.topic, device_id=str(installation)
            )
            ep = Endpoint.objects.create(
                user=user,
                session=session,
                installation_id=installation,
                topic=self.ep.topic,
                environment="sandbox",
                permission="authorized",
                token_cipher="test",
                token_hmac=str(uuid4()),
                lease_until=now() + timedelta(days=2),
                binding_rev=1,
                token_generation=1,
                active=True,
            )
            yield user, ep

    def test_t35_sensitive_message_not_in_control_plane(self):
        secret = (
            "秦小花 13800138000 30.123456,120.987654 https://example.invalid/private"
        )
        pair = lock_pair(self.user, self.member)
        room = Room.objects.create(
            pair=pair, type="direct", state="open", timezone=ZONE, last_seq=1
        )
        author = Author.objects.create(room=room, user=self.user)
        msg = Message.objects.create(
            room=room,
            author=author,
            client_message_id=uuid4(),
            kind="text",
            body=secret,
            state="published",
            published_at=now(),
            publish_seq=1,
            expires_at=now() + timedelta(hours=1),
        )
        n = emit(
            "im.direct",
            user_id=self.member.pk,
            key=msg.uuid,
            source_type="chat",
            source_id=msg.uuid,
            meta=dict(room_id=str(room.uuid), room_type="direct", publish_seq=1),
        )
        d = Delivery.objects.get(notice=n)
        payload = build(
            d, dict(preview="generic"), dict(title="无关模板", body="有消息"), {}
        )
        self.assertEqual(
            payload["aps"]["alert"], dict(title="徒步", body="你有一条新消息")
        )
        d.status = "failed"
        d.reason = secret
        d.save()
        Attempt.objects.create(
            delivery=d, number=1, code=413, reason=secret, apns_id=uuid4()
        )
        self.call("M16", dict(self.base, body=secret), status=422)
        tpl = self.call("M16", dict(self.base, scene="im.direct"))
        ref, key = self.export("deliveries")
        result = [
            payload,
            self.call("M05"),
            self.call("M06", ref=n.intent_id),
            self.call("M07", ref="apns"),
            self.call("M08", ref=d.pk),
            self.call("M11"),
            self.call("M18", dict(draft_id=tpl["id"])),
            self.call("M33"),
            self.call("M34"),
            self.call("M36", ref=ref, HTTP_X_DOWNLOAD_REF=key),
            list(Intent.objects.values()),
            list(Notice.objects.values()),
        ]
        for word in secret.split():
            self.assertNotIn(word, str(result))

    def test_t37_review_is_immutable(self):
        for text in ["{phone}", "山" * 91, "{category}" * 30]:
            self.call("M16", dict(self.base, body=text), status=422)
        row = self.call("M16", self.base)
        approval = self.submit(row)
        self.call(
            "M17",
            dict(fields={"body": "未审核改动"}),
            row["id"],
            HTTP_IF_MATCH='"1"',
            status=404,
        )
        new = self.call("M16", dict(self.base, body="重新送审"))
        self.call(
            "M21",
            dict(
                approval_ref=approval, digest=new["digest"], rollout=100, previous_rev=1
            ),
            new["id"],
            status=409,
        )
        self.assertEqual(
            Change.objects.get(pk=row["id"]).document["body"], self.base["body"]
        )
        self.assertFalse(Delivery.objects.exists())

    def test_t38_rollback_binds_source_and_active_version(self):
        first = self.publish(self.call("M16", self.base))
        second = self.call("M16", dict(self.base, body="灰度更新"))
        ref = self.submit(second)
        args = dict(
            approval_ref=ref, digest=second["digest"], rollout=5, previous_rev=1
        )
        self.call("M21", args, second["id"], status=412)
        self.call("M21", dict(args, previous_rev=2), second["id"])
        rollback = self.approve(dict(target_type="rollback", target_id=first["id"]))
        args = dict(source_version=first["id"], approval_ref=rollback)
        self.call("M22", args, first["id"], status=409)
        result = self.call("M22", args, second["id"])
        self.assertEqual(result["digest"], first["digest"])
        self.assertNotIn(result["id"], [first["id"], second["id"]])
        self.assertFalse(Delivery.objects.exists())

    def audience(self, size):
        members = [u for u, _ in self.people(size)]
        Consent.objects.bulk_create(
            [Consent(user=u, topic="campaign", granted=True) for u in members]
        )
        when = admin.campaign_time()
        template = self.publish(self.call("M16", self.base))
        args = dict(topic="campaign", schedule=when.isoformat())
        aud = self.call("M28", args)
        self.assertEqual(aud["eligible"], size)
        snapshot = self.call(
            "M29",
            dict(
                estimate_id=aud["estimate_id"],
                topic="campaign",
                filter_hash=aud["filter_hash"],
            ),
        )
        doc = dict(
            name="跨端验收",
            schedule=args["schedule"],
            snapshot_id=snapshot["snapshot_id"],
            template_rev=template["id"],
            budget=dict(accounts=size, requests=size),
        )
        return doc, when, members

    def test_t46_120_recipients_unsubscribe_pause_resume_terminate(self):
        doc, when, members = self.audience(120)
        draft = self.call("M31", doc)
        approval = self.submit(draft)
        Consent.objects.filter(user__in=members[:8]).update(granted=False)
        start = dict(
            action="start",
            expected_rev=draft["revision"],
            reason=self.reason,
            approval_ref=approval,
        )
        ref = draft["id"]
        self.call("M32", start, ref)
        self.call("M32", start, ref, status=409)
        with patch("push_core.events.now", return_value=when):
            batch(ref, when)
        processed = self.call("M38", ref=ref)
        self.assertEqual(processed["processed"], 50)
        self.assertFalse(Notice.objects.filter(user__in=members[:8]).exists())
        count = Notice.objects.count()
        self.assertTrue(42 <= count <= 50)
        first = Delivery.objects.filter(status="waiting").first()
        self.assertIsNotNone(first)
        first.status = "accepted"
        first.accepted_at = when
        first.save()

        def command(action, row):
            return self.call(
                "M32",
                dict(action=action, reason=self.reason, expected_rev=row["revision"]),
                ref,
            )

        paused = command("pause", processed)
        batch(ref, when + timedelta(seconds=6))
        self.assertEqual(Notice.objects.count(), count)
        resumed = command("resume", paused)
        command("terminate", resumed)
        batch(ref, when + timedelta(seconds=12))
        self.assertEqual(Notice.objects.count(), count)
        self.assertFalse(Delivery.objects.filter(status="waiting").exists())
        final = self.call("M38", ref=ref)
        self.assertIn({"status": "accepted", "count": 1}, final["totals"])
        self.call("M32", start, ref, status=409)

    def test_t46_resume_to_complete_does_not_duplicate(self):
        doc, when, members = self.audience(120)
        draft = self.call("M31", doc)
        ref = draft["id"]
        approval = self.submit(draft)
        Consent.objects.filter(user__in=members[:8]).update(granted=False)
        self.call(
            "M32",
            dict(
                action="start",
                expected_rev=draft["revision"],
                reason=self.reason,
                approval_ref=approval,
            ),
            ref,
        )
        with patch("push_core.events.now", return_value=when):
            for seconds in (0, 1, 6, 11):
                batch(ref, when + timedelta(seconds=seconds))
        end = self.call("M38", ref=ref)
        self.assertEqual(
            (end["status"], end["processed"], end["excluded"]), ("completed", 120, 8)
        )
        self.assertEqual(Notice.objects.count(), 112)
        self.assertEqual(Notice.objects.values("user").distinct().count(), 112)

    def test_t47_expired_snapshot_and_budget_tampering(self):
        doc, _, _ = self.audience(1)
        draft = self.call("M31", doc)
        ref = draft["id"]
        approval = self.submit(draft)
        command = dict(
            action="start",
            expected_rev=draft["revision"],
            reason=self.reason,
            approval_ref=approval,
        )
        self.call(
            "M32", dict(command, budget=dict(accounts=2, requests=2)), ref, status=422
        )
        Audience.objects.update(expires_at=now() - timedelta(seconds=1))
        self.call("M31", doc, status=404)
        self.call("M32", command, ref, status=409)
        self.assertFalse(Delivery.objects.exists())
        self.assertFalse(
            Audit.objects.filter(result__gte=400).filter(reason="").exists()
        )

    def test_t48_funnel_and_small_cell_export(self):
        stamp = now() - timedelta(hours=25)
        for i, (user, ep) in enumerate(self.people(100)):
            scene = "im.direct" if i < 90 else "im.team"
            n = emit(
                scene,
                user_id=user.pk,
                key=uuid4(),
                source_type="chat",
                source_id=uuid4(),
            )
            d = Delivery.objects.get(notice=n)
            d.created_at = stamp
            d.status = "accepted" if i < 90 else ("failed" if i < 95 else "unknown")
            d.accepted_at = stamp if i < 90 else None
            d.save()
            Attempt.objects.create(
                delivery=d,
                number=1,
                code=200 if i < 90 else (413 if i < 95 else 0),
                apns_id=uuid4(),
                created_at=stamp,
            )
            if i < 20:
                Observation.objects.create(
                    event_id=uuid4(),
                    notice=n,
                    endpoint=ep,
                    user=user,
                    kind="foreground_presented",
                    at=stamp + timedelta(minutes=1),
                )
        filters = {"from": (now() - timedelta(days=2)).isoformat()}
        r = self.call("M33", filters)
        self.assertEqual(r["denominators"], dict(success=90, total=100))
        self.assertEqual((r["acceptance"], r["presented"], r["matured"]), (0.9, 20, 90))
        self.assertNotIn("delivered", r)
        self.assertEqual(len(r["series"]), 1)
        self.assertEqual(r["series"][0]["accounts"], 100)
        self.assertFalse(self.call("M33", dict(filters, scene="im.team"))["series"])
        export, key = self.export("analytics", {"days": 7})
        csv = self.call("M36", ref=export, HTTP_X_DOWNLOAD_REF=key)["csv"]
        self.assertIn("合并分组,100,100,90,5", csv)
        self.assertNotIn("im.team", csv)
        self.assertNotIn("im.direct", csv)

    def test_t49_reference_rechecks_authorization_and_expiry(self):
        ref, key = self.export("audit")
        self.call("M36", ref=ref, actor=self.other, HTTP_X_DOWNLOAD_REF=key, status=404)
        self.user.is_superuser = False
        self.user.save()
        self.call("M36", ref=ref, HTTP_X_DOWNLOAD_REF=key, status=403)
        self.user.is_superuser = True
        self.user.save()
        Change.objects.filter(pk=ref).update(expires_at=now() - timedelta(seconds=1))
        self.call("M36", ref=ref, HTTP_X_DOWNLOAD_REF=key, status=410)
        self.assertEqual(
            Audit.objects.filter(
                action="export.read", result__in=[404, 403, 410]
            ).count(),
            3,
        )
        self.assertNotIn(key, str(list(Audit.objects.values())))

    def test_t50_retry_intervals_and_gate(self):
        from push_core.dispatch import outcome
        from .bridge import decision

        for result, delays in [
            (Result(429, "TooManyRequests"), [30, 90, 270]),
            (Result(503, "ServiceUnavailable"), [900, 1800, 3600]),
        ]:
            for n, delay in enumerate(delays, 1):
                self.assertEqual(outcome(result, n), ("retry_wait", delay))
            self.assertEqual(outcome(result, 4), ("failed", 0))
        self.assertEqual(outcome(Result(413, "PayloadTooLarge"), 1), ("failed", 0))
        self.call(
            "M10", dict(expected_rev=1, enabled=False, reason=self.reason), "apns"
        )
        items = []
        for scene in ["plan.confirmed", "im.direct"]:
            n = emit(
                scene,
                user_id=self.member.pk,
                key=uuid4(),
                source_type="chat" if scene == "im.direct" else "plan",
                source_id=uuid4(),
            )
            d = Delivery.objects.get(notice=n)
            self.assertEqual(decision(d)["deny"], "gate_closed")
            items.append(d)
        self.assertEqual(Notice.objects.count(), 2)
        self.call("M10", dict(expected_rev=2, enabled=True, reason=self.reason), "apns")
        with patch(
            "push_admin.bridge.timezone.now", return_value=now() + timedelta(days=7)
        ):
            for d in items:
                self.assertEqual(decision(d)["deny"], "policy_expired")

    def test_t51_rbac_roles_environment_and_retry(self):
        from backoffice.rbac import bootstrap_admin_permissions
        from backoffice.models import (
            AdminRole,
            AdminRolePermission,
            AdminPermission,
            AdminUserRole,
        )

        bootstrap_admin_permissions()
        for i, (name, permissions) in enumerate(
            [
                ("客服", ["sandbox", "delivery.read"]),
                ("沙盒测试", ["sandbox", "channel.read", "probe.create"]),
                ("生产值班", ["production", "delivery.read", "delivery.retry"]),
            ]
        ):
            person = admin.User.objects.create_user(username=f"role-{i}", is_staff=True)
            role = AdminRole.objects.create(name=name, code=f"role-{i}")
            AdminUserRole.objects.create(user=person, role=role)
            for permission in permissions:
                AdminRolePermission.objects.create(
                    role=role,
                    permission=AdminPermission.objects.get(
                        code="notification." + permission
                    ),
                )
            self.call("M09", ref=uuid4(), actor=person, status=403)
            self.call("M07", ref="apns", actor=person, status=200 if i == 0 else 403)
            self.call(
                "M07", dict(env="production"), ref="apns", actor=person, status=403
            )
            with override_settings(PUSH_ENVIRONMENT="production"):
                self.call(
                    "M07",
                    dict(env="production"),
                    ref="apns",
                    actor=person,
                    status=200 if i == 2 else 403,
                )
                self.call(
                    "M09", dict(env="production"), ref=uuid4(), actor=person, status=403
                )
        self.assertEqual(
            Audit.objects.filter(action="delivery.retry", result=403).count(), 6
        )


class PrivateLogs(TestCase):
    def test_t35_redact_serialized_bodies_headers_and_raw_routes(self):
        from django.http import JsonResponse
        from django.test import RequestFactory
        from common.middleware import request_logging_middleware as middleware

        factory = RequestFactory()
        for path in [
            "/api/admin/v1/auth/login/",
            "/api/admin/v1/auth/login",
            "/api/admin/v1/users/99/detail/",
            "/api/admin/v1/notification-center/exports/private-canary/",
            "/api/v1/accounts/identity-verification/verify/",
            "/api/v1/auth/phone/web/otp/verify/",
            "/api/v1/device/register/",
            "/api/v1/notifications/actions/private-canary/",
            "/api/v1/hiking/map-chat/rooms/1/messages/",
        ]:
            for status, content_type, body in [
                (200, "application/json", '{"text":"private-canary"}'),
                (401, "application/json", '{"password":"private-canary"'),
                (403, "application/x-www-form-urlencoded", "password=private-canary"),
            ]:
                with self.subTest(path=path, status=status):
                    req = factory.post(
                        path,
                        body,
                        content_type=content_type,
                        HTTP_AUTHORIZATION="Bearer private-canary",
                        HTTP_X_DOWNLOAD_REF="private-canary",
                    )
                    response = JsonResponse(
                        dict(detail="private-canary"), status=status
                    )
                    response["Set-Cookie"] = "secret=private-canary"
                    with patch.object(middleware, "API_IO_ENABLED", True), patch.object(
                        middleware, "io_logger"
                    ) as logs, patch.object(middleware, "logger") as summary:
                        self.assertIs(
                            middleware.RequestLoggingMiddleware(lambda _: response)(
                                req
                            ),
                            response,
                        )
                    self.assertTrue(logs.mock_calls)
                    self.assertNotIn(
                        "private-canary", repr([logs.mock_calls, summary.mock_calls])
                    )

    def test_t35_redact_credentials_even_on_other_paths(self):
        from common.middleware.request_logging_middleware import _headers_for_log

        data = _headers_for_log(
            {
                k: "private-canary"
                for k in (
                    "X-Download-Ref",
                    "Cookie",
                    "Authorization",
                    "X-Device-Token",
                    "X-CSRFToken",
                    "Location",
                    "Referer",
                    "Set-Cookie",
                )
            }
        )
        self.assertNotIn("private-canary", str(data))

    def test_t35_real_admin_login_failure_never_audits_input(self):
        from backoffice.models import AdminAuditLog
        from common.middleware import request_logging_middleware as middleware
        from rest_framework.test import APIClient

        with patch.object(middleware, "API_IO_ENABLED", True), patch.object(
            middleware, "io_logger"
        ) as logs:
            result = APIClient().post(
                "/api/admin/v1/auth/login/",
                {
                    "username": "failed-login",
                    "password": "private-canary",
                    "nested": {"unknown": "private-canary"},
                },
                format="json",
            )
        self.assertEqual(result.status_code, 401)
        self.assertNotIn("private-canary", repr(logs.mock_calls))
        entry = AdminAuditLog.objects.get(action="admin.login.failed")
        self.assertEqual(entry.status_code, 401)
        self.assertIsNone(entry.request_payload)
        self.assertIsNone(entry.response_payload)
