from datetime import timedelta
from unittest.mock import patch
from uuid import uuid4

from django.contrib.auth import get_user_model
from django.test import LiveServerTestCase, override_settings
from django.utils.timezone import now
from hiking_plans.models import Participant, Plan
from map_chat import test_sharing
from map_chat.models import Room
from map_chat.trail import join

from simulator.scene import cleanup, identity
from simulator.team import TeamScene, plan_trail, reconcile

from .models import Route, RouteVersion, TeamSimulation
from .test_simulator import LocalMobile

ROOT = "/api/admin/v1/hiking/team-simulations/"


@override_settings(IM_TRAIL_TEAMS=True, FIELD_SIMULATOR=True)
class TeamTests(LiveServerTestCase):
    def setUp(self):
        test_sharing.SharingTests.setUp(self)
        dest = self.room.destination
        dest.status = "published"
        dest.save()
        route = Route.objects.create(destination=dest, status="published")
        version = RouteVersion.objects.create(
            route=route,
            title="山脊线",
            version_no=1,
            primary_destination=dest,
            distance_m=3000,
            geometry={
                "type": "MultiLineString",
                "coordinates": [[[110, 30], [110.02, 30], [110.02, 30.01]]],
            },
        )
        route.published_version = version
        route.save()
        self.plan = Plan.objects.create(
            organizer=self.a,
            client_uuid=uuid4(),
            destination=dest,
            route_version=version,
            title="邀请队",
            visibility="invite",
            lifecycle="confirmed",
            max_people=4,
            starts_at=now(),
            ends_eta=now() + timedelta(hours=5),
            itinerary_revision=2,
        )
        join(self.plan, self.b)
        self.url = f"{ROOT}{self.plan.uuid}/"
        self.admin = get_user_model().objects.create_superuser("manager")
        self.api = LocalMobile(self.live_server_url)
        self.addCleanup(self.api.http.close)

    def toggle(self, **data):
        self.client.force_authenticate(self.admin)
        result = self.client.post(self.url, data, format="json")
        self.assertEqual(result.status_code, 200, result.content)
        return TeamSimulation.objects.get(plan=self.plan)

    def test_permissions(self):
        self.assertEqual(self.client.get(ROOT).status_code, 403)
        self.client.force_authenticate(self.admin)
        with override_settings(FIELD_SIMULATOR=False):
            self.assertEqual(
                self.client.post(self.url, {"enabled": True}, format="json").status_code,
                403,
            )
        self.assertEqual(
            self.client.post(self.url, {"enabled": True, "mode": "invalid"}, format="json").status_code,
            400,
        )

    @patch("hiking_records.storage.bucket_for_upload")
    @patch("hiking_records.live.bucket_for_upload")
    @patch("accounts.avatars.bucket")
    def test_modes(self, avatars, bucket, storage):
        storage.return_value.sign_url.return_value = "https://oss.example/upload"
        avatars.return_value.sign_url.return_value = bucket.return_value.sign_url.return_value = (
            "https://oss.example/test"
        )
        c = self.toggle(enabled=True, mode="follow")
        actors = [identity(c, str(i)) for i in range(6)]
        members = reconcile(c, actors)
        self.assertEqual(len(members), 2)
        row = self.client.get(ROOT, {"q": "邀请"}).json()["data"]["items"][0]
        self.assertEqual((row["real"], row["simulated"]), (2, 2))
        run = TeamScene(c, self.api, plan_trail(self.plan), members)
        run.refresh_members()
        run.tick()
        self.assertFalse(run.errors)
        w = run.walkers[0]
        self.assertEqual(w.progress, 0)
        self.client.force_authenticate(self.a)
        path = self.root + f"teams/{self.plan.uuid}/"
        positions = self.client.get(path + "positions/").json()["data"]["items"]
        self.assertEqual(len(positions), 2)
        revision = Room.objects.get(plan=self.plan).member_revision
        lease = test_sharing.SharingTests.call(
            self,
            "post",
            path + "live/",
            takeover=False,
            policy_version=1,
            client_session_id=str(uuid4()),
            member_revision=revision,
            itinerary_revision=2,
        )
        test_sharing.SharingTests.call(
            self,
            "put",
            path + "live/" + lease["session_id"] + "/",
            member_revision=revision,
            seq="1",
            generation=lease["generation"],
            point={"lon": 110.01, "lat": 30},
            sampled_at=now().isoformat(),
            accuracy_m=6,
        )
        run.refresh_members()
        self.assertGreater(run.leader, 900)
        run.update(w, 60)
        self.assertGreater(w.progress, 0)
        self.assertTrue(
            self.client.get("/api/v1/hiking/live/" + w.leases["team"]["session_id"] + "/").json()["data"][
                "available"
            ]
        )
        self.assertFalse(self.client.get(self.path).json()["data"]["items"])
        cleanup(c, self.api)
        c = self.toggle(enabled=True, mode="auto")
        run = TeamScene(c, self.api, plan_trail(self.plan), reconcile(c, actors))
        run.refresh_members()
        w = run.walkers[0]
        w.phase = 100
        run.update(w, 60)
        self.assertGreater(w.progress, 35)
        participant = Participant.objects.get(plan=self.plan, user=w.actor.user)
        participant.status = "removed"
        participant.save()
        run.refresh_members()
        self.assertEqual(len(run.walkers), 1)
        self.assertEqual(len(reconcile(c, actors)), 1)
        c = self.toggle(enabled=False)
        cleanup(c, self.api)
        reconcile(c, [])
        self.plan.refresh_from_db()
        self.assertEqual(self.plan.lifecycle, "confirmed")
        self.assertEqual(self.plan.organizer_id, self.a.pk)
        self.assertEqual(
            list(self.plan.participants.filter(status="accepted").values_list("user_id", flat=True)),
            [self.b.pk],
        )

    def test_team_route_override_and_clear(self):
        from map_chat.models import TeamRecommendation

        self.toggle(enabled=True)
        choice = TeamRecommendation.objects.create(
            plan=self.plan,
            private_id=uuid4(),
            title="队长线路",
            snapshot={"geometry": {"coordinates": [[[112, 31], [112.01, 31]], [[113, 32], [113.01, 32]]]}},
        )
        trail = plan_trail(self.plan)
        self.assertEqual(trail.point(0)["lon"], 112)
        self.assertEqual(trail.point(trail.length)["lon"], 113.01)
        self.assertEqual(trail.segment(trail.starts[1]), 1)
        self.assertIsNone(trail.nearest({"lon": 110, "lat": 30}))
        row = self.client.get(ROOT, {"q": "队长线路"}).json()["data"]["items"][0]
        self.assertEqual(row["route"], "队长线路")
        choice.private_id, choice.snapshot, choice.title = None, None, ""
        choice.save()
        self.assertIsNone(plan_trail(self.plan))
        row = self.client.get(ROOT).json()["data"]["items"][0]
        self.assertEqual(row["route"], "")
        self.assertEqual(row["message"], "等待队长发布线路")

    @patch("hiking_records.storage.bucket_for_upload")
    @patch("hiking_records.live.bucket_for_upload")
    def test_follow_archive(self, live, storage):
        from hiking_records.models import CrewReplay, HikingActivity

        live.return_value.sign_url.return_value = storage.return_value.sign_url.return_value = (
            "https://oss.example/upload"
        )
        c = self.toggle(enabled=True, mode="follow")
        version = self.plan.route_version
        version.elevation_profile = [[{"distance_m": 0, "altitude_m": 75}, {"distance_m": 3100, "altitude_m": 385}]]
        version.save(update_fields=["elevation_profile"])
        actor = identity(c, "0")
        members = reconcile(c, [actor])
        scene = TeamScene(c, self.api, plan_trail(self.plan), members)
        scene.set_leader(scene.trail.length * 0.37)
        scene.refresh_members()
        w = scene.walkers[0]
        scene.update(w, 1)
        self.assertEqual(len(w.events), 3)
        self.assertEqual(len(w.uploaded), 2)
        self.assertEqual(w.points[0]["altitude_m"], 75)
        self.assertAlmostEqual(w.points[-1]["altitude_m"], 75 + w.metres * 0.1)
        self.client.force_authenticate(self.a)
        url = "/api/v1/hiking/live/" + w.leases["team"]["session_id"] + "/"
        self.assertEqual(self.client.get(url).json()["data"]["summary"]["photos"], 2)
        self.assertEqual(
            self.client.get(url + "photos/" + next(iter(w.uploaded.values())) + "/").status_code,
            200,
        )
        scene.update(w, 5)
        self.assertEqual(len(w.events), 3)
        scene.set_leader(scene.trail.length)
        scene.update(w, 10)
        record = HikingActivity.objects.get(uuid=w.activity)
        self.assertEqual(record.sync_revision, 1)
        replay = CrewReplay.objects.get(activity=record)
        self.assertTrue(replay.finished)
        self.assertEqual(len(replay.markers), 7)
        self.assertEqual(len(w.events), 7)
        self.assertEqual(record.uploads.filter(purpose="activity_photo").count(), 3)
        self.assertTrue(w.uploaded["finished"])
        cleanup(c, self.api)
        self.plan.refresh_from_db()
        self.assertTrue(self.plan.attendance[str(actor.user_id)]["finished"])
        self.plan.lifecycle = "completed"
        self.plan.save()
        reconcile(c, [])
        replay.member.refresh_from_db()
        self.assertIsNone(replay.member.revoked_at)
        self.assertFalse(c.enrolled)

    @patch("hiking_records.storage.bucket_for_upload")
    def test_auto_finishes_once(self, storage):
        storage.return_value.sign_url.return_value = "https://oss.example/upload"
        c = self.toggle(enabled=True, mode="auto")
        members = reconcile(c, [identity(c, "0")])
        scene = TeamScene(c, self.api, plan_trail(self.plan), members)
        scene.refresh_members()
        w = scene.walkers[0]
        scene.update(w, 9000)
        self.assertTrue(w.uploaded["finished"])
        scene.update(w, 9100)
        self.assertEqual(w.metres, scene.trail.length)
        self.assertEqual(len(w.events), 7)
        cleanup(c, self.api)

    @patch("hiking_records.storage.bucket_for_upload")
    @patch("hiking_records.live.bucket_for_upload")
    @patch("common.oss_direct.worker_bucket")
    def test_ios_completion_bridge(self, worker, live, storage):
        """Opt-in HTTP bridge to HikingReplayTests.testCrewCompletionWithSimulator."""
        import json
        import os
        import time
        from pathlib import Path

        from hiking_records.models import CrewReplay
        from rest_framework_simplejwt.tokens import AccessToken

        if not os.environ.get("HIKING_CREW_SIM_CACHE"):
            self.skipTest("Requires an iOS simulator test host")
        path = Path(os.environ["HIKING_CREW_SIM_CACHE"]) / "crew-loopback.json"
        route = json.loads(Path(os.environ["HIKING_CREW_ROUTE"]).read_text())
        live.return_value.sign_url.return_value = (
            storage.return_value.sign_url.return_value
        ) = "https://oss.example/upload"
        self.plan.max_people = 6
        self.plan.save()
        version = self.plan.route_version
        version.geometry = {"type": "MultiLineString", "coordinates": [route]}
        version.save()
        config = self.toggle(enabled=True, mode="follow")
        actors = [identity(config, str(i)) for i in range(4)]
        scene = TeamScene(
            config, self.api, plan_trail(self.plan), reconcile(config, actors)
        )
        scene.refresh_members()
        self.assertEqual(len(scene.walkers), 4)
        leader = CrewReplay.objects.filter(activity__owner=self.a)
        self.addCleanup(path.unlink, missing_ok=True)
        path.write_text(
            json.dumps(
                {
                    "endpoint": self.live_server_url.replace("localhost", "127.0.0.1"),
                    "token": str(AccessToken.for_user(self.a)),
                    "plan": str(self.plan.uuid),
                    "route": route[: int(len(route) * 0.43)],
                }
            )
        )
        for _ in range(900):
            if leader.exists():
                break
            time.sleep(0.1)
        self.assertTrue(leader.exists())
        start = now()
        for fraction in [0, 0.20, 0.43]:
            stamp = start + timedelta(seconds=fraction * 10)
            time.sleep(max(0, (stamp - now()).total_seconds()))
            scene.set_leader(scene.trail.length * fraction)
            with patch("simulator.playback.now", return_value=stamp):
                for w in scene.walkers:
                    scene.update(w, fraction * 450)
        for _ in range(200):
            if leader.filter(finished=True).exists():
                break
            time.sleep(0.1)
        self.assertTrue(leader.filter(finished=True, sample_count__gt=1).exists())
        time.sleep(3)
        scene.leader_finished = True
        for w in scene.walkers:
            scene.update(w, 200)
        self.assertEqual(CrewReplay.objects.filter(finished=True).count(), 5)
        time.sleep(10)
