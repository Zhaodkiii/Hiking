from datetime import timedelta
from django.test import TestCase, override_settings
from map_chat.models import TeamMember
from . import test_plans
from .models import Outing, PlanBlock
from .outings import today


@override_settings(IM_ENABLED=True)
class OutingTests(TestCase):
    setUpTestData = classmethod(test_plans.PlanWorkflowTests.setUpTestData.__func__)
    setUp = test_plans.PlanWorkflowTests.setUp
    write = test_plans.PlanWorkflowTests.write
    get = test_plans.PlanWorkflowTests.get

    def register(self, client, **kw):
        data = dict(destination_id=str(self.place.uuid), day=str(today()+timedelta(days=3)),
                    visible=True, invites=True, note="早起", departure="07:00")
        return self.write(client, "post", "outings/solo/", {**data, **kw})["id"]

    def calendar(self, client):
        return self.get(client, f"outings/calendar/?destination_id={self.place.uuid}&day={today()+timedelta(days=3)}")

    def test_pair(self):
        self.register(self.host_api)
        uid = self.register(self.member_api)
        self.write(self.host_api, "post", "outings/invite/", dict(id=uid, revision=1))
        inv = self.get(self.member_api, "outings/")["invitations"][0]
        result = self.write(self.member_api, "post", "outings/accept/", dict(id=inv["id"]))
        self.assertEqual(Outing.objects.count(), 0)
        self.assertEqual(TeamMember.objects.filter(room__plan__uuid=result["plan_id"]).count(), 2)
        self.assertEqual(self.calendar(self.member_api)["days"][0]["count"], 2)
        self.assertFalse(self.calendar(self.other_api)["teams"])
        self.get(self.member_api, "plans/"+result["plan_id"]+"/")
        self.write(self.member_api, "post", "outings/accept/", dict(id=inv["id"]), 409)

    def test_private_and_change(self):
        uid = self.register(self.member_api, visible=False)
        self.assertFalse(self.calendar(self.host_api)["people"])
        self.assertEqual(self.calendar(self.public_api)["days"][0]["count"], 1)
        self.write(self.host_api, "post", "outings/invite/", dict(id=uid, revision=1), 404)
        self.register(self.member_api, id=uid, revision=1, day=str(today()+timedelta(days=4)))
        self.assertFalse(self.calendar(self.member_api)["days"])
        self.write(self.host_api, "post", "outings/cancel/", dict(id=uid, revision=2), 404)
        self.write(self.member_api, "post", "outings/cancel/", dict(id=uid, revision=2))
        self.assertFalse(Outing.objects.exists())

    def create_team(self, review):
        return self.write(self.host_api, "post", "outings/team/", dict(
            destination_id=str(self.place.uuid), day=str(today()+timedelta(days=3)), title="一起去徒步",
            departure="06:30", area="门口", capacity=2, review=review))["plan_id"]

    def test_calendar_my_teams_are_personal(self):
        pid = self.create_team(False)
        url = f"outings/calendar/?destination_id={self.place.uuid}&day={today()}&days=7"
        host = self.get(self.host_api, url)["days"][0]
        self.assertEqual(host["my_teams"], [dict(id=pid, title="一起去徒步", size=1, organizer=True)])
        for client in (self.public_api, self.other_api):
            self.assertEqual(self.get(client, url)["days"][0]["my_teams"], [])
        test_plans.PlanWorkflowTests.apply(self, self.member_api, f"plans/{pid}/", 1)
        self.assertEqual(self.get(self.member_api, url)["days"][0]["my_teams"],
                         [dict(id=pid, title="一起去徒步", size=2, organizer=False)])

    def test_auto_join(self):
        self.register(self.member_api)
        pid = self.create_team(False)
        test_plans.PlanWorkflowTests.apply(self, self.member_api, f"plans/{pid}/", 1)
        result = self.calendar(self.member_api)
        self.assertEqual(result["days"][0]["count"], 2)
        self.assertFalse(result["people"])
        self.assertEqual(result["teams"][0]["application_status"], "accepted")

    def test_team_invite_and_block(self):
        pid = self.create_team(True)
        uid = self.register(self.member_api)
        data = dict(plan_id=pid, id=uid, revision=1)
        self.write(self.host_api, "post", "outings/invite/", data)
        inv = self.get(self.member_api, "outings/")["invitations"][0]
        self.write(self.member_api, "post", "outings/accept/", dict(id=inv["id"]))
        self.assertEqual(self.calendar(self.member_api)["teams"][0]["seats_remaining"], 0)
        PlanBlock.objects.create(blocker=self.other, blocked=self.host)
        self.assertFalse(self.calendar(self.other_api)["teams"])

    def test_decline_and_reschedule_invalidate(self):
        uid = self.register(self.member_api)
        data = dict(id=uid, revision=1)
        self.write(self.host_api, "post", "outings/invite/", data)
        self.write(self.host_api, "post", "outings/invite/", data)
        items = self.get(self.member_api, "outings/")["invitations"]
        self.assertEqual(len(items), 1)
        self.write(self.other_api, "post", "outings/accept/", dict(id=items[0]["id"]), 404)
        self.write(self.member_api, "post", "outings/decline/", dict(id=items[0]["id"]))
        self.write(self.member_api, "post", "outings/accept/", dict(id=items[0]["id"]), 409)
        self.write(self.other_api, "post", "outings/invite/", data)
        new = self.get(self.member_api, "outings/")["invitations"][0]
        self.register(self.member_api, id=uid, revision=1, day=str(today()+timedelta(days=4)))
        self.write(self.member_api, "post", "outings/accept/", dict(id=new["id"]), 409)

    def test_review_and_last_seat(self):
        pid = self.create_team(True)
        uid = self.register(self.member_api)
        self.write(self.host_api, "post", "outings/invite/", dict(id=uid, revision=1, plan_id=pid))
        inv = self.get(self.member_api, "outings/")["invitations"][0]
        path = f"plans/{pid}/"
        application = test_plans.PlanWorkflowTests.apply(self, self.other_api, path, 1)
        self.assertEqual(self.calendar(self.host_api)["days"][0]["count"], 2)
        revision = self.get(self.host_api, path)["revision"]
        self.write(self.host_api, "post", path+"applications/"+application["application_id"]+"/decision/",
                   dict(revision=revision, decision="approve"))
        self.write(self.member_api, "post", "outings/accept/", dict(id=inv["id"]), 409)
        self.assertEqual(self.calendar(self.host_api)["days"][0]["count"], 3)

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

    def test_keep_solo_after_leaving(self):
        pid = self.create_team(False)
        path = f"plans/{pid}/"
        test_plans.PlanWorkflowTests.apply(self, self.member_api, path, 1)
        self.write(self.member_api, "post", path+"my-application/withdraw/", {"keep_solo": True})
        row = Outing.objects.get(user=self.reader)
        self.assertFalse(row.visible)
        self.assertEqual(self.calendar(self.host_api)["days"][0]["count"], 2)
        self.assertFalse(self.calendar(self.host_api)["people"])

    @override_settings(CACHES={"default": {"BACKEND":"django.core.cache.backends.locmem.LocMemCache"},
                               "map_chat": {"BACKEND":"django.core.cache.backends.locmem.LocMemCache"}})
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
            self.write(self.host_api, "post", "outings/invite/", dict(id=uid, revision=1))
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
        self.assertIn("已组成两人小队", history["items"][0]["body"])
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
