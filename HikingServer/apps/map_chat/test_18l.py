from datetime import timedelta

from django.test import TestCase
from django.utils.timezone import now
from hiking_plans.models import PlanAnnouncement
from hiking_routes.models import Route, RouteVersion

from .models import Message, ScheduledMessage, TeamCard
from .tasks import send_due
from .test_chat import Base, public, uid


class Chat18L(Base, TestCase):
    def setUp(self):
        super().setUp()
        self.team = self.live_plan()
        self.pid = self.team["plan_id"]
        self.team_uri = f"teams/{self.pid}/"
        self.chat = f"rooms/{self.team['room_id']}/"

    def member(self):
        self.login(self.b)
        self.call("plan-live/join/", dict(code=self.team["code"], action="apply"))
        self.login(self.a)
        path = f"plan-live/{self.pid}/"
        application = self.call(path)["requests"][0]
        self.call(path, dict(action="approve", target_id=application["id"]))

    def test_private_flags_and_reactions(self):
        mid = self.call(self.msg, public(), status=201)["message_id"]
        self.login(self.b)
        path = self.msg + mid + "/reactions/"
        self.call(path + "laugh/", {}, "put")
        self.assertEqual(self.call(path)["members"][0]["key"], "laugh")
        self.call("me/saved/", dict(room_id=str(self.room.uuid), message_ids=[mid]))
        saved = self.call("me/saved/")["items"][0]
        self.assertEqual(saved["message"]["id"], mid)
        self.call(self.r + "hidden/", dict(message_ids=[mid]))
        self.assertFalse(self.call(self.msg)["items"])
        self.assertFalse(self.call("me/saved/")["items"][0]["available"])
        self.call("me/saved/" + saved["saved_id"] + "/", method="delete")
        snapshot = self.call("me/changes/", dict(limit=2))
        self.assertTrue(snapshot["has_more"])
        after = self.call("me/changes/", dict(cursor=snapshot["cursor"]))
        self.assertEqual(after["changes"][0]["op"], "remove")
        self.login(self.a)
        self.call("me/changes/", dict(cursor=snapshot["cursor"]), status=410)
        self.assertEqual(self.call(self.msg)["items"][0]["id"], mid)

    def test_scheduled_claim_cancel_and_edit(self):
        path = self.chat + "scheduled/"
        payload = dict(
            send_at=(now() + timedelta(hours=1)).isoformat(), time_zone="Asia/Shanghai", body="明早见"
        )
        key = uid()
        row = self.call(path, payload, key=key, status=201)
        self.assertEqual(self.call(path, payload, key=key), row)
        route = "me/scheduled/" + row["schedule_id"] + "/"
        self.assertEqual(self.call("me/scheduled/")["items"], [row])
        self.call(route, dict(expected_version=1, body="改为后天"), "patch")
        self.call(route + "?expected_version=1", method="delete", status=409)
        self.assertEqual(self.call(route + "send/", dict(expected_version=2))["state"], "published")
        self.assertEqual(self.call(self.chat + "messages/")["items"][0]["body"], "改为后天")
        row = self.call(path, payload, status=201)
        self.call("me/scheduled/" + row["schedule_id"] + "/?expected_version=1", method="delete")
        row = self.call(path, payload, status=201)
        ScheduledMessage.objects.filter(state="waiting").update(send_at=now())
        send_due()
        send_due()
        self.assertEqual(Message.objects.count(), 2)

    def test_ordered_forward_and_revoke(self):
        ids = [self.call(self.msg, public(f"原文 {n}"), status=201)["message_id"] for n in range(2)]
        data = dict(source_room_id=str(self.room.uuid), message_ids=ids[::-1])
        self.call(self.chat + "forwards/", dict(data, message_ids=[ids[0], uid()]), status=404)
        self.assertFalse(self.call(self.chat + "messages/")["items"])
        self.call(self.chat + "forwards/", data, status=201)
        self.assertEqual(
            list(
                Message.objects.filter(room__uuid=self.team["room_id"])
                .order_by("publish_seq")
                .values_list("body", flat=True)
            ),
            ["原文 1", "原文 0"],
        )
        self.call(self.msg + ids[0] + "/", method="delete")
        self.assertEqual(len(self.call(self.chat + "messages/")["items"]), 1)

    def test_checklist_and_members(self):
        self.member()
        detail = self.call(self.chat)
        self.assertIn("team_card_manage", detail["capabilities"])
        path = self.team_uri + "checklists/"
        item = uid()
        content = dict(title="装备", items=[dict(item_id=item, label="雨衣")])
        data = dict(**content, member_revision=detail["team"]["member_revision"])
        key = uid()
        response = self.call(path, data, status=201, key=key)
        self.assertEqual(self.call(path, data, key=key), response)
        card = response["card_id"]
        root = self.team_uri + f"cards/{card}/"
        self.assertEqual(self.call(root + "members/?version=1")["counts"]["total"], 2)
        from .models import CardReminder

        reminder = self.call(root + "reminders/", dict(expected_version=1, scope="pending"))
        self.assertEqual(reminder["accepted"], 1)
        self.assertEqual(str(CardReminder.objects.get().batch_id), reminder["reminder_id"])
        self.assertNotIn(
            reminder["reminder_id"], [i["id"] for i in self.call(root + "members/?version=1")["members"]]
        )
        self.assertEqual(
            self.call(root + "reminders/", dict(expected_version=1, scope="pending"))["accepted"], 0
        )
        self.login(self.b)
        self.call(root + "members/?version=1", status=403)
        self.call(path, data, status=403)
        self.assertEqual(self.call(self.team_uri + "cards/")["cards"][0]["version"], 1)
        mark = path + card + "/items/" + item + "/me/"
        command = dict(expected_version=1, expected_personal_revision=0, checked=True)
        self.assertEqual(self.call(mark, command, "put")["completed"], 1)
        self.call(mark, command, "put", status=409)
        self.assertEqual(self.call(root)["my_state"]["checked_ids"], [item])
        self.login(self.a)
        self.assertEqual(self.call(root)["counts"]["done"], 1)
        self.call(path + card + "/", dict(**content, expected_version=1), "patch")
        self.login(self.b)
        self.assertEqual(self.call(root)["my_state"]["checked_ids"], [item])
        self.login(self.a)
        self.call(root + "close/", dict(expected_version=2))
        self.assertEqual(self.call(root)["state"], "closed")

    def test_rally_resource_and_ack(self):
        route = Route.objects.create(destination=self.dest, status="published")
        v = RouteVersion.objects.create(
            route=route,
            title="路线",
            version_no=1,
            primary_destination=self.dest,
            distance_m=231,
            ascent_m=41,
            geometry=dict(type="MultiLineString", coordinates=[[[110, 30], [110, 31]]]),
        )
        route.published_version = v
        route.save()
        self.call(
            f"plan-live/{self.pid}/", dict(action="publish", route_version_id=str(v.uuid), route_revision=0)
        )
        res = dict(type="route", route_id=str(route.uuid), version_id=str(v.uuid))
        share = self.call(
            self.chat + "messages/", dict(kind="resource", resource=res, client_message_id=uid()), status=201
        )
        self.assertEqual(share["message"]["resource"]["distance_m"], 231)
        self.assertEqual(share["message"]["resource"]["ascent_m"], 41)
        self.call(
            self.chat + "messages/",
            dict(kind="resource", resource=dict(res, cover_url="file:///private"), client_message_id=uid()),
            status=400,
        )
        pin = dict(
            source="manual",
            label="北门",
            route_version_id=str(v.uuid),
            sampled_at=now().isoformat(),
            point=dict(lat=30, lon=110),
        )
        fields = dict(
            pin=pin, meet_at=(now() + timedelta(hours=1)).isoformat(), require_ack=True, itinerary_revision=1
        )
        path = self.team_uri + "rallies/"
        card = self.call(path, dict(**fields, room_id=self.team["room_id"]), status=201)
        self.assertNotIn("pin", TeamCard.objects.get().payload)
        self.assertEqual(card["payload"]["pin"], pin)
        ack = self.team_uri + "cards/" + card["card_id"] + "/ack/"
        result = self.call(ack, dict(expected_version=1), "put")
        self.assertEqual(result, self.call(ack, dict(expected_version=1), "put"))
        self.call(path + card["card_id"] + "/", dict(**fields, expected_version=1), "patch")
        self.call(ack, dict(expected_version=1), "put", status=409)
        self.assertFalse(self.call(self.chat)["pinned_cards"][0]["my_state"]["acknowledged_at"])

    def test_notice_source_of_truth(self):
        path = f"/api/v1/hiking/plans/{self.pid}/announcements/"
        payload = dict(title="出发前", body="记得头灯", require_ack=True, pinned=True)
        response = self.api.post(path, data=payload, format="json", HTTP_IDEMPOTENCY_KEY=uid())
        self.assertEqual(response.status_code, 201, response.content)
        card = response.json()["data"]["card_id"]
        self.call(
            self.team_uri + "notices/" + card + "/",
            dict(payload, expected_version=1, body="新的内容"),
            "patch",
        )
        self.assertEqual(PlanAnnouncement.objects.get().body, "新的内容")
        self.call(self.team_uri + "cards/" + card + "/close/", dict(expected_version=2))
        self.assertTrue(PlanAnnouncement.objects.get().withdrawn_at)

    def test_every_new_operation_requires_auth_and_receipts(self):
        import re

        from . import collaboration, personal
        from .test_chat import BASE
        from .urls import spec

        self.login(None)
        checked = set()
        for path, ops in spec["paths"].items():
            for method, definition in ops.items():
                op = definition["operationId"]
                if op not in (personal.OPS | collaboration.OPS):
                    continue
                checked.add(op)
                url = re.sub(r"{\w+}", lambda m: uid(), path)
                self.assertTrue(url.startswith(BASE))
                response = getattr(self.api, method)(url, data={}, format="json")
                self.assertEqual(response.status_code, 401, op)
                if method != "get" and op != "syncPrivate":
                    self.assertTrue(
                        any(
                            p["name"] == "Idempotency-Key" and p["required"] for p in definition["parameters"]
                        ),
                        op,
                    )
        self.assertEqual(len(checked), 24)

    def test_private_owner_isolation_and_stale_scheduling(self):
        data = dict(
            send_at=(now() + timedelta(hours=2)).isoformat(), body="仅本人可见", time_zone="Asia/Shanghai"
        )
        row = self.call(self.chat + "scheduled/", data, status=201)
        self.assertNotIn(data["body"].encode(), bytes(ScheduledMessage.objects.get().sealed_body))
        self.login(self.b)
        self.assertEqual(self.call("me/scheduled/")["items"], [])
        other = "me/scheduled/" + row["schedule_id"] + "/"
        self.call(other, dict(expected_version=1, body="无权修改"), "patch", status=404)
        self.call(other + "?expected_version=1", method="delete", status=404)
        self.call(other + "send/", dict(expected_version=1), status=404)
        ScheduledMessage.objects.update(send_at=now() - timedelta(minutes=6))
        send_due()
        self.assertEqual(ScheduledMessage.objects.get().state, "failed")
        self.assertFalse(Message.objects.exists())

    def test_private_cursor_and_delete_digest(self):
        data = dict(
            send_at=(now() + timedelta(hours=2)).isoformat(), body="仅本人可见", time_zone="Asia/Shanghai"
        )
        row = self.call(self.chat + "scheduled/", data, status=201)
        route = "me/scheduled/" + row["schedule_id"] + "/?expected_version="
        key = uid()
        self.call(route + "1", method="delete", key=key)
        self.assertEqual(self.call(route + "1", method="delete", key=key)["state"], "cancelled")
        self.call(route + "2", method="delete", key=key, status=409)
        self.login(self.b)
        self.assertEqual(self.call("me/changes/", {})["changes"], [])

    def test_room_access_and_version_changes(self):
        self.member()
        rows = self.call(self.chat)["team"]
        template = dict(title="出发", items=[dict(item_id=uid(), label="水")])
        data = dict(**template, member_revision=rows["member_revision"])
        path = self.team_uri + "checklists/"
        card = self.call(path, data, status=201)
        self.login(self.c)
        self.call(path, data, status=403)
        self.call(self.team_uri + "cards/", status=403)
        self.call(self.team_uri + "cards/" + card["card_id"] + "/", status=403)
        self.login(self.a)
        self.call(path + card["card_id"] + "/", dict(**template, expected_version=1), "patch")
        messages = self.call(self.chat + "messages/")["items"]
        self.assertEqual({m["card"]["state"] for m in messages}, {"active", "superseded"})
        self.assertTrue(all(not m["card"]["payload"] for m in messages if m["card"]["state"] == "superseded"))

    def test_duration_modes_end_by_itinerary(self):
        team = self.call(self.chat)["team"]
        start = dict(
            client_session_id=uid(),
            takeover=False,
            policy_version=1,
            member_revision=team["member_revision"],
            itinerary_revision=team["itinerary_revision"],
            mode="fixed",
        )
        self.call(self.team_uri + "live/", dict(**start, duration_minutes=17), status=400)
        self.call(self.team_uri + "live/", start, status=400)
        lease = self.call(self.team_uri + "live/", dict(**start, duration_minutes=15))
        from django.utils.dateparse import parse_datetime

        self.assertAlmostEqual((parse_datetime(lease["lease_until"]) - now()).total_seconds(), 900, delta=5)
        self.assertEqual(lease["sample_ttl_seconds"], 120)

    def test_resource_projection_and_visibility_shrink(self):
        resource = dict(type="destination", destination_id=str(self.dest.uuid))
        command = dict(kind="resource", client_message_id=uid(), resource=resource)
        sent = self.call(self.chat + "messages/", command, status=201)
        self.assertEqual(sent["message"]["resource"]["title"], self.dest.name)
        self.call("me/saved/", dict(room_id=self.team["room_id"], message_ids=[sent["message_id"]]))
        self.dest.status = "hidden"
        self.dest.save()
        self.assertEqual(
            self.call(self.chat + "messages/")["items"][0]["resource"],
            dict(type="destination", unavailable=True),
        )
        self.assertFalse(self.call("me/saved/")["items"][0]["available"])
        self.call(
            self.chat + "forwards/",
            dict(source_room_id=self.team["room_id"], message_ids=[sent["message_id"]]),
            status=404,
        )

    def test_schema_18l(self):
        from .schema_checks import schema_mismatches

        self.assertEqual(schema_mismatches(), [])
