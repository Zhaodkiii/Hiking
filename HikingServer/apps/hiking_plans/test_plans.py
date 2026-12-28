from datetime import timedelta
from unittest.mock import patch
from uuid import uuid4

from django.contrib.auth import get_user_model
from django.test import TestCase
from django.utils import timezone
from rest_framework.test import APIClient

from hiking_routes.models import Destination, Route, RouteVersion

from .models import Participant, Plan


BASE = "/api/v1/hiking/"


class PlanWorkflowTests(TestCase):
    @classmethod
    def setUpTestData(cls):
        user_model = get_user_model()
        cls.host = user_model.objects.create_user(username="test-plan-host", first_name="Organizer")
        cls.reader = user_model.objects.create_user(username="private-phone-reader", first_name="Reader")
        cls.other = user_model.objects.create_user(username="test-plan-other", first_name="Other")
        cls.place = Destination.objects.create(name="武功山", region_code="36", status="published")
        cls.route = Route.objects.create(destination=cls.place, status="published")
        cls.version = RouteVersion.objects.create(
            route=cls.route, version_no=1, primary_destination=cls.place, title="金顶往返",
            difficulty="moderate", distance_m=6000,
            geometry={"type": "MultiLineString", "coordinates": [[[114.1, 27.4], [114.2, 27.5]]]},
        )
        cls.route.published_version = cls.version
        cls.route.save(update_fields=["published_version"])

    def setUp(self):
        self.host_api, self.member_api, self.other_api, self.public_api = (
            APIClient(), APIClient(), APIClient(), APIClient(),
        )
        for client, who in ((self.host_api, self.host), (self.member_api, self.reader), (self.other_api, self.other)):
            client.force_authenticate(who)
        self.departure = timezone.now() + timedelta(days=4)

    def write(self, client, method, path, values, code=200, key=None):
        response = getattr(client, method)(
            BASE + path, values, format="json", HTTP_IDEMPOTENCY_KEY=key or str(uuid4()),
        )
        self.assertEqual(response.status_code, code, response.content)
        return response.json()["data"]

    def get(self, client, path, code=200):
        response = client.get(BASE + path)
        self.assertEqual(response.status_code, code, response.content)
        self.assertEqual(response["Cache-Control"], "private, no-store")
        return response.json()["data"]

    def draft_data(self):
        d = self.departure
        return {
            "client_uuid": str(uuid4()), "destination_id": str(self.place.uuid),
            "route_version_id": str(self.version.uuid), "title": "武功山徒步计划", "visibility": "public",
            "meet_at": (d - timedelta(minutes=30)).isoformat(), "starts_at": d.isoformat(),
            "signup_ends_at": (d - timedelta(days=1)).isoformat(), "ends_eta": (d + timedelta(hours=7)).isoformat(),
            "timezone": "Asia/Shanghai", "public_meet_area": "武功山游客中心周边",
            "min_people": 2, "max_people": 2, "requirements": "可连续步行六公里", "equipment": "头灯",
            "transport_note": "准确上车地点",
            "meeting": {"address": "仅成员可见的集合地点", "lon": 114.13, "lat": 27.41},
        }

    def create_plan(self):
        payload = self.draft_data()
        key = str(uuid4())
        draft = self.write(self.host_api, "post", "plans/", payload, 201, key)
        again = self.write(self.host_api, "post", "plans/", payload, 201, key)
        self.assertEqual(again, draft)
        path = f"plans/{draft['id']}/"
        self.get(self.public_api, path, 404)
        live = self.write(self.host_api, "post", path + "publish/", {"revision": draft["revision"]})
        self.assertEqual(live["lifecycle"], "scheduled")
        return live, path

    def apply(self, api, path, revision):
        return self.write(api, "post", path + "applications/", {
            "itinerary_revision": revision, "rules_accepted": True, "note": "本人已阅读路线说明",
        }, 201)

    def test_plan_direct_reads_only_metadata_and_previews(self):
        with patch("hiking_routes.geo_store.load", side_effect=AssertionError("read full route")):
            live, path = self.create_plan()
            self.assertNotIn("route", live)
            self.assertTrue(live["has_route"])
            self.assertEqual(live["route_id"], str(self.route.uuid))
            self.assertTrue(live["route_preview_lines"])
            self.assertTrue(self.get(self.public_api, "plans/")["items"][0]["route_preview_lines"])
            self.assertTrue(self.get(self.host_api, "me/plans/")["items"][0]["route_preview_lines"])
            detail = self.get(self.public_api, path)
            self.assertNotIn("route", detail)
            self.assertEqual(detail["route_version_id"], str(self.version.uuid))
            self.assertEqual(detail["route_preview_lines"], live["route_preview_lines"])

    def test_replayed_plan_write_hides_withdrawn_route_without_repeating_creation(self):
        payload, key = self.draft_data(), str(uuid4())
        first = self.write(self.host_api, "post", "plans/", payload, 201, key)
        Route.objects.filter(pk=self.route.pk).update(status=Route.Status.WITHDRAWN)
        with patch("hiking_routes.geo_store.load", side_effect=AssertionError("read full route")):
            replay = self.write(self.host_api, "post", "plans/", payload, 201, key)
        self.assertEqual(replay["id"], first["id"])
        self.assertTrue(replay["has_route"])
        self.assertFalse(replay["route_available"])
        self.assertIsNone(replay["route_version_id"])
        self.assertIsNone(replay["route_id"])
        self.assertNotIn("route_preview_lines", replay)
        self.assertNotIn("route", replay)

    def test_discovery_thumbnail_uses_only_bounded_public_route_segments(self):
        self.create_plan()
        # Enough points to exercise the 24-point cap even after the 500 m preview sampling.
        trail = [[114 + i / 1000, 27.5, 600] for i in range(180)]
        second = [[114.2, 27.7], [114.3, 27.8]]
        self.version.geometry = {"type": "MultiLineString", "coordinates": [trail, second]}
        self.version.save(update_fields=["geometry"])
        items = self.get(self.public_api, "plans/")["items"]
        first_line, second_line = items[0]["route_preview_lines"]
        self.assertEqual(len(first_line), 24)
        self.assertEqual(first_line[0], trail[0][:2])
        self.assertEqual(first_line[-1], trail[-1][:2])
        self.assertEqual(second_line, second)
        self.assertNotIn("meeting", items[0])

    def test_public_workflow_privacy_final_seat_confirm_and_cancel(self):
        live, path = self.create_plan()
        public = self.get(self.public_api, path)
        self.assertNotIn("meeting", public)
        self.assertEqual(public["transport_note"], "")
        self.assertEqual(public["seats_remaining"], 1)
        listing = self.get(self.public_api, "plans/?region=36&seats_available=true")
        self.assertEqual([item["id"] for item in listing["items"]], [live["id"]])
        self.assertNotIn("meeting", listing["items"][0])

        first, second = [self.apply(api, path, live["itinerary_revision"]) for api in (self.member_api, self.other_api)]
        self.assertEqual(first["seats_remaining"], 1)
        self.assertEqual(second["seats_remaining"], 1)
        self.get(self.member_api, path + "applications/", 404)
        self.get(self.member_api, path + "briefing/", 404)
        first_decision = path + f"applications/{first['application_id']}/decision/"
        second_decision = path + f"applications/{second['application_id']}/decision/"
        key = str(uuid4())
        approved = self.write(self.host_api, "post", first_decision, {
            "decision": "approve", "revision": second["revision"],
        }, key=key)
        self.assertEqual(approved["status"], "accepted")
        self.assertEqual(approved["seats_remaining"], 0)
        self.assertEqual(self.write(self.host_api, "post", first_decision, {
            "decision": "approve", "revision": second["revision"],
        }, key=key), approved)
        self.write(self.host_api, "post", second_decision, {
            "decision": "approve", "revision": approved["revision"],
        }, 409)
        self.assertEqual(Participant.objects.filter(status=Participant.Status.ACCEPTED).count(), 1)
        self.assertEqual(self.get(self.public_api, "plans/?seats_available=true")["items"], [])
        remaining = self.get(self.host_api, path + "applications/?status=pending")["items"]
        self.assertEqual(remaining[0]["allowed_actions"], ["reject"])
        card = self.get(self.member_api, path + "briefing/")
        self.assertTrue(card["has_route"])
        self.assertNotIn("route", card)
        self.assertTrue(card["route_preview_lines"])
        self.assertEqual(card["meeting"]["lat"], 27.41)
        self.assertEqual(card["transport_note"], "准确上车地点")
        self.get(self.other_api, path + "briefing/", 404)
        self.assertNotIn("meeting", self.get(self.member_api, path))
        confirmed = self.write(self.host_api, "post", path + "confirm/", {"revision": approved["revision"]})
        self.assertEqual(confirmed["lifecycle"], "confirmed")
        cancelled = self.write(self.host_api, "post", path + "cancel/", {
            "revision": confirmed["revision"], "reason": "线路临时调整",
        })
        self.assertEqual(cancelled["lifecycle"], "cancelled")
        self.assertEqual(self.get(self.public_api, "plans/")["items"], [])
        self.get(self.member_api, path + "briefing/", 404)
        self.assertEqual(self.get(self.member_api, path)["cancel_reason"], "线路临时调整")

    def test_key_change_reserves_seat_and_blocks_approval_of_old_application(self):
        live, path = self.create_plan()
        first = self.apply(self.member_api, path, live["itinerary_revision"])
        second = self.apply(self.other_api, path, live["itinerary_revision"])
        approved = self.write(self.host_api, "post", path + f"applications/{first['application_id']}/decision/", {
            "decision": "approve", "revision": second["revision"],
        })
        updated = self.write(self.host_api, "patch", path, {
            "revision": approved["revision"], "meeting": {"address": "新集合点"}, "change_reason": "施工调整",
        })
        self.assertEqual(updated["affected_count"], 1)
        self.assertEqual(updated["itinerary_revision"], live["itinerary_revision"] + 1)
        self.assertEqual(updated["seats_remaining"], 0)
        pending_member = self.get(self.member_api, path)
        self.assertIn("reconfirm", pending_member["allowed_actions"])
        briefing = self.get(self.member_api, path + "briefing/")
        self.assertEqual(briefing["change_reason"], "施工调整")
        self.assertEqual(briefing["restricted_diff"]["meeting"]["to"]["address"], "新集合点")
        self.get(self.other_api, path + "briefing/", 404)
        self.write(self.host_api, "post", path + f"applications/{second['application_id']}/decision/", {
            "decision": "approve", "revision": updated["revision"],
        }, 409)
        accepted = self.write(self.member_api, "post", path + "my-application/reconfirm/", {
            "itinerary_revision": updated["itinerary_revision"], "decision": "accept",
        })
        self.assertEqual(accepted["status"], "accepted")
        self.write(self.other_api, "post", path + "my-application/refresh/", {
            "itinerary_revision": updated["itinerary_revision"], "rules_accepted": True,
        })
        withdrew = self.write(self.member_api, "post", path + "my-application/withdraw/", {})
        self.assertEqual(withdrew["seats_remaining"], 1)
        self.get(self.member_api, path + "briefing/", 404)

    def test_plan_pins_old_route_version_and_withdrawal_blocks_discovery(self):
        live, path = self.create_plan()
        next_version = RouteVersion.objects.create(
            route=self.route, version_no=2, primary_destination=self.place, title="金顶往返新版",
            difficulty="hard", distance_m=6500, geometry=self.version.geometry,
        )
        self.route.published_version = next_version
        self.route.save(update_fields=["published_version"])
        self.assertEqual(self.get(self.public_api, path)["route_version_id"], str(self.version.uuid))
        self.assertEqual(self.get(self.public_api, path)["route_title"], self.version.title)
        self.route.status = "withdrawn"
        self.route.save(update_fields=["status"])
        self.assertEqual(self.get(self.public_api, "plans/")["items"], [])
        hidden = self.get(self.public_api, path)
        self.assertFalse(hidden["route_available"])
        self.assertTrue(hidden["has_route"])
        self.assertIsNone(hidden["route_version_id"])
        self.assertIsNone(hidden["route_id"])
        self.assertNotIn("route_preview_lines", hidden)
        self.write(self.member_api, "post", path + "applications/", {
            "itinerary_revision": live["itinerary_revision"], "rules_accepted": True,
        }, 409)

    def test_created_teams_require_original_and_current_organizer(self):
        url = "me/plans/?scope=created_teams&view=home"

        def ids(client):
            items = self.get(client, url)["items"]
            self.assertTrue(all(p["role"] == "organizer" for p in items))
            return {p["id"] for p in items}

        self.write(self.host_api, "post", "plans/", self.draft_data(), 201)
        self.assertEqual(ids(self.host_api), set())
        first, path = self.create_plan()
        self.apply(self.member_api, path, first["itinerary_revision"])
        self.assertEqual(ids(self.member_api), set())
        Participant.objects.filter(plan__uuid=first["id"], user=self.reader).update(status="accepted")
        self.assertEqual(ids(self.member_api), set())
        second, _ = self.create_plan()
        self.assertEqual(ids(self.host_api), {first["id"], second["id"]})
        page = self.get(self.host_api, url + "&limit=1")
        self.assertTrue(page["next_cursor"])
        Plan.objects.filter(uuid=first["id"]).update(organizer=self.other)
        self.assertEqual(ids(self.other_api), set())
        self.assertEqual(ids(self.host_api), {second["id"]})
        plan = Plan.objects.filter(uuid=second["id"])
        plan.update(visibility="private")
        self.assertEqual(ids(self.host_api), set())
        plan.update(visibility="invite", lifecycle="confirmed")
        self.assertEqual(ids(self.host_api), {second["id"]})
        for state in ("cancelled", "completed", "expired"):
            plan.update(lifecycle=state)
            self.assertEqual(ids(self.host_api), set())

    def test_home_and_organizer_actions_follow_departure_clock(self):
        live, path = self.create_plan()
        self.apply(self.member_api, path, live["itinerary_revision"])
        home = "me/plans/?scope=organized&view=home"
        self.assertEqual(len(self.get(self.host_api, home)["items"]), 1)
        now = timezone.now()
        plan = Plan.objects.filter(uuid=live["id"])
        plan.update(meet_at=now - timedelta(hours=2), starts_at=now - timedelta(hours=1))
        self.assertEqual(self.get(self.host_api, home)["items"], [])
        self.assertEqual(self.get(self.host_api, path)["lifecycle"], "expired")

        plan.update(lifecycle=Plan.Lifecycle.CONFIRMED)
        running = self.get(self.host_api, home)["items"][0]
        self.assertIn("manage", running["allowed_actions"])
        self.assertNotIn("edit", running["allowed_actions"])
        pending = self.get(self.host_api, path + "applications/?status=pending")["items"][0]
        self.assertEqual(pending["allowed_actions"], [])

        plan.update(ends_eta=now - timedelta(minutes=1))
        self.assertEqual(self.get(self.host_api, home)["items"], [])
        past = self.get(self.host_api, "me/plans/?scope=organized")["items"][0]
        self.assertEqual(past["lifecycle"], "completed")
        self.assertEqual(past["allowed_actions"], ["briefing"])
        self.get(self.host_api, path + "briefing/")

    def test_home_prioritizes_active_membership_before_pagination_and_redacts_details(self):
        home = "me/plans/?view=home"
        self.get(self.public_api, home, 401)
        upcoming, upcoming_path = self.create_plan()
        member = self.apply(self.member_api, upcoming_path, upcoming["itinerary_revision"])
        approved = self.write(self.host_api, "post", upcoming_path + f"applications/{member['application_id']}/decision/", {
            "decision": "approve", "revision": member["revision"],
        })
        self.write(self.host_api, "post", upcoming_path + "confirm/", {"revision": approved["revision"]})
        meet = timezone.now() + timedelta(hours=5)
        Plan.objects.filter(uuid=upcoming["id"]).update(meet_at=meet, starts_at=meet + timedelta(minutes=30))

        changed, changed_path = self.create_plan()
        self.apply(self.member_api, changed_path, changed["itinerary_revision"])
        Participant.objects.filter(plan__uuid=changed["id"], user=self.reader).update(
            status=Participant.Status.RECONFIRM, reconfirm_due_at=timezone.now() + timedelta(hours=2),
        )
        old, old_path = self.create_plan()
        self.apply(self.member_api, old_path, old["itinerary_revision"])
        Participant.objects.filter(plan__uuid=old["id"], user=self.reader).update(status=Participant.Status.WITHDRAWN)

        response = self.get(self.member_api, home + "&limit=1")
        first = response["items"][0]
        self.assertEqual(first["id"], changed["id"])
        self.assertEqual(first["home_attention"], "itinerary_changed")
        self.assertTrue(first["has_route"])
        self.assertEqual(first["server_time"], response["server_time"])
        self.assertIsNotNone(first["action_due_at"])
        self.assertFalse({"meeting", "transport_note", "requirements", "route_preview_lines"} & first.keys())
        remaining = self.get(self.member_api, home + "&limit=1&cursor=" + response["next_cursor"])
        self.assertEqual(remaining["items"][0]["id"], upcoming["id"])
        self.assertEqual(remaining["items"][0]["home_attention"], "upcoming_meeting")
        self.assertIsNone(remaining["next_cursor"])
        self.assertEqual(self.get(self.other_api, home)["items"], [])

        self.route.status = Route.Status.WITHDRAWN
        self.route.save(update_fields=["status"])
        by_id = {row["id"]: row for row in self.get(self.member_api, home)["items"]}
        self.assertEqual(by_id[upcoming["id"]]["home_attention"], "route_unavailable")

    def test_home_cancellation_is_unread_until_existing_notice_is_acknowledged(self):
        plan, path = self.create_plan()
        p = self.apply(self.member_api, path, plan["itinerary_revision"])
        self.write(self.host_api, "post", path + "cancel/", {"revision": p["revision"], "reason": "暴雨取消"})
        home = "me/plans/?view=home"
        self.assertEqual(self.get(self.host_api, home)["items"], [])
        self.assertEqual(self.get(self.other_api, home)["items"], [])
        affected = self.get(self.member_api, home)["items"][0]
        notice = f"me/plan-notifications/{affected['home_notice_id']}/read/"
        self.assertEqual(affected["home_attention"], "plan_cancelled")
        self.assertEqual(affected["cancel_reason"], "暴雨取消")
        self.assertEqual(self.get(self.member_api, path)["lifecycle"], "cancelled")
        self.assertEqual(self.other_api.post(BASE + notice).status_code, 404)
        self.assertEqual(self.member_api.post(BASE + notice).status_code, 204)
        self.assertEqual(self.get(self.member_api, home)["items"], [])
        self.assertEqual(self.get(self.member_api, path)["cancel_reason"], "暴雨取消")

    def test_incomplete_private_draft_stays_private_and_retry_conflict_is_detected(self):
        payload = {"client_uuid": str(uuid4()), "title": "个人行程草稿"}
        key = str(uuid4())
        draft = self.write(self.host_api, "post", "plans/", payload, 201, key)
        self.write(self.host_api, "post", "plans/", {**payload, "title": "修改内容"}, 409, key)
        self.get(self.member_api, f"plans/{draft['id']}/", 404)
        mine = self.get(self.host_api, "me/plans/?scope=drafts")
        self.assertEqual([item["id"] for item in mine["items"]], [draft["id"]])
        self.assertEqual(Plan.objects.count(), 1)
