from unittest.mock import patch
from uuid import uuid4

from accounts.models import AvatarProfile
from django.contrib.auth import get_user_model
from django.test import LiveServerTestCase, override_settings
from map_chat import test_sharing

from simulator.client import Mobile
from simulator.scene import Scene, cleanup

from .models import FieldSimulation, HikingFollow, HikingProfile
from .test_s3_acceptance import ADMIN


class LocalMobile(Mobile):
    def upload(self, grant, data):
        assert len(data) == int(grant["headers"]["Content-Length"])


@override_settings(IM_TRAIL_TEAMS=True, FIELD_SIMULATOR=True)
class SimulationTests(LiveServerTestCase):
    setUp = test_sharing.SharingTests.setUp

    @patch("hiking_records.live.bucket_for_upload")
    @patch("accounts.avatars.bucket")
    def test_flow(self, avatars, bucket):
        avatars.return_value.sign_url.return_value = "https://oss.example/avatar"
        bucket.return_value.sign_url.return_value = "https://oss.example/test"
        dest = self.room.destination
        url = ADMIN + str(dest.uuid) + "/simulation/"
        self.assertEqual(self.client.post(url, {"enabled": True}, format="json").status_code, 403)
        self.client.force_authenticate(get_user_model().objects.create_superuser("admin"))
        result = self.client.post(
            url, {"enabled": True, "visitors": 1, "hikers": 1, "teams": 1, "anonymous": 10}, format="json"
        )
        self.assertEqual(result.status_code, 200, result.content)
        page = self.client.get(ADMIN, {"q": str(dest.uuid), "simulated": "true"})
        self.assertEqual(len(page.json()["data"]["items"]), 1, page.content)
        page = self.client.get(ADMIN, {"q": dest.name, "simulation_only": "true"})
        self.assertTrue(page.json()["data"]["items"][0]["simulation"]["enabled"])
        config = FieldSimulation.objects.get()
        api = LocalMobile(self.live_server_url)
        self.addCleanup(api.http.close)
        run = Scene(config, api)
        run.populate()
        run.tick()
        self.assertFalse(run.portrait_errors)
        self.assertTrue(AvatarProfile.objects.filter(current__state="active").exists())
        self.assertFalse(run.errors)
        self.client.force_authenticate(self.a)
        team = run.groups[0]
        path = self.root + "teams/" + team["id"] + "/positions/"
        leader = team["leader"]
        self.assertTrue(team["visible"])
        self.assertEqual(
            len(api.call(leader, "GET", path.split("/hiking/")[1])["items"]), len(run.walkers) - 12
        )
        person = HikingProfile.objects.get(user=leader.user)
        follow = f"/api/v1/hiking/profiles/{person.public_id}/follow/"
        result = self.client.put(follow)
        self.assertEqual(result.status_code, 200, result.content)
        self.assertTrue(HikingFollow.objects.filter(follower=self.a, target=leader.user).exists())
        self.assertEqual(len(self.client.get(self.path).json()["data"]["items"]), len(run.walkers) - 10)
        head = next(w for w in run.walkers if w.actor.pk == leader.pk)
        live = self.client.get("/api/v1/hiking/live/" + head.leases["avatar"]["session_id"] + "/")
        self.assertTrue(live.json()["data"]["available"])
        point = head.points[-1]
        nearby = self.client.get(self.root + "avatar-shares/nearby/", {k: point[k] for k in ("lat", "lon")})
        person = next(i["avatar"] for i in nearby.json()["data"]["items"]
                      if i["avatar"]["session_id"] == head.leases["avatar"]["session_id"])
        self.assertEqual(person["team"]["plan_id"], team["id"])
        self.assertEqual(person["team"]["role"], "leader")
        result = self.client.post(
            self.root + "plan-live/join/",
            {"plan_id": team["id"], "via_map": True, "action": "apply"},
            format="json",
            HTTP_IDEMPOTENCY_KEY=str(uuid4()),
        )
        self.assertEqual(result.json()["data"]["status"], "pending", result.content)
        team["due"] = 0
        run.tick()
        self.assertFalse(run.errors)
        self.assertEqual(len(self.client.get(path).json()["data"]["items"]), len(run.walkers) - 12)
        self.client.force_authenticate(config.changed_by)
        self.assertEqual(self.client.post(url, {"enabled": False}, format="json").status_code, 200)
        cleanup(config, api)
        self.assertFalse(config.sessions)
        self.assertFalse(self.client.get(self.path).json()["data"]["items"])

    @override_settings(FIELD_SIMULATOR=False)
    def test_locked(self):
        self.client.force_authenticate(get_user_model().objects.create_superuser("admin"))
        path = ADMIN + str(self.room.destination.uuid) + "/simulation/"
        self.assertEqual(self.client.post(path, {"enabled": True}, format="json").status_code, 403)
        self.assertFalse(FieldSimulation.objects.exists())

    @patch("accounts.avatars.bucket")
    @patch("hiking_records.live.bucket_for_upload")
    def test_default_scene(self, bucket, avatars):
        from simulator.scene import identity
        bucket.return_value.sign_url.return_value = "https://oss.example/test"
        avatars.return_value.sign_url.return_value = "https://oss.example/avatar"
        config = FieldSimulation.objects.create(destination=self.room.destination, enabled=True)
        api = LocalMobile(self.live_server_url)
        self.addCleanup(api.http.close)
        run = Scene(config, api)
        run.populate()
        self.assertEqual(len(run.groups), 3)
        self.assertTrue(51 <= len(run.walkers) <= 60)
        run.tick()
        self.assertFalse(run.errors)
        presence = self.client.get(self.base + "presence/").json()["data"]
        self.assertEqual(presence["status"], "available")
        visitor = run.walkers[0]
        first = visitor.leases["avatar"]["session_id"]
        visitor.offline_at = 1
        run.update(visitor, 65)
        self.assertFalse(visitor.leases)
        run.update(visitor, visitor.resume + 1)
        self.assertNotEqual(first, visitor.leases["avatar"]["session_id"])
        config.refresh_from_db()
        cleanup(config, api)
        self.assertFalse(config.sessions)
        self.assertEqual(identity(config, "visitor-0").user_id, visitor.actor.user_id)
