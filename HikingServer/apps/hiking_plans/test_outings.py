from datetime import timedelta
from django.core.cache import caches
from django.core.cache.backends.locmem import LocMemCache
from django.test import TestCase, override_settings
from map_chat.models import Room
from . import test_plans
from .models import Outing, PlanBlock, Plan
from .outings import today


@override_settings(IM_ENABLED=True, IM_TRAIL_TEAMS=True, IM_TEAM_LIVE=True, IM_TEXT_ENABLED=True)
class OutingTests(TestCase):
    setUpTestData = classmethod(test_plans.PlanWorkflowTests.setUpTestData.__func__)
    def setUp(self):
        self.assertIsInstance(caches["map_chat"], LocMemCache)
        caches["map_chat"].clear()
        test_plans.PlanWorkflowTests.setUp(self)

    write = test_plans.PlanWorkflowTests.write
    get = test_plans.PlanWorkflowTests.get

    def register(self, client, **kw):
        data = dict(destination_id=str(self.place.uuid), day=str(today()+timedelta(days=3)),
                    visible=True, invites=True, note="早起", departure="07:00")
        return self.write(client, "post", "outings/solo/", {**data, **kw})["id"]

    def calendar(self, client):
        return self.get(client, f"outings/calendar/?destination_id={self.place.uuid}&day={today()+timedelta(days=3)}")

    def test_plaza_month(self):
        last = self.register(self.member_api, day=str(today() + timedelta(days=29)))
        self.register(self.other_api, day=str(today() + timedelta(days=30)))
        url = f"outings/calendar/?destination_id={self.place.uuid}&day={today()}&days=30&plaza=true"
        self.assertEqual([p["id"] for p in self.get(self.host_api, url)["people"]], [last])

    def test_plaza_visibility(self):
        from hiking_routes.models import HikingProfile
        look = dict(hair=0, hat=0, coat=1, gear=2, skill=3, character="Russell")
        profile, _ = HikingProfile.objects.update_or_create(
            user=self.reader, defaults={"is_public": True, "plaza_look": look})
        self.register(self.member_api)
        self.register(self.other_api, visible=False)
        self.create_team()
        url = f"outings/calendar/?destination_id={self.place.uuid}&day={today()}&days=7"
        self.assertFalse(self.get(self.host_api, url)["people"])
        result = self.get(self.host_api, url + "&plaza=true")
        self.assertEqual(len(result["people"]), 1)
        self.assertEqual(result["people"][0]["look"], look)
        profile.is_public = False
        profile.save(update_fields=["is_public"])
        self.assertIsNone(self.get(self.host_api, url + "&plaza=true")["people"][0]["look"])
        self.assertEqual(result["teams"][0]["day"], str(today() + timedelta(days=3)))
        self.assertFalse({"members", "meeting", "room_id"} & result["teams"][0].keys())
        self.assertFalse(self.get(self.public_api, url + "&plaza=true")["people"])

    def test_plaza_team_looks(self):
        from hiking_routes.models import HikingProfile
        leader = dict(hair=1, hat=2, coat=3, gear=0, skill=1)
        guest = dict(leader, coat=4, gear=2)
        HikingProfile.objects.update_or_create(user=self.host, defaults=dict(is_public=True, plaza_look=leader))
        profile, _ = HikingProfile.objects.update_or_create(user=self.reader, defaults=dict(is_public=True, plaza_look=guest))
        pid = self.create_team()["plan_id"]
        url = f"outings/calendar/?destination_id={self.place.uuid}&day={today()}&days=7&plaza=true"

        def cast(client):
            return self.get(client, url)["teams"][0]["member_looks"]

        self.apply(pid)
        self.assertEqual(cast(self.member_api), [leader])
        path = "map-chat/plan-live/" + pid + "/"
        request = self.get(self.host_api, path)["requests"][0]
        self.write(self.host_api, "post", path, dict(action="approve", target_id=request["id"]))
        self.assertEqual(cast(self.other_api), [leader, guest])
        self.assertEqual(cast(self.member_api), [guest, leader])
        block = PlanBlock.objects.create(blocker=self.other, blocked=self.reader)
        self.assertEqual(cast(self.other_api), [leader, None])
        block.delete()
        self.assertEqual(cast(self.public_api), [leader, guest])
        profile.plaza_look = dict(guest, hat=1)
        profile.save(update_fields=["plaza_look"])
        self.assertEqual(cast(self.host_api), [leader, profile.plaza_look])
        profile.is_public = False
        profile.save(update_fields=["is_public"])
        self.assertEqual(cast(self.other_api), [leader, None])
        self.assertEqual(cast(self.member_api), [profile.plaza_look, leader])
        self.assertEqual(cast(self.public_api), [leader, None])
        self.assertNotIn("member_looks", self.calendar(self.host_api)["teams"][0])

    def test_private_and_change(self):
        uid = self.register(self.member_api, visible=False)
        self.assertFalse(self.calendar(self.host_api)["people"])
        self.assertEqual(self.calendar(self.public_api)["days"][0]["count"], 1)
        self.write(self.host_api, "post", "outings/contact/", dict(id=uid), 404)
        self.register(self.member_api, id=uid, revision=1, day=str(today()+timedelta(days=4)))
        self.assertFalse(self.calendar(self.member_api)["days"])
        self.write(self.host_api, "post", "outings/cancel/", dict(id=uid, revision=2), 404)
        self.write(self.member_api, "post", "outings/cancel/", dict(id=uid, revision=2))
        self.assertFalse(Outing.objects.exists())

    def create_team(self, public=True):
        from .outings import instant
        self.departure = instant(today() + timedelta(days=3)) + timedelta(hours=8)
        fields = test_plans.PlanWorkflowTests.draft_data(self)
        fields.update(route_version_id=None, public_meet_area="", visibility="public" if public else "invite")
        draft = self.write(self.host_api, "post", "plans/", fields, 201)
        self.write(self.host_api, "post", f"plans/{draft['id']}/publish/", {"revision": draft["revision"]})
        return self.get(self.host_api, f"map-chat/plan-live/{draft['id']}/")

    def apply(self, pid):
        return test_plans.PlanWorkflowTests.apply(self, self.member_api, f"plans/{pid}/", 1)

    def test_public_listing_same_identity_and_room(self):
        self.register(self.member_api)
        created = self.create_team()
        pid = created["plan_id"]
        path = "map-chat/plan-live/" + pid + "/"
        before = self.calendar(self.member_api)
        listing = before["teams"][0]
        self.assertEqual(listing["id"], pid)
        self.assertEqual(listing["departure"], "08:00")
        self.assertFalse(listing["member"])
        self.assertFalse({"room_id", "meeting", "code", "members"} & listing.keys())
        self.assertEqual(before["days"][0]["count"], 2)
        self.apply(pid)
        self.assertTrue(self.calendar(self.member_api)["teams"][0]["pending"])
        application = self.get(self.host_api, path)["requests"][0]
        self.write(self.host_api, "post", path, dict(action="approve", target_id=application["id"]))
        joined = self.calendar(self.member_api)
        self.assertTrue(joined["teams"][0]["member"])
        self.assertFalse(joined["people"])
        self.assertEqual(joined["days"][0]["count"], 2)
        self.assertEqual(joined["days"][0]["my_teams"][0]["id"], pid)
        self.assertFalse(self.calendar(self.other_api)["days"][0]["my_teams"])
        self.assertEqual(self.get(self.member_api, "map-chat/plan-live/")["items"][0]["room_id"], created["room_id"])
        self.write(self.host_api, "post", f"plans/{pid}/close-signup/", dict(revision=Plan.objects.get().revision))
        self.assertFalse(self.calendar(self.member_api)["teams"])
        self.assertEqual(self.get(self.member_api, path)["room_id"], created["room_id"])
        self.assertEqual(Plan.objects.count(), 1)
        self.assertEqual(Room.objects.filter(plan__isnull=False).count(), 1)

    def test_public_and_code_requests_share_one_membership(self):
        pid = self.create_team()["plan_id"]
        path = f"map-chat/plan-live/{pid}/"
        code = self.write(self.host_api, "post", path, {"action": "refresh_code"})["code"]
        application = self.apply(pid)
        for client in (self.member_api, self.other_api):
            response = self.write(client, "post", "map-chat/plan-live/join/", {"code": code, "action": "apply"})
            self.assertEqual(response["status"], "pending")
        self.assertEqual(Plan.objects.get().participants.count(), 2)
        current = self.write(self.host_api, "post", path, {"action": "revoke_code"})
        self.assertEqual([item["id"] for item in current["requests"]], [application["application_id"]])
        pending = self.get(self.host_api, f"plans/{pid}/applications/?status=pending")["items"]
        self.assertEqual([item["application_id"] for item in pending], [application["application_id"]])

    def test_only_invite_publishes_with_active_team_code(self):
        team = self.create_team(False)
        plan = Plan.objects.get()
        plan.meet_at = plan.starts_at - timedelta(minutes=30)
        plan.save()
        live = self.get(self.host_api, "map-chat/plan-live/" + team["plan_id"] + "/")
        self.assertEqual(live["departure"], "08:00")
        self.assertRegex(team["code"], r"^[0-9]{6}$")
        preview = self.write(self.member_api, "post", "map-chat/plan-live/join/",
                             {"code": team["code"], "action": "preview"})
        self.assertNotIn("code", preview)
        self.assertNotIn("code", self.create_team(True))

    def test_code_application_approved_from_plan_without_route_or_meeting(self):
        pid = self.create_team(False)["plan_id"]
        path = f"map-chat/plan-live/{pid}/"
        code = self.write(self.host_api, "post", path, {"action": "refresh_code"})["code"]
        self.write(self.member_api, "post", "map-chat/plan-live/join/", {"code": code, "action": "apply"})
        plan = Plan.objects.get()
        plan.meeting_details.delete()
        member = plan.participants.get()
        decision = self.write(self.host_api, "post", f"plans/{pid}/applications/{member.uuid}/decision/",
                              {"revision": plan.revision, "decision": "approve"})
        confirmed = self.write(self.host_api, "post", f"plans/{pid}/confirm/", {"revision": decision["revision"]})
        self.assertEqual(confirmed["lifecycle"], "confirmed")
        self.assertEqual(self.get(self.member_api, f"plans/{pid}/")["application_status"], "accepted")
        self.assertEqual(len(self.get(self.member_api, path)["members"]), 2)

    def test_moving_recruitment_keeps_room_but_closes_stale_requests(self):
        team = self.create_team()
        path = "map-chat/plan-live/" + team["plan_id"] + "/"
        self.apply(team["plan_id"])
        self.departure += timedelta(days=2)
        fields = test_plans.PlanWorkflowTests.draft_data(self)
        values = {k: fields[k] for k in ("meet_at", "starts_at", "signup_ends_at", "ends_eta")}
        values.update(revision=Plan.objects.get().revision, change_reason="日期调整")
        self.write(self.host_api, "patch", f"plans/{team['plan_id']}/", values)
        moved = self.get(self.host_api, path)
        self.assertEqual(moved["room_id"], team["room_id"])
        self.assertFalse(moved["requests"])
        self.assertFalse(self.calendar(self.member_api)["teams"])
        url = f"outings/calendar/?destination_id={self.place.uuid}&day={today()+timedelta(days=5)}"
        self.assertEqual(self.get(self.member_api, url)["teams"][0]["id"], team["plan_id"])

    def test_future_team_survives_previous_recording(self):
        from uuid import uuid4
        team = self.create_team()
        path = "map-chat/plan-live/" + team["plan_id"] + "/"
        activity = str(uuid4())
        for action in ("resume_activity", "finish_activity"):
            current = self.write(self.host_api, "post", path, dict(action=action, activity_id=activity))
            self.assertEqual(current["lifecycle"], "active")
        self.assertEqual(self.calendar(self.member_api)["teams"][0]["id"], team["plan_id"])

    def test_invite_calendar_is_personal_to_organizer(self):
        team = self.create_team(False)
        owner = self.calendar(self.host_api)
        self.assertEqual(owner["teams"][0]["visibility"], "invite")
        self.assertEqual(owner["days"][0]["my_teams"][0]["id"], team["plan_id"])
        self.assertEqual(owner["days"][0]["count"], 1)
        for api in (self.public_api, self.member_api, self.other_api):
            self.assertFalse(self.calendar(api)["teams"])
            self.assertFalse(self.calendar(api)["days"])

    def test_change_published_visibility(self):
        team = self.create_team(False)
        path = f"plans/{team['plan_id']}/"
        plan = Plan.objects.get()
        link = self.write(self.host_api, "post", path + "invites/",
                          {"expires_at": plan.signup_ends_at.isoformat()}, 201)
        patch = dict(revision=plan.revision, visibility="public")
        self.write(self.member_api, "patch", path, patch, 404)
        self.write(self.host_api, "patch", path, {**patch, "visibility": "private"}, 409)
        self.write(self.host_api, "patch", path, patch)
        self.assertEqual(self.calendar(self.public_api)["teams"][0]["visibility"], "public")
        self.write(self.other_api, "post", "map-chat/plan-live/join/",
                   dict(code=team["code"], action="preview"), 404)
        self.apply(team["plan_id"])
        plan.refresh_from_db()
        self.write(self.host_api, "patch", path, dict(revision=plan.revision, visibility="invite"))
        plan.refresh_from_db()
        self.assertTrue(plan.code)
        self.assertFalse(self.calendar(self.other_api)["days"])
        self.assertFalse(self.calendar(self.member_api)["teams"])
        self.assertEqual(self.calendar(self.host_api)["teams"][0]["id"], team["plan_id"])
        self.assertEqual(plan.participants.get().status, "pending")
        self.write(self.other_api, "post", "invites/redeem/", {"token": link["token"]}, 410)

    def test_visibility_change_preserves_membership_without_listing_for_members(self):
        team = self.create_team()
        pid = team["plan_id"]
        applied = self.apply(pid)
        live = f"map-chat/plan-live/{pid}/"
        self.write(self.host_api, "post", live, dict(action="approve", target_id=applied["application_id"]))
        plan = Plan.objects.get()
        self.write(self.host_api, "patch", f"plans/{pid}/", dict(revision=plan.revision, visibility="invite"))
        self.assertEqual(plan.participants.get().status, "accepted")
        self.assertFalse(self.calendar(self.member_api)["days"])
        self.assertEqual(self.calendar(self.host_api)["days"][0]["count"], 2)
        self.assertEqual(self.get(self.member_api, live)["room_id"], team["room_id"])

    def test_calendar_team_block(self):
        self.create_team()
        PlanBlock.objects.create(blocker=self.other, blocked=self.host)
        self.assertFalse(self.calendar(self.other_api)["teams"])

    def test_calendar_team_withdraw(self):
        team = self.create_team()
        self.apply(team["plan_id"])
        self.write(self.member_api, "post", f"plans/{team['plan_id']}/my-application/withdraw/", {})
        self.assertFalse(self.calendar(self.member_api)["teams"][0]["pending"])
        self.assertFalse(self.get(self.host_api, "map-chat/plan-live/" + team["plan_id"] + "/")["requests"])

    def test_decline_and_reschedule_invalidate(self):
        uid = self.register(self.member_api)
        _, inv = self.direct_invite(self.host_api, uid)
        self.write(self.member_api, "post", "outings/decline/", dict(id=inv))
        self.write(self.member_api, "post", "outings/accept/", dict(id=inv), 409)
        _, new = self.direct_invite(self.other_api, uid)
        self.register(self.member_api, id=uid, revision=1, day=str(today()+timedelta(days=4)))
        self.write(self.member_api, "post", "outings/accept/", dict(id=new), 409)

    def test_calendar_and_route(self):
        self.register(self.host_api, route_id=str(self.version.uuid))
        day = str(today()+timedelta(days=3))
        data = self.get(self.member_api, f"outings/calendar/?destination_id={self.place.uuid}&day={day}&days=31")
        self.assertFalse(data["people"])
        self.assertEqual(data["days"][0]["singles"], 1)
        self.assertEqual(self.calendar(self.other_api)["people"][0]["route"], "金顶往返")
        self.version.demo = True
        self.version.save()
        self.write(self.other_api, "post", "outings/solo/", dict(
            destination_id=str(self.place.uuid), day=day, route_id=str(self.version.uuid)), 404)

    def test_chat_requires_current_visibility(self):
        uid = self.register(self.member_api)
        token = self.write(self.host_api, "post", "outings/contact/", dict(id=uid))["token"]
        self.write(self.other_api, "post", "map-chat/direct/", dict(contact_token=token), 403)
        room = self.write(self.host_api, "post", "map-chat/direct/", dict(contact_token=token))
        self.assertEqual(room["type"], "direct")
        self.register(self.member_api, id=uid, revision=1, visible=False)
        self.write(self.host_api, "post", "map-chat/direct/", dict(contact_token=token), 403)

    def test_cancel_or_revoke_stops_outgoing_pair_invites(self):
        own = self.register(self.host_api)
        uid = self.register(self.member_api)
        for action in ("revoke", "cancel"):
            self.direct_invite(self.host_api, uid)
            inv = self.get(self.member_api, "outings/")["invitations"][0]
            data = dict(id=inv["id"]) if action == "revoke" else dict(id=own, revision=1)
            self.write(self.host_api, "post", f"outings/{action}/", data)
            self.write(self.member_api, "post", "outings/accept/", dict(id=inv["id"]), 409)

    def direct_invite(self, client, uid):
        token = self.write(client, "post", "outings/contact/", dict(id=uid))["token"]
        room = self.write(client, "post", "map-chat/direct/", dict(contact_token=token))["room_id"]
        data = dict(id=uid, revision=1, room_id=room)
        item = self.write(client, "post", "outings/invite/", data)
        return room, item["id"]

    def test_chat_pair(self):
        from map_chat.models import Message
        from .models import Plan
        uid = self.register(self.member_api)
        room, inv = self.direct_invite(self.host_api, uid)
        path = "outings/chat/?room_id="+room
        self.get(self.other_api, path, 404)
        self.assertTrue(self.get(self.member_api, path)["cards"][0]["incoming"])
        self.assertEqual(self.calendar(self.host_api)["days"][0]["count"], 1)
        self.write(self.host_api, "post", "outings/accept/", dict(id=inv), 409)
        self.write(self.member_api, "post", "outings/accept/", dict(id=inv))
        self.assertFalse(Plan.objects.exists())
        self.assertEqual(Message.objects.get(uuid=inv).version, 3)
        self.assertEqual(self.get(self.host_api, path)["cards"][0]["state"], "accepted")
        self.assertEqual(self.calendar(self.host_api)["days"][0]["my_pair"]["room_id"], room)
        self.assertEqual(self.calendar(self.other_api)["days"][0]["count"], 2)
        self.assertIsNone(self.calendar(self.other_api)["days"][0]["my_pair"])
        self.assertFalse(self.calendar(self.other_api)["people"])
        self.write(self.member_api, "post", "outings/leave/", dict(id=inv))
        self.assertEqual(self.calendar(self.other_api)["people"][0]["id"], uid)

    def test_unscheduled_pair_and_reverse(self):
        from map_chat.models import Message
        from .models import OutingInvite
        day = str(today()+timedelta(days=3))
        data = dict(day=day, destination_id=str(self.place.uuid), visible=True, invites=True)
        me, peer = [self.write(c, "post", "outings/solo/", data)["id"] for c in (self.host_api, self.member_api)]
        room, inv = self.direct_invite(self.host_api, peer)
        self.assertEqual(self.direct_invite(self.member_api, me), (room, inv))
        self.assertEqual(Message.objects.count(), 1)
        self.write(self.member_api, "post", "outings/solo/", dict(data, id=peer, revision=1))
        self.assertEqual(Outing.objects.get(uuid=peer).revision, 1)
        self.write(self.member_api, "post", "outings/solo/", dict(data, id=peer, revision=1, note="test"))
        self.write(self.member_api, "post", "outings/accept/", dict(id=inv))
        self.assertIsNone(OutingInvite.objects.get(uuid=inv).departure)
        self.assertEqual(self.calendar(self.host_api)["days"][0]["count"], 2)
        self.write(self.member_api, "post", "outings/accept/", dict(id=inv), 409)
        self.write(self.host_api, "post", "outings/cancel/", dict(id=me, revision=1), 409)

    def test_direct_card_terminal(self):
        uid = self.register(self.member_api)
        for action, client in (("decline", self.member_api), ("revoke", self.host_api)):
            room, inv = self.direct_invite(self.host_api, uid)
            self.write(client, "post", "outings/"+action+"/", dict(id=inv))
            self.write(self.member_api, "post", "outings/accept/", dict(id=inv), 409)
        room, inv = self.direct_invite(self.host_api, uid)
        self.register(self.member_api, id=uid, revision=1, visible=False)
        self.write(self.member_api, "post", "outings/accept/", dict(id=inv), 409)

    def test_pair_conflict_and_events(self):
        uid = self.register(self.member_api)
        room, invite = self.direct_invite(self.host_api, uid)
        other, second = self.direct_invite(self.other_api, uid)
        self.write(self.member_api, "post", "outings/accept/", dict(id=invite))
        self.assertEqual(self.get(self.other_api, "outings/chat/?room_id="+other)["cards"][0]["state"], "expired")
        self.write(self.member_api, "post", "outings/accept/", dict(id=second), 409)
        history = self.get(self.host_api, f"map-chat/rooms/{room}/messages/?limit=50")
        self.assertTrue(history["items"][0]["outing"])
        self.assertEqual(history["items"][0]["id"], invite)
        self.assertIn("已确认同行", history["items"][0]["body"])
        revision = history["visibility_revision"]
        events = self.get(self.host_api, f"map-chat/rooms/{room}/events/?after=1&visibility_revision={revision}")
        self.assertEqual(events["events"][-1]["kind"], "message.updated")

    def test_pair_wrong_recipient_and_block(self):
        from .direct_pairs import disconnect
        uid = self.register(self.member_api)
        other = self.register(self.other_api)
        room, invite = self.direct_invite(self.host_api, uid)
        self.write(self.host_api, "post", "outings/invite/", dict(id=other, room_id=room, revision=1), 409)
        self.write(self.other_api, "post", "outings/accept/", dict(id=invite), 404)
        PlanBlock.objects.create(blocker=self.reader, blocked=self.host)
        self.write(self.member_api, "post", "outings/accept/", dict(id=invite), 409)
        disconnect(self.reader, self.host)
        PlanBlock.objects.all().delete()
        self.write(self.member_api, "post", "outings/accept/", dict(id=invite), 409)
