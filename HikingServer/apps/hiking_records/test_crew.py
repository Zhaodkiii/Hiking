from django.test import TestCase
from django.utils.timezone import now
from map_chat.test_chat import Base, uid
from map_chat.models import TeamMember

from .models import CrewReplay, HikingActivity


class CrewTests(Base, TestCase):
    def setUp(self):
        super().setUp()
        team = self.live_plan()
        self.plan = team["plan_id"]
        self.login(self.b)
        self.call("plan-live/join/", dict(code=team["code"], action="apply"))
        self.login(self.a)
        path = "plan-live/" + self.plan + "/"
        self.call(path, dict(action="approve", target_id=self.call(path)["requests"][0]["id"]))
        self.url = f"/api/v1/hiking/activities/{uid()}/crew/"
        self.peer = f"/api/v1/hiking/activities/{uid()}/crew/"
        self.data = dict(plan=self.plan, grant=uid(), look={"coat": 3}, finished=False, markers=[],
                         points=[[now().timestamp()+i, 27.4, 114+i/10000, 300, 0] for i in range(3)])
        self.assertEqual(self.api.post(self.url, self.data, format="json").status_code, 200)
        self.login(self.b)
        self.assertEqual(self.api.post(self.peer, self.data, format="json").status_code, 200)

    def test_increment_and_snapshot(self):
        self.data["look"]["coat"] = 1
        self.data["points"].append([now().timestamp()+5, 27.4, 114.01, 300, 0])
        self.api.post(self.peer, self.data, format="json")
        self.login(self.a)
        item = self.api.get(self.url).json()["data"]["items"][0]
        self.assertEqual(len(item["points"]), 4)
        self.assertEqual(item["look"]["coat"], 3)
        cache = self.api.get(self.url, {"known": f'{item["id"]}:{item["version"]}'}).json()
        self.assertNotIn("points", cache["data"]["items"][0])

    def test_revocation_and_late_retry(self):
        self.api.delete(self.peer)
        self.assertEqual(self.api.post(self.peer, self.data, format="json").status_code, 403)
        self.login(self.a)
        self.assertFalse(self.api.get(self.url).json()["data"]["items"])
        self.assertFalse(CrewReplay.objects.get(revoked=True).samples)

    def test_foreign_and_rejoined(self):
        self.login(self.c)
        self.assertFalse(self.api.get(self.url).json()["data"]["active"])
        self.assertEqual(self.api.post(self.peer, self.data, format="json").status_code, 403)
        TeamMember.objects.filter(user=self.b).update(membership_epoch=9)
        self.login(self.a)
        self.assertFalse(self.api.get(self.url).json()["data"]["items"])

    def test_membership_cutoff_and_photo_access(self):
        team = TeamMember.objects.get(user=self.a)
        from datetime import timedelta
        team.joined_at = now() + timedelta(seconds=1.5)
        team.save()
        self.login(self.a)
        page = self.api.get(self.url).json()["data"]
        self.assertEqual(len(page["items"][0]["points"]), 1)
        key = page["items"][0]["id"]
        self.assertEqual(self.api.get(f"{self.url}{key}/{uid()}/").status_code, 404)

    def test_invalid_batch_is_atomic(self):
        self.data["points"].reverse()
        self.assertEqual(self.api.post(self.peer, self.data, format="json").status_code, 400)
        self.login(self.a)
        self.assertEqual(self.api.get(self.url).json()["data"]["items"][0]["version"], 1)

    def test_expired_and_deleted_tracks_not_visible(self):
        from .tasks import clean_archived_live_files
        CrewReplay.objects.filter(activity__owner=self.b).update(expires=now())
        self.login(self.a)
        self.assertEqual(self.api.get(self.url).json()["data"]["items"], [])
        clean_archived_live_files()
        self.assertEqual(CrewReplay.objects.count(), 1)
        HikingActivity.objects.filter(owner=self.a).update(deleted_at=now())
        self.assertFalse(self.api.get(self.url).json()["data"]["active"])
