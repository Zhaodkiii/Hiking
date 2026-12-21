from datetime import timedelta

from django.test import TestCase
from django.utils.timezone import now

from hiking_plans.models import Participant, Plan
from hiking_plans.outings import instant, today
from hiking_plans.presentation import plan_query
from hiking_routes.models import Route, RouteVersion

from .models import Room, TrailTeam
from .test_chat import Base, text, uid
from .trail import expire_teams

ROOT = "trail-teams/"


class TrailTests(Base, TestCase):
    def setUp(self):
        super().setUp()
        self.key = uid()
        self.team = self.call(ROOT, {}, key=self.key)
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
        self.assertEqual(self.call(ROOT, {}, key=self.key), self.team)
        self.assertFalse(plan_query().exists())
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
        self.call(self.detail, dict(action="rename", title="abc"), status=403)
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
        created = self.call(ROOT, dict(route_version_id=str(v.uuid)))
        self.assertEqual(created["route_revision"], 1)
        self.assertEqual(created["route_version_id"], str(v.uuid))
        self.assertIsNone(created["destination_id"])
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

    def public_details(self):
        return dict(
            title="云海",
            destination_id=str(self.dest.uuid),
            day=(today() + timedelta(days=5)).isoformat(),
            departure="06:30",
            meeting="东门",
            recruiting=True,
            max_people=3,
        )

    def test_edit_reschedule_clear_and_use_immediately(self):
        details = self.public_details()
        result = self.call(self.detail, dict(action="edit", **details))
        self.assertEqual({k: result[k] for k in details}, details)
        self.assertEqual(result["destination_name"], self.dest.name)
        self.assertEqual(result["room_id"], self.team["room_id"])
        plan = Plan.objects.get(uuid=result["plan_id"])
        self.assertGreaterEqual(plan.ends_eta, instant(today() + timedelta(days=6)))
        self.assertEqual(plan.visibility, "public")
        self.assertEqual(self.call(ROOT), {"items": [result]})
        self.call(self.roompath + "messages/", text(), status=201)
        self.call(
            "teams/" + result["plan_id"] + "/live/",
            dict(
                takeover=False,
                policy_version=1,
                client_session_id=uid(),
                member_revision=result["member_revision"],
                itinerary_revision=1,
            ),
        )
        updated = self.call(
            self.detail,
            dict(
                action="edit",
                day=None,
                destination_id=None,
                departure=None,
                meeting=None,
                recruiting=False,
            ),
        )
        for field in ["day", "destination_id", "destination_name", "departure"]:
            self.assertIsNone(updated[field])
        self.assertEqual(updated["meeting"], "")
        self.assertEqual(updated["title"], result["title"])
        self.assertFalse(updated["recruiting"])
        self.assertEqual(Plan.objects.count(), 1)

    def test_invalid_team_fields(self):
        for body in [
            dict(source_id=uid()),
            dict(day="2027-02-30"),
            dict(departure="24:10"),
            dict(max_people=1),
            dict(max_people=1001),
            dict(destination_id=uid()),
            dict(recruiting=True, day=today().isoformat()),
            dict(recruiting=True, destination_id=str(self.dest.uuid)),
        ]:
            self.call(ROOT, body, status=400)
        self.call(self.detail, dict(action="edit", route_version_id=uid()), status=400)
        self.call(ROOT, dict(route_version_id=uid()), status=409)
        self.assertEqual(Plan.objects.count(), 1)

    def test_public_join_same_plan_member_room_and_code_isolation(self):
        result = self.call(ROOT, self.public_details())
        detail = ROOT + result["plan_id"] + "/"
        self.login(self.b)
        body = dict(action="apply", plan_id=result["plan_id"])
        path = ROOT + "join/"
        self.call(path, dict(body, code=result["code"]), status=400)
        self.call(path, dict(action="apply"), status=400)
        self.call(path, dict(body, plan_id=self.team["plan_id"]), status=404)
        self.assertEqual(self.call(path, dict(body, action="preview"))["status"], "available")
        self.assertEqual(self.call(path, body)["status"], "pending")
        self.assertEqual(self.call(path, dict(body, action="withdraw"))["status"], "available")
        self.assertEqual(self.call(path, body)["status"], "pending")
        self.call(detail, status=403)
        self.login(self.a)
        pending = self.call(detail, dict(action="revoke_code"))["requests"][0]
        self.call(detail, dict(action="approve", target_id=pending["id"]))
        self.login(self.b)
        self.assertEqual(self.call(path, dict(body, action="status"))["status"], "member")
        self.assertEqual(self.call(ROOT)["items"][0]["room_id"], result["room_id"])
        self.assertEqual(
            Participant.objects.get(user=self.b).plan.uuid.hex,
            result["plan_id"].replace("-", ""),
        )
        self.call(detail, dict(action="edit", recruiting=False), status=403)

    def test_public_applications_expire_on_close_but_invited_stay(self):
        self.call(self.detail, dict(action="edit", **self.public_details()))
        self.login(self.b)
        body = dict(action="apply", plan_id=self.team["plan_id"])
        self.call(ROOT + "join/", body)
        self.login(self.a)
        target = self.call(self.detail)["requests"][0]["id"]
        self.login(self.c)
        self.apply()
        self.login(self.a)
        data = self.call(self.detail, dict(action="edit", recruiting=False))
        self.assertEqual(len(data["requests"]), 1)
        self.call(self.detail, dict(action="approve", target_id=target), status=409)
        self.call(self.detail, dict(action="approve", target_id=data["requests"][0]["id"]))
        self.login(self.b)
        self.call(ROOT + "join/", body, status=404)

    def test_expiration(self):
        self.call(self.detail, dict(action="refresh_code"))
        self.apply(status=404)
        self.call(self.detail, dict(action="extend"))
        TrailTeam.objects.update(expires_at=now() - timedelta(seconds=1))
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
        self.call(self.detail, dict(action="edit", max_people=2), status=409)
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
                self.team = self.call(ROOT, {})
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
        TrailTeam.objects.update(expires_at=now() - timedelta(days=3))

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
        TrailTeam.objects.update(expires_at=due)
        active = self.call(self.roompath)
        self.assertFalse(active["team_ended"])
        self.assertEqual(parse_datetime(active["read_valid_until"]), due)
        self.assertEqual(parse_datetime(active["write_valid_until"]), due)
        first = self.call("inbox/sync/", {"mode": "bootstrap", "request_id": uid()})
        follow = self.call("inbox/sync/", {"mode": "delta", "request_id": uid(), "token": first["next_token"]})
        self.assertEqual(follow["upserts"], [])
        TrailTeam.objects.update(expires_at=now() - timedelta(seconds=1))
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
