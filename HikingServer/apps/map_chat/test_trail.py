from datetime import timedelta

from django.test import TestCase
from django.utils.timezone import now

from hiking_plans.models import Participant, Plan
from hiking_plans.presentation import plan_query
from hiking_routes.models import Route, RouteVersion

from .models import Room
from .test_chat import Base, text, uid
from .trail import expire_teams

ROOT = "plan-live/"


class TrailTests(Base, TestCase):
    def setUp(self):
        super().setUp()
        self.key = uid()
        self.team = self.live_plan()
        self.detail = ROOT + self.team["plan_id"] + "/"
        self.roompath = "rooms/" + self.team["room_id"] + "/"
        self.code = self.team["code"]

    def apply(self, action="apply", status=200):
        return self.call(ROOT + "join/", dict(code=self.code, action=action), status=status)

    def approve(self):
        self.login(self.b)
        self.assertEqual(self.apply()["status"], "pending")
        self.login(self.a)
        request = self.call(self.detail)["requests"][0]
        return self.call(self.detail, dict(action="approve", target_id=request["id"]))

    def test_lifecycle(self):
        self.assertEqual(self.call(self.detail), self.team)
        self.assertEqual(plan_query().get().uuid.hex, self.team["plan_id"].replace("-", ""))
        self.login(self.b)
        self.assertEqual(self.apply("preview")["status"], "available")
        self.call(self.detail, status=403)
        self.assertEqual(self.apply()["status"], "pending")
        self.assertEqual(self.apply("withdraw")["status"], "available")
        result = self.approve()
        self.assertEqual(len(result["members"]), 2)
        self.login(self.b)
        self.assertEqual(self.apply("status")["status"], "member")
        self.assertNotIn("code", self.call(self.detail))
        self.call(self.detail, dict(action="end"), status=403)
        path = self.roompath + "messages/"
        self.call(path, text(), status=201)
        self.login(self.a)
        self.assertEqual(len(self.call(path)["items"]), 1)
        self.assertEqual(self.call(self.detail, dict(action="end"))["lifecycle"], "ended")
        self.assertEqual(len(self.call(path)["items"]), 1)
        self.assertFalse(self.call(ROOT)["items"])

    def test_positions_and_revocation(self):
        detail = self.approve()
        root = "teams/" + self.team["plan_id"] + "/"
        self.login(self.b)
        current = self.call(self.detail)
        start = dict(
            takeover=False,
            policy_version=1,
            client_session_id=uid(),
            member_revision=detail["member_revision"],
            itinerary_revision=1,
        )
        lease = self.call(root + "live/", start)
        path = root + "live/" + lease["session_id"] + "/"
        self.call(
            path,
            dict(
                generation=lease["generation"],
                seq="1",
                sampled_at=now().isoformat(),
                member_revision=detail["member_revision"],
                point=dict(lon=110, lat=30),
                accuracy_m=10,
            ),
            method="put",
        )
        self.login(self.a)
        self.assertEqual(self.call(root + "positions/")["items"][0]["author"]["id"], current["my_id"])
        self.call(self.detail, dict(action="remove", target_id=current["my_id"]))
        self.assertFalse(self.call(root + "positions/")["items"])
        self.login(self.b)
        self.call(root + "positions/", status=403)
        self.call(self.detail, status=403)

    def test_same_installation_restarts_team_sharing_without_takeover(self):
        from accounts.services.device_session_service import DeviceSessionService

        path = f"teams/{self.team['plan_id']}/live/"
        body = dict(takeover=False, policy_version=1, member_revision=self.team["member_revision"],
                    itinerary_revision=self.team["itinerary_revision"])
        self.api.force_authenticate(user=None)
        first_device = uid()

        def login_device(device):
            auth = DeviceSessionService.activate_and_issue_tokens(
                user=self.a, bundle_id="cn.zhaodk.test", device_id=device,
            )
            self.api.credentials(HTTP_AUTHORIZATION="Bearer " + auth["access_token"])

        login_device(first_device)
        original = self.call(path, dict(body, client_session_id=uid()))
        login_device(first_device)
        next_client = uid()
        restarted = self.call(path, dict(body, client_session_id=next_client))
        self.assertNotEqual(original["session_id"], restarted["session_id"])
        self.call(path + original["session_id"] + "/", method="delete")
        self.call(path + restarted["session_id"] + "/", dict(
            generation=restarted["generation"], seq="1", sampled_at=now().isoformat(),
            member_revision=body["member_revision"], point=dict(lon=110, lat=30), accuracy_m=10,
        ), method="put")

        login_device(uid())
        self.call(path, dict(body, client_session_id=next_client), status=409)
        with self.assertLogs("map_chat.sharing", level="WARNING") as logs:
            self.call(path, dict(body, client_session_id=uid()), status=409)
        self.assertIn("other_device", logs.output[0])
        self.call(path, dict(body, client_session_id=uid(), takeover=True))

    def test_missing_device_proof_never_silently_takes_over(self):
        path = f"teams/{self.team['plan_id']}/live/"
        body = dict(takeover=False, policy_version=1, member_revision=self.team["member_revision"],
                    itinerary_revision=self.team["itinerary_revision"])
        self.call(path, dict(body, client_session_id=uid()))
        with self.assertLogs("map_chat.sharing", level="WARNING") as logs:
            self.call(path, dict(body, client_session_id=uid()), status=409)
        self.assertIn("unknown_device", logs.output[0])

    def test_diagnostics_only_accept_bounded_categories_and_deduplicate(self):
        path = "client-diagnostics/"
        event = dict(kind="network", code=-1009, timestamp=int(now().timestamp()), request_id=uid())
        self.login(None)
        self.call(path, dict(events=[event]), status=401)
        self.login(self.a)
        with self.assertLogs("map_chat.urls", level="WARNING") as logs:
            for _ in range(2):
                self.assertTrue(self.call(path, dict(events=[event]))["ok"])
        self.assertEqual(len(logs.output), 1)
        self.assertIn(event["request_id"], logs.output[0])
        self.assertIn("code=-1009", logs.output[0])
        self.call(path, dict(events=[dict(event, location="private")]), status=400)
        self.call(path, dict(events=[event] * 21), status=400)
        self.call(path, dict(events=[event]), status=429)

    def test_default_member_card_visibility_waits_for_fresh_leader_position(self):
        path = f"teams/{self.team['plan_id']}/live/"
        body = dict(takeover=False, policy_version=1, member_revision=self.team["member_revision"],
                    itinerary_revision=self.team["itinerary_revision"], map_visible=True)
        lease = self.call(path, dict(body, client_session_id=uid()))
        state = self.call(self.detail)
        self.assertTrue(state["map_enabled"])
        self.assertFalse(state["map_visible"])
        self.call(path + lease["session_id"] + "/", dict(
            generation=lease["generation"], seq="1", sampled_at=now().isoformat(),
            member_revision=body["member_revision"], point=dict(lon=110, lat=30), accuracy_m=10,
        ), method="put")
        self.assertTrue(self.call(self.detail)["map_visible"])
        self.call(self.detail, dict(action="map_visibility", map_visible=False))
        self.assertFalse(self.call(self.detail)["map_enabled"])

    def test_transfer(self):
        self.approve()
        self.login(self.b)
        target = self.call(self.detail)["my_id"]
        self.login(self.a)
        self.call(self.detail, dict(action="transfer", target_id=target))
        self.call(self.detail, dict(action="leave"), status=409)
        self.login(self.b)
        self.assertEqual(self.call(self.detail, dict(action="accept_transfer"))["role"], "leader")
        self.login(self.a)
        self.call(self.detail, dict(action="refresh_code"), status=403)
        self.call(self.detail, dict(action="leave"))
        self.call(self.detail, status=403)

    def test_route(self):
        self.approve()
        route = Route.objects.create(destination=self.dest, status="published")
        v = RouteVersion.objects.create(
            route=route,
            title="甲",
            version_no=1,
            primary_destination=self.dest,
            distance_m=231,
            geometry=dict(type="MultiLineString", coordinates=[[[110, 30], [110, 31]]]),
        )
        route.published_version = v
        route.save()
        body = dict(action="publish", route_version_id=str(v.uuid), route_revision=0)
        key = uid()
        self.assertEqual(self.call(self.detail, body, key=key)["route_revision"], 1)
        self.assertEqual(self.call(self.detail, body, key=key)["route_revision"], 1)
        self.call(self.detail, body, status=409)
        self.login(self.b)
        self.assertTrue(self.call(self.detail, dict(action="adopt", route_revision=1))["adopted_by_me"])
        self.login(self.a)
        self.assertEqual(self.call(self.detail)["adopted_count"], 1)
        self.assertEqual(
            self.call(self.detail, dict(action="clear", route_revision=1))["adopted_count"],
            0,
        )

    def test_creation_and_editing_are_plan_only(self):
        self.assertEqual(self.api.post("/api/v1/hiking/map-chat/trail-teams/", {}).status_code, 404)
        self.call(self.detail, dict(action="edit", title="新计划名"), status=400)
        self.assertEqual(Plan.objects.count(), 1)

    def test_expiration(self):
        self.call(self.detail, dict(action="refresh_code"))
        self.apply(status=404)
        self.call(self.detail, dict(action="extend"))
        Plan.objects.update(ends_eta=now() - timedelta(seconds=1))
        self.call(self.roompath + "messages/", text(), status=409)
        expire_teams()
        self.assertEqual(Room.objects.get(uuid=self.team["room_id"]).state, "read_only")

    def test_member_update_keeps_unaffected_lease_but_rejects_late_restarts(self):
        root = "teams/" + self.team["plan_id"] + "/live/"
        body = dict(
            takeover=False,
            policy_version=1,
            client_session_id=uid(),
            member_revision=self.team["member_revision"],
            itinerary_revision=1,
        )
        lease = self.call(root, body)
        path = root + lease["session_id"] + "/"
        team = self.approve()
        update = dict(
            generation=lease["generation"],
            seq="1",
            sampled_at=now().isoformat(),
            member_revision=body["member_revision"],
            point=dict(lon=110, lat=30),
            accuracy_m=5,
        )
        self.call(path, update, method="put", status=409)
        body["member_revision"] = update["member_revision"] = team["member_revision"]
        self.call(path, update, method="put")
        self.call(path, method="delete")
        self.call(root, body, status=409)

    def test_reject_then_reapply_and_capacity(self):
        self.login(self.b)
        self.apply()
        self.login(self.a)
        target = self.call(self.detail)["requests"][0]["id"]
        self.call(self.detail, dict(action="reject", target_id=target))
        self.login(self.b)
        self.assertEqual(self.apply("status")["status"], "rejected")
        self.approve()
        Plan.objects.filter(uuid=self.team["plan_id"]).update(max_people=2)
        self.login(self.c)
        self.apply(status=409)

    def test_membership_revocation_and_capacity(self):
        self.approve()
        self.login(self.c)
        self.apply()
        self.login(self.a)
        self.call(
            self.detail,
            dict(action="approve", target_id=self.call(self.detail)["requests"][0]["id"]),
        )
        self.call(self.detail, dict(action="edit", max_people=2), status=400)
        p = Participant.objects.get(user=self.b)
        p.status = "removed"
        p.save()
        self.login(self.b)
        self.call(self.detail, status=403)
        self.call("teams/" + self.team["plan_id"] + "/positions/", status=403)

    def test_ending_recordings_requires_every_member_and_rejects_late_ids(self):
        self.approve()
        aid, bid = uid(), uid()
        self.call(self.detail, dict(action="resume_activity", activity_id=aid))
        self.assertEqual(
            self.call(self.detail, dict(action="finish_activity", activity_id=aid))["lifecycle"],
            "active",
        )
        second = uid()
        self.call(self.detail, dict(action="resume_activity", activity_id=second))
        self.call(self.detail, dict(action="finish_activity", activity_id=aid), status=409)
        self.call(self.detail, dict(action="resume_activity", activity_id=aid), status=409)
        self.login(self.c)
        self.call(self.detail, dict(action="finish_activity", activity_id=bid), status=403)
        self.login(self.b)
        self.assertEqual(
            self.call(self.detail, dict(action="finish_activity", activity_id=bid))["lifecycle"],
            "active",
        )
        self.login(self.a)
        for _ in range(2):
            self.assertEqual(
                self.call(self.detail, dict(action="finish_activity", activity_id=second))["lifecycle"],
                "ended",
            )

    def test_leave_rechecks_all_finished(self):
        self.approve()
        self.call(self.detail, dict(action="finish_activity"))
        self.login(self.b)
        self.call(self.detail, dict(action="leave"))
        self.call(self.detail, dict(action="finish_activity"), status=403)
        self.login(self.a)
        self.assertEqual(self.call(self.detail)["lifecycle"], "ended")

    def test_two_ended_teams_keep_eight_unread_until_read_or_revoked(self):
        from django.utils.dateparse import parse_datetime

        from .models import TeamMember

        paths = []
        for index in range(2):
            if index:
                self.team = self.live_plan()
                self.code = self.team["code"]
                self.detail = ROOT + self.team["plan_id"] + "/"
            self.approve()
            path = "rooms/" + self.team["room_id"] + "/"
            paths.append(path)
            self.login(self.b)
            for i in range(4):
                self.call(path + "messages/", text(f"消息 {i}"), status=201)
            self.login(self.a)
            self.call(self.detail, {"action": "end"})
        Plan.objects.update(ends_eta=now() - timedelta(days=3))

        def sync(token=None):
            data = {"mode": "bootstrap", "request_id": uid()}
            if token:
                data.update(mode="delta", token=token)
            return self.call("inbox/sync/", data)

        first = sync()
        self.assertEqual(first["counters"]["badge"], 8)
        self.assertEqual(first["counters"]["unread_threads"], 2)
        self.assertEqual(len(first["upserts"]), 2)
        for item in first["upserts"]:
            self.assertTrue(item["team_ended"])
            self.assertEqual(item["unread"], 4)
            self.assertGreater(parse_datetime(item["valid_until"]), now() + timedelta(minutes=115))
        self.assertEqual(self.call("inbox/")["badge"], 8)
        unchanged = sync(first["next_token"])
        self.assertEqual(unchanged["state"], "unchanged")
        self.assertEqual(unchanged["upserts"], [])
        token = unchanged["next_token"]
        for path, badge in zip(paths, (4, 0), strict=True):
            room = self.call(path)
            self.assertTrue(room["team_ended"])
            self.assertEqual(room["state"], "read_only")
            self.assertEqual(room["capabilities"], ["read"])
            self.assertEqual(room["team"]["members"], [])
            self.assertGreater(parse_datetime(room["read_valid_until"]), now())
            self.assertLessEqual(parse_datetime(room["write_valid_until"]), now())
            history = self.call(path + "messages/")
            self.assertEqual(len(history["items"]), 4)
            self.call(path + "messages/", text(), status=403)
            updated = self.call(path + "me/", {"read_through": history["items"][-1]["publish_seq"]}, "patch")
            self.assertTrue(updated["team_ended"])
            self.assertEqual(updated["unread"], 0)
            change = sync(token)
            self.assertEqual(change["counters"]["badge"], badge)
            token = change["next_token"]
        TeamMember.objects.filter(user=self.a).update(terminal_readable=False)
        change = sync(token)
        self.assertEqual(len(change["removals"]), 2)
        self.assertTrue(all(r["reason"] == "revoked" for r in change["removals"]))
        self.call(paths[0], status=403)
        self.call(paths[0] + "messages/", status=403)

    def test_expiry_transition_before_background_cleanup(self):
        from django.utils.dateparse import parse_datetime

        due = now() + timedelta(seconds=45)
        Plan.objects.update(ends_eta=due)
        active = self.call(self.roompath)
        self.assertFalse(active["team_ended"])
        self.assertEqual(parse_datetime(active["read_valid_until"]), due)
        self.assertEqual(parse_datetime(active["write_valid_until"]), due)
        first = self.call("inbox/sync/", {"mode": "bootstrap", "request_id": uid()})
        follow = self.call("inbox/sync/", {"mode": "delta", "request_id": uid(), "token": first["next_token"]})
        self.assertEqual(follow["upserts"], [])
        Plan.objects.update(ends_eta=now() - timedelta(seconds=1))
        room = self.call(self.roompath)
        self.assertTrue(room["team_ended"])
        self.assertEqual(room["state"], "read_only")
        self.assertEqual(room["capabilities"], ["read"])
        self.assertEqual(room["team"]["members"], [])
        self.assertGreater(parse_datetime(room["read_valid_until"]), now())
        self.call(self.roompath + "messages/", text(), status=409)
        delta = self.call("inbox/sync/", {"mode": "delta", "request_id": uid(), "token": first["next_token"]})
        self.assertTrue(delta["upserts"][0]["team_ended"])

    def test_cancelled_team_keeps_history_only_for_authorized_members(self):
        self.approve()
        plan = Plan.objects.get(uuid=self.team["plan_id"])
        plan.lifecycle = "cancelled"
        plan.save(update_fields=["lifecycle"])
        self.login(self.b)
        room = self.call(self.roompath)
        self.assertTrue(room["team_ended"])
        self.assertEqual(room["capabilities"], ["read"])
        self.assertEqual(self.call("inbox/")["items"][0]["team_ended"], True)
        self.login(self.c)
        self.call(self.roompath, status=403)
        self.assertFalse(self.call("inbox/")["items"])

    def test_team_only_route(self):
        source = dict(title="私有环线", geometry=dict(type="MultiLineString",
                      coordinates=[[[110, 30], [110, 31], [110, 30]]]),
                      waypoints=[dict(name="休息点", lat=30, lon=110)])
        body = dict(action="publish", private_route=source, route_revision=0)
        key = uid()
        result = self.call(self.detail, body, key=key)
        self.assertTrue(result["team_only"])
        self.assertEqual(result, self.call(self.detail, body, key=key))
        self.assertFalse(RouteVersion.objects.exists())
        self.assertIsNone(Plan.objects.get().route_version_id)
        path = self.detail + "route/" + result["route_version_id"] + "/"
        self.assertTrue(self.call(self.roompath)["team"]["team_only"])
        self.login(self.b)
        self.call(path, status=403)
        self.assertNotIn("route_title", self.apply("preview"))
        self.approve()
        self.login(self.b)
        snapshot = self.call(path)
        self.assertEqual(snapshot["geometry"], source["geometry"])
        self.assertEqual(snapshot["waypoints"][0]["name"], "休息点")
        self.call(self.detail, dict(body, route_revision=1), status=403)
        self.assertEqual(self.call(self.detail, dict(action="adopt", route_revision=1))["adopted_count"], 1)
        self.call(self.detail, dict(action="leave"))
        self.call(path, status=403)
        self.login(self.a)
        new = self.call(self.detail, dict(body, route_revision=1))
        self.call(path, status=404)
        self.call(self.detail, dict(action="clear", route_revision=2))
        self.call(self.detail + "route/" + new["route_version_id"] + "/", status=404)

    def test_reject_invalid_private_route_and_media(self):
        source = dict(title="test", geometry=dict(type="MultiLineString", coordinates=[[[0, 0], [0, 0]]]))
        body = dict(action="publish", private_route=source, route_revision=0)
        self.call(self.detail, body, status=422)
        self.call(self.detail, dict(body, route_version_id=uid()), status=400)
        self.call(self.detail, dict(body, private_route=dict(source, photos=["secret"])), status=400)
        self.assertEqual(self.call(self.detail)["route_revision"], 0)

    def test_cross_destination_keeps_plan(self):
        route = Route.objects.create(status="published")
        v = RouteVersion.objects.create(route=route, title="附近", version_no=1, distance_m=100,
            geometry=dict(type="MultiLineString", coordinates=[[[110, 30], [110, 31]]]))
        route.published_version = v
        route.save()
        before = Plan.objects.get()
        result = self.call(self.detail, dict(action="publish", route_version_id=str(v.uuid), route_revision=0))
        self.assertEqual(result["route_version_id"], str(v.uuid))
        self.assertEqual(Plan.objects.get().destination_id, before.destination_id)
        self.assertEqual(Plan.objects.get().route_version_id, before.route_version_id)

    def test_private_photos_are_opt_in_and_team_scoped(self):
        import base64
        from io import BytesIO
        from PIL import Image

        # Real imported routes regularly exceed the chat message size limit.
        line = [[110 + i / 100000, 30] for i in range(6500)]
        source = dict(title="私有", geometry=dict(type="MultiLineString", coordinates=[line]), team_photos=["bad"])
        body = dict(action="publish", private_route=source, route_revision=0)
        self.call(self.detail, body, status=422)
        photo = BytesIO()
        Image.new("RGB", (32, 32)).save(photo, "JPEG", comment=b"unshared metadata")
        source["team_photos"] = [base64.b64encode(photo.getvalue()).decode()]
        result = self.call(self.detail, body)
        self.assertNotIn("team_photos", result)
        path = self.detail + "route/" + result["route_version_id"] + "/"
        item = self.call(path)
        self.assertEqual(len(item["geometry"]["coordinates"][0]), len(line))
        self.assertNotIn(b"unshared metadata", base64.b64decode(item["team_photos"][0]))
        self.call(self.detail, dict(action="end"))
        self.call(path, status=404)

    def test_owned_private_track_is_owner_only(self):
        route = Route.objects.create(status="withdrawn", owner=self.a)
        version = RouteVersion.objects.create(route=route, title="私有", version_no=1, distance_m=100,
            geometry=dict(type="MultiLineString", coordinates=[[[110, 30], [110, 31]]]))
        route.published_version = version
        route.save()
        path = ROOT + "library/" + str(version.uuid) + "/"
        item = self.call(path)
        self.assertTrue(item["team_only"])
        self.assertNotEqual(item["version_id"], str(version.uuid))
        self.approve()
        self.login(self.b)
        self.call(path, status=404)
        self.login(self.a)
        route.withdrawal_requires_operator = True
        route.save()
        self.call(path, status=404)
