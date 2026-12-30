"""Full-stack API checks, using isolated test settings and no external transport."""

from datetime import timedelta
from uuid import uuid4

from django.conf import settings
from django.contrib.auth import get_user_model
from django.core.cache import caches
from django.test import TestCase, override_settings
from django.utils.timezone import now
from rest_framework.test import APIClient

from accounts.services.device_session_service import DeviceSessionService
from hiking_plans.models import Plan
from map_chat.models import Author, Inbox, Message, Room
from push_core.events import emit
from push_core.models import Delivery, Notice

from .bridge import decrypt_token, effective, endpoints, erase_account, invalidate
from .models import Command, ConsentEvent, Endpoint, Observation


@override_settings(APNS_TOPIC="test.push.mobile")
class MobileContract(TestCase):
    root = "/api/v1/notifications/"

    def setUp(self):
        from django.core.cache.backends.locmem import LocMemCache

        self.assertIsInstance(caches["map_chat"], LocMemCache)
        caches["map_chat"].clear()
        self.user = get_user_model().objects.create_user(username="mobile")
        self.peer = get_user_model().objects.create_user(username="peer")
        self.id = str(uuid4())
        self.login(self.user, self.id)
        self.info = {
            "permission": "authorized",
            "registration_rev": "1",
            "capabilities": {
                "alert": "enabled",
                "sound": "enabled",
                "badge": "enabled",
            },
        }
        self.payload = dict(
            **self.info,
            installation_id=self.id,
            environment="sandbox",
            token_hex="aabb" * 16,
            topic=settings.APNS_TOPIC,
            client_build="101",
        )

    def login(self, user, device):
        self.api = APIClient()
        self.auth = DeviceSessionService.activate_and_issue_tokens(
            user=user, bundle_id=settings.APNS_TOPIC, device_id=device
        )
        self.api.credentials(HTTP_AUTHORIZATION="Bearer " + self.auth["access_token"])

    def call(
        self, path, body=None, method="post", status=200, rev=None, key=None, **kw
    ):
        if rev is not None:
            kw["HTTP_IF_MATCH"] = f'"{rev}"'
        response = getattr(self.api, method)(
            self.root + path,
            body,
            format="json",
            HTTP_IDEMPOTENCY_KEY=str(key or uuid4()),
            **kw,
        )
        self.assertEqual(response.status_code, status, getattr(response, "data", None))
        if status == 304:
            return None
        return response.data["error" if status >= 400 else "data"]

    def bind(self, **kw):
        return self.call("endpoints/current/", self.payload, "put", **kw)

    def notice(self):
        return emit(
            "system.announcement",
            user_id=self.user.pk,
            key=uuid4(),
            source_type="service",
            source_id=uuid4(),
        )

    @override_settings(FCM_PROJECT_ID="trail-test")
    def test_android_registration_is_separate_from_apns(self):
        token = "Test_FCM:token-caseSensitive-000"
        self.payload.update(transport="fcm", token_hex=token.encode().hex())
        with override_settings(FCM_PROJECT_ID=""):
            self.bind(status=503)
        self.bind()
        ep = endpoints(self.user.pk).get()
        self.assertEqual(decrypt_token(ep), "fcm:" + token)
        self.assertNotIn(token, ep.token_cipher)
        self.payload.update(transport="unknown", registration_rev="2")
        self.bind(status=422)

    def test_registration_refresh_replay_and_stale_410(self):
        self.call(
            "endpoints/current/permission/",
            dict(**self.info, observed_at=now().isoformat()),
            "patch",
        )
        key = uuid4()
        first = self.bind(key=key)
        self.assertEqual(first, self.bind(key=key))
        ep = endpoints(self.user.pk).get()
        self.assertEqual(decrypt_token(ep), self.payload["token_hex"])
        self.assertNotEqual(ep.token_cipher, self.payload["token_hex"])
        self.assertNotIn(
            first["revoke_handle"],
            str(Command.objects.values_list("result", flat=True)),
        )
        self.assertTrue(self.call("diagnostics/", method="get")["binding_ready"])
        self.payload.update(registration_rev="2", token_hex="ccdd" * 16)
        self.bind(key=key, status=409)
        second = self.bind()
        self.assertFalse(
            invalidate(
                ep.id,
                ep.token_generation,
                ep.binding_rev,
                now().timestamp() * 1000 + 20,
            )
        )
        self.assertTrue(endpoints(self.user.pk).exists())
        self.call(
            "endpoints/current/", method="delete", rev=first["binding_rev"], status=412
        )
        self.call("endpoints/current/", method="delete", rev=second["binding_rev"])
        self.assertFalse(endpoints(self.user.pk).exists())

    def test_switch_account_and_revoke_from_offline(self):
        first = self.bind()
        self.login(self.peer, self.id)
        second = self.bind()
        self.assertNotEqual(first["binding_rev"], second["binding_rev"])
        self.api.credentials()
        for binding in [first, second]:
            self.call(
                "endpoints/revoke/",
                {
                    "revoke_handle": binding["revoke_handle"],
                    "binding_rev": binding["binding_rev"],
                },
                status=202,
            )
            self.assertEqual(endpoints().count(), 1 if binding is first else 0)
        self.call("diagnostics/", method="get", status=401)

    def test_remote_disable_and_explicit_reactivation(self):
        first = self.bind()
        old = self.api
        self.login(self.user, str(uuid4()))
        self.assertFalse(self.call("devices/", method="get")["items"][0]["is_current"])
        self.call(
            "devices/" + first["endpoint_id"] + "/",
            method="delete",
            rev=first["binding_rev"],
        )
        self.api = old
        self.payload.update(registration_rev="2")
        self.assertEqual(self.bind(status=403)["code"], "ENDPOINT_DISABLED")
        self.payload["explicit_enable"] = True
        self.bind()
        self.assertTrue(endpoints().exists())

    def test_preference_validation_and_approval(self):
        initial = self.call("preferences/", method="get")
        self.assertFalse(initial["values"]["topics"]["requests"])
        self.call(
            "preferences/",
            {"changes": {"preview": "illegal"}},
            "patch",
            rev=0,
            status=422,
        )
        update = {
            "changes": {
                "topics": {"requests": True},
                "quiet": {
                    "enabled": True,
                    "start": "22:00",
                    "end": "08:00",
                    "zone": "Asia/Shanghai",
                },
            }
        }
        self.call("preferences/", update, "patch", status=428)
        self.call("preferences/", update, "patch", rev=0)
        self.call("preferences/", update, "patch", rev=0, status=412)
        self.assertTrue(effective(self.user.id)["topics"]["requests"])
        consent = {
            "granted": True,
            "copy_rev": "1",
            "source": "ios_settings",
            "expected_rev": "0",
        }
        self.call("consents/campaign/", consent, "put")
        self.call("consents/campaign/", dict(consent, granted=False), "put")
        self.call("consents/campaign/", consent, "put", status=409)
        self.assertEqual(ConsentEvent.objects.count(), 2)
        self.assertEqual(effective(self.user.pk)["consent_topics"], [])

    def test_snapshot_delta_hide_and_read(self):
        a, b = self.notice(), self.notice()
        page = self.call("sync/", {"mode": "bootstrap", "page_size": 1})
        self.assertTrue(page["has_more"])
        self.call(
            "sync/",
            {"mode": "older", "cursor": page["next_cursor"], "group": "social"},
            status=410,
        )
        older = self.call("sync/", {"mode": "older", "cursor": page["next_cursor"]})
        self.assertEqual(older["items"][0]["id"], str(a.pk))
        c = self.notice()
        self.assertEqual(
            self.call("read/", {"snapshot": page["snapshot"]})["updated"], 2
        )
        self.assertEqual(self.call("counters/", method="get")["service_unread"], 1)
        self.assertEqual(
            self.call(f"items/{c.pk}/", method="get")["notice"]["id"], str(c.pk)
        )
        action = f"items/{c.pk}/visibility/"
        hidden = self.call(action, {"hidden": True, "revision": "1"})
        delta = self.call("sync/", {"mode": "delta", "cursor": older["delta_cursor"]})
        self.assertEqual(delta["tombstones"][0]["id"], str(c.pk))
        self.call(
            action,
            {
                "hidden": False,
                "revision": hidden["revision"],
                "undo_ref": hidden["undo_ref"],
            },
        )
        self.assertEqual(self.call("read/", {"ids": [str(c.pk)]})["updated"], 1)
        self.login(self.peer, str(uuid4()))
        self.call(f"items/{b.pk}/", method="get", status=404)
        self.call(
            "resolve/",
            {"route_ref": b.route_ref, "intent": "open", "installation_id": self.id},
            status=422,
        )

    def test_chat_actions_claims_observations(self):
        first = self.bind()
        from map_chat.relationships import lock_pair

        pair = lock_pair(self.user, self.peer)
        pair.dialogue_opened_at = now()
        pair.save()
        room = Room.objects.create(
            pair=pair, type="direct", state="open", timezone="Asia/Shanghai", last_seq=2
        )
        row = Inbox.objects.create(user=self.user, room=room, folder="main")
        Inbox.objects.create(user=self.peer, room=room, folder="main")
        author = Author.objects.create(room=room, user=self.peer)
        for seq in (1, 2):
            msg = Message.objects.create(
                room=room,
                author=author,
                client_message_id=uuid4(),
                kind="text",
                state="published",
                published_at=now(),
                publish_seq=seq,
                expires_at=now() + timedelta(hours=1),
                body="test",
            )
            n = emit(
                "im.direct",
                user_id=self.user.pk,
                key=msg.uuid,
                source_type="chat",
                source_id=msg.uuid,
                meta={
                    "room_id": str(room.uuid),
                    "publish_seq": seq,
                    "room_type": "direct",
                },
            )
            delivery = Delivery.objects.get(notice=n)
            if seq == 1:
                delivery.category = "HK_CHAT"
                delivery.status = "accepted"
                delivery.save()
                action = delivery.action_ref
        self.assertEqual(self.call("counters/", method="get")["chat_main"], 2)
        claim = {
            "events": [str(n.id)],
            "presentation": "visible",
            "foreground_epoch": first["binding_rev"],
        }
        self.assertEqual(self.call("claims/", claim)["accepted_refs"], claim["events"])
        event = {
            "event_id": str(uuid4()),
            "ref": str(n.pk),
            "kind": "opened",
            "at": now().isoformat(),
        }
        self.call("events/", {"items": [event, event]})
        self.assertEqual(Observation.objects.count(), 1)
        marker = {"action_ref": action, "action": "read"}
        self.call("actions/", marker)
        self.assertEqual(self.call("counters/", method="get")["chat_main"], 1)
        reply = {
            "action_ref": action,
            "action": "reply",
            "client_message_id": str(uuid4()),
            "text": "one reply",
        }
        result = self.call("actions/", reply)
        self.call("actions/", reply)
        self.call("actions/" + result["operation_id"] + "/", method="get")
        self.assertEqual(Message.objects.filter(author__user=self.user).count(), 1)
        target = self.call(
            "resolve/",
            {"route_ref": n.route_ref, "intent": "open", "installation_id": self.id},
        )
        self.assertEqual(target["anchor"]["message_ref"], str(msg.uuid))
        row.refresh_from_db()
        policy = f"rooms/{room.uuid}/policy/"
        self.call(
            policy,
            {"mode": "mentions", "expected_rev": str(row.revision)},
            "put",
            status=422,
        )
        self.call(policy, {"mode": "mute", "expected_rev": str(row.revision)}, "put")
        self.assertEqual(effective(self.user.pk, room.uuid)["room_mode"], "mute")

    def test_reminders_and_deactivation(self):
        plan = Plan.objects.create(
            client_uuid=uuid4(),
            organizer=self.user,
            lifecycle="confirmed",
            meet_at=now() + timedelta(days=1),
            title="Hike",
        )
        result = self.call("reminders/", method="get")
        link = {
            "route_ref": result["items"][0]["route_ref"],
            "intent": "open",
            "installation_id": self.id,
        }
        self.assertRegex(link["route_ref"], r"^[A-Za-z0-9_-]{8,128}$")
        self.assertEqual(self.call("resolve/", link)["target"]["id"], str(plan.uuid))
        self.call(
            "resolve/",
            dict(link, route_ref=link["route_ref"][:-4] + "aabb"),
            status=404,
        )
        plan.itinerary_revision += 1
        plan.save()
        self.call("resolve/", link, status=404)
        link["route_ref"] = self.call("reminders/", method="get")["items"][0][
            "route_ref"
        ]
        plan.lifecycle = "cancelled"
        plan.save()
        self.call("resolve/", link, status=404)
        self.bind()
        self.notice()
        erase_account(self.user.pk)
        self.assertFalse(Notice.objects.exists())
        self.assertFalse(Endpoint.objects.exists())

    def test_archived_team_badge_and_permission_boundary(self):
        from map_chat.models import TeamMember

        rooms = []
        for index in range(3):
            plan = Plan.objects.create(
                client_uuid=uuid4(),
                organizer=self.peer,
                max_people=5,
                lifecycle="completed",
            )
            room = Room.objects.create(
                type="team",
                plan=plan,
                state="archived",
                timezone="Asia/Shanghai",
                last_seq=4,
            )
            TeamMember.objects.create(
                user=self.user,
                room=room,
                membership_epoch=1,
                visible_from_seq=1,
                itinerary_revision=plan.itinerary_revision,
                terminal_readable=True,
            )
            Inbox.objects.create(
                user=self.user, room=room, folder="main", muted=index == 2
            )
            author = Author.objects.create(room=room, user=self.peer)
            for seq in range(1, 5):
                Message.objects.create(
                    room=room,
                    author=author,
                    client_message_id=uuid4(),
                    kind="text",
                    state="published",
                    published_at=now(),
                    publish_seq=seq,
                    expires_at=now() + timedelta(hours=2),
                    body="demo",
                )
            rooms.append(room)
        self.assertEqual(self.call("counters/", method="get")["chat_main"], 8)
        Inbox.objects.filter(room=rooms[0]).update(last_read_seq=4)
        self.assertEqual(self.call("counters/", method="get")["chat_main"], 4)
        TeamMember.objects.filter(room=rooms[1]).update(revoked_at=now())
        data = self.call("counters/", method="get")
        self.assertEqual(data["chat_main"], 0)
        self.call(
            "counters/",
            method="get",
            HTTP_IF_NONE_MATCH='"' + data["counter_rev"] + '"',
            status=304,
        )
        self.call(
            f"rooms/{rooms[1].uuid}/policy/",
            {"mode": "all", "expected_rev": "1", "membership_epoch": "1"},
            "put",
            status=404,
        )

    def test_local_switches_not_propagated_to_other_device(self):
        self.bind()
        self.call(
            "preferences/",
            {"changes": {"badge_enabled": False, "push_enabled": False}},
            "patch",
            rev=0,
            status=422,
        )
        self.call("preferences/", {"changes": {"push_enabled": False}}, "patch", rev=0)
        self.call(
            "preferences/",
            {"changes": {"badge_enabled": False, "in_app_banner": False}},
            "patch",
            rev=1,
        )
        self.assertFalse(
            self.call("preferences/", method="get")["values"]["badge_enabled"]
        )
        self.assertFalse(
            effective(self.user.id, endpoint=Endpoint.objects.get())["badge_enabled"]
        )
        self.login(self.user, str(uuid4()))
        actual = self.call("preferences/", method="get")["values"]
        self.assertTrue(actual["badge_enabled"])
        self.assertTrue(actual["in_app_banner"])
        self.assertFalse(actual["push_enabled"])
        self.assertNotIn("_devices", actual)

    def test_profile_routes_use_public_id_and_recheck_privacy(self):
        from hiking_routes.models import HikingFollow, HikingProfile

        profile = HikingProfile.objects.get(user=self.peer)
        follow = HikingFollow.objects.create(follower=self.peer, target=self.user)
        n = emit(
            "social.followed",
            user_id=self.user.pk,
            key=follow.pk,
            source_type="profile",
            source_id=self.peer.pk,
        )
        body = {"route_ref": n.route_ref, "intent": "open", "installation_id": self.id}
        self.assertEqual(
            self.call("resolve/", body)["target"]["id"], str(profile.public_id)
        )
        profile.is_public = False
        profile.save()
        self.call("resolve/", body, status=404)
        self.call(f"items/{n.pk}/", method="get", status=404)

    def test_cancelled_plan_route_and_source_read(self):
        from hiking_plans.extras_models import PlanNotification
        from push_core.sources import plan_event

        plan = Plan.objects.create(
            client_uuid=uuid4(), organizer=self.user, lifecycle="cancelled"
        )
        row = PlanNotification.objects.create(
            plan=plan,
            recipient=self.user,
            kind="cancelled",
            plan_revision=plan.revision,
        )
        plan_event(plan, row)
        n = Notice.objects.get()
        target = self.call(
            "resolve/",
            {"route_ref": n.route_ref, "intent": "open", "installation_id": self.id},
        )
        self.assertEqual(target["anchor"]["notice_id"], str(row.uuid))
        self.assertEqual(self.call("read/", {"ids": [str(n.pk)]})["updated"], 1)
        row.refresh_from_db()
        self.assertIsNotNone(row.read_at)

    def test_permission_denial_cancels_queued_sends_and_ignores_delayed_rebind(self):
        first = self.bind()
        queued = emit(
            "account.security",
            user_id=self.user.pk,
            key=uuid4(),
            source_type="service",
            source_id=uuid4(),
        )
        self.assertEqual(Delivery.objects.get(notice=queued).status, "waiting")
        self.call(
            "endpoints/current/permission/",
            dict(
                self.info,
                registration_rev="2",
                permission="denied",
                observed_at=now().isoformat(),
            ),
            "patch",
        )
        ep = Endpoint.objects.get()
        self.assertFalse(ep.active)
        self.assertFalse(ep.token_cipher or ep.token_hmac)
        self.assertEqual(Delivery.objects.get(notice=queued).status, "cancelled")
        self.assertEqual(self.bind(status=409)["code"], "GENERATION_STALE")
        self.payload["registration_rev"] = "3"
        renewed = self.bind()
        self.assertNotEqual(renewed["binding_rev"], first["binding_rev"])
        self.assertFalse(
            invalidate(
                ep.pk,
                ep.token_generation,
                ep.binding_rev,
                round(now().timestamp() * 1000),
            )
        )

    def test_second_installation_cannot_reuse_first_cursor_or_disable_the_wrong_device(
        self,
    ):
        first = self.bind()
        self.notice()
        original = self.call("sync/", {"mode": "bootstrap"})
        installation = str(uuid4())
        self.login(self.user, installation)
        self.bind(status=422)
        self.payload.update(installation_id=installation, token_hex="beef" * 16)
        second = self.bind()
        self.assertNotEqual(first["binding_rev"], second["binding_rev"])
        self.call(
            "devices/" + first["endpoint_id"] + "/",
            method="delete",
            rev=second["binding_rev"],
            status=412,
        )
        self.assertEqual(endpoints().count(), 2)
        self.call(
            "sync/", {"mode": "delta", "cursor": original["delta_cursor"]}, status=410
        )
        self.call("read/", {"snapshot": original["snapshot"]}, status=422)
        self.assertIsNone(Notice.objects.get().read_at)

    def test_token_conflict_stops_old_queue_without_transferring_ownership(self):
        first = self.bind()
        queued = emit(
            "account.security",
            user_id=self.user.pk,
            key=uuid4(),
            source_type="service",
            source_id=uuid4(),
        )
        original = self.api
        other = str(uuid4())
        self.login(self.peer, other)
        self.payload.update(installation_id=other)
        self.assertEqual(self.bind(status=409)["code"], "REV_CONFLICT")
        self.bind(status=409)
        self.assertFalse(endpoints().exists())
        self.assertEqual(Delivery.objects.get(notice=queued).status, "cancelled")
        self.assertFalse(Endpoint.objects.get(pk=first["endpoint_id"]).token_cipher)
        self.api = original
        self.payload.update(registration_rev="2", installation_id=self.id)
        self.bind()
        self.assertEqual(endpoints().get().user, self.user)

    def test_reminder_page_ties_and_removal_without_leaking_other_users(self):
        when = now() + timedelta(days=2)
        Plan.objects.bulk_create(
            [
                Plan(
                    client_uuid=uuid4(),
                    organizer=self.user,
                    lifecycle="confirmed",
                    meet_at=when,
                    title="Day hike",
                )
                for _ in range(31)
            ]
        )
        first = self.call("reminders/", method="get")
        self.assertEqual(len(first["items"]), 30)
        second = self.call("reminders/", {"cursor": first["next_cursor"]}, method="get")
        self.assertIsNone(second["next_cursor"])
        self.assertEqual(
            len({item["plan_ref"] for item in first["items"] + second["items"]}), 31
        )
        item = first["items"][5]
        Plan.objects.filter(uuid=item["plan_ref"]).update(lifecycle="cancelled")
        changed = self.call(
            "reminders/", {"cursor": first["sync_cursor"]}, method="get"
        )
        self.assertEqual(
            changed["removed"],
            [{"plan_ref": item["plan_ref"], "time_rev": item["time_rev"]}],
        )
        self.login(self.peer, str(uuid4()))
        self.call(
            "reminders/", {"cursor": first["next_cursor"]}, method="get", status=410
        )

    def test_expired_detail_discriminates_owner_only(self):
        n = self.notice()
        Notice.objects.filter(pk=n.pk).update(created_at=now() - timedelta(days=91))
        self.call(f"items/{n.id}/", method="get", status=410)
        self.login(self.peer, str(uuid4()))
        self.call(f"items/{n.id}/", method="get", status=404)

    def test_scoped_unread_counts_entire_signed_group_not_loaded_page(self):
        self.notice()
        self.notice()
        emit(
            "plan.confirmed",
            user_id=self.user.pk,
            key=uuid4(),
            source_type="plan",
            source_id=uuid4(),
            meta={"time_rev": 1},
        )
        params = {
            "mode": "bootstrap",
            "page_size": 1,
            "group": "system",
            "unread_only": True,
        }
        first = self.call("sync/", params)
        self.assertEqual(len(first["items"]), 1)
        self.assertEqual(first["scoped_unread"], 2)
        self.assertEqual(first["counters"]["service_unread"], 3)
        self.notice()
        second = self.call(
            "sync/", dict(params, mode="older", cursor=first["next_cursor"])
        )
        self.assertEqual(second["scoped_unread"], 2)
        self.assertEqual(
            self.call("read/", {"snapshot": first["snapshot"]})["updated"], 2
        )
        final = self.call("sync/", params)
        self.assertEqual(final["scoped_unread"], 1)
        self.assertEqual(final["counters"]["service_unread"], 2)

    @override_settings(PUSH_EXTERNAL_ENABLED=True)
    def test_diagnostics_separates_binding_channel_account_and_permission(self):
        from push_admin.models import ActiveRule

        def inspect(reason, bound, channel):
            result = self.call("diagnostics/", method="get")
            self.assertEqual(result["reason"], reason)
            self.assertEqual(result["readiness"], reason == "none")
            self.assertEqual(result["binding_ready"], bound)
            self.assertEqual(result["channel_enabled"], channel)
            return result

        def report(rev, permission, **capabilities):
            return self.call(
                "endpoints/current/permission/",
                {
                    "permission": permission,
                    "observed_at": now().isoformat(),
                    "registration_rev": str(rev),
                    "capabilities": capabilities,
                },
                "patch",
            )

        self.assertEqual(report(1, "notDetermined")["state"], "unregistered")
        self.assertEqual(
            inspect("permission_pending", False, True)["next_step"],
            "request_permission",
        )
        self.assertFalse(report(2, "denied")["refresh_required"])
        self.assertEqual(inspect("permission", False, True)["next_step"], "settings")
        observed = report(3, "authorized", **self.info["capabilities"])
        self.assertTrue(observed["refresh_required"])
        self.assertEqual(observed["state"], "unregistered")
        self.payload["registration_rev"] = "3"
        self.bind()
        inspect("none", True, True)
        with override_settings(PUSH_EXTERNAL_ENABLED=False):
            inspect("channel_disabled", True, False)
        rule = ActiveRule.objects.create(
            scope="gate:apns", environment="sandbox", enabled=False
        )
        inspect("channel_disabled", True, False)
        rule.delete()
        report(4, "authorized", alert="disabled", notification_center="disabled")
        inspect("permission", True, True)
        report(5, "authorized", alert="enabled")
        self.call("preferences/", {"changes": {"push_enabled": False}}, "patch", rev=0)
        inspect("account_disabled", True, True)
        Endpoint.objects.update(lease_until=now() - timedelta(seconds=5))
        inspect("expired", False, True)
