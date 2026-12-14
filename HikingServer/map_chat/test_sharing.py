from datetime import timedelta
from unittest.mock import patch
from uuid import uuid4

from django.contrib.auth import get_user_model
from django.core.cache.backends.locmem import LocMemCache
from django.test import TestCase, override_settings
from django.utils.timezone import now
from rest_framework.test import APIClient

from hiking_plans.models import Plan, Participant
from hiking_routes.models import Destination, DestinationBoundary
from .urls import spec, route, validate
from .models import Receipt, Room
from .sharing import CACHE


class SharingTests(TestCase):
    def setUp(self):
        self.assertIsInstance(CACHE, LocMemCache, "请使用 hiking_server.test_settings，避免清空共享 Redis")
        CACHE.clear()
        self.addCleanup(CACHE.clear)
        self.a, self.b = [get_user_model().objects.create_user(username=x) for x in ("a", "b")]
        self.client = APIClient()
        self.client.force_authenticate(self.a)
        dest = Destination.objects.create(name="山", region_code="CN", status="published")
        dest.active_boundary = DestinationBoundary.objects.create(
            destination=dest,
            revision=1,
            quality="verified",
            reason="test",
            geometry={
                "type": "Polygon",
                "coordinates": [[[110, 30], [111, 30], [111, 31], [110, 31], [110, 30]]],
            },
        )
        dest.save()
        self.room = Room.objects.get(destination=dest)
        self.root = "/api/v1/hiking/map-chat/"
        self.base = self.root + f"rooms/{self.room.uuid}/"
        self.path = self.base + "avatar-shares/"

    def call(self, method, path, status=200, **body):
        response = getattr(self.client, method)(path, body, format="json", HTTP_IDEMPOTENCY_KEY=str(uuid4()))
        self.assertEqual(response.status_code, status, response.content)
        if status < 300:
            definition = next(
                ops[method]
                for key, ops in spec["paths"].items()
                if route(key) == response.resolver_match.route
            )
            validate(
                response.json(), definition["responses"][str(status)]["content"]["application/json"]["schema"]
            )
        return response.json()["data"]

    def start(self, takeover=False):
        return self.call(
            "post",
            self.path,
            client_session_id=str(uuid4()),
            takeover=takeover,
            boundary_revision=1,
            policy_version=1,
            duration_minutes=15,
        )

    @staticmethod
    def cell(key="a:44001:12001"):
        return dict(boundary_revision=1, sampled_at=now().isoformat(), area_key=key, accuracy_band="good")

    def test_two_public_avatars_and_stop_independent_of_anonymous_counts(self):
        def publish():
            lease = self.start()
            target = self.path + lease["session_id"] + "/"
            ack = self.call("put", target, generation=lease["generation"], seq="1", **self.cell())
            return target, ack["own_avatar"]

        path_a, a = publish()
        self.assertEqual(self.call("get", self.path)["items"], [])
        self.client.force_authenticate(self.b)
        self.assertEqual(self.call("get", self.path)["items"], [a])
        _, b = publish()
        self.assertEqual(self.call("get", self.path)["items"], [a])
        self.assertEqual(self.call("get", self.base + "presence/")["status"], "insufficient")
        self.client.force_authenticate(self.a)
        self.assertEqual(self.call("get", self.path)["items"], [b])
        self.call("delete", path_a)
        self.client.force_authenticate(self.b)
        self.assertEqual(self.call("get", self.path)["items"], [])

    def test_map_invitation_requires_public_opt_in_today(self):
        from hiking_plans.outings import Outing, today
        row = Outing.objects.create(destination=self.room.destination, user=self.a, day=today())
        lease = self.start()
        self.call("put", self.path + lease["session_id"] + "/", generation=lease["generation"],
                  seq="1", **self.cell())
        self.client.force_authenticate(self.b)
        for visible, invites in [(False, True), (True, False), (True, True)]:
            row.visible, row.invites = visible, invites
            row.save()
            item = self.call("get", self.path)["items"][0]
            if visible and invites:
                self.assertEqual(item["outing"]["id"], str(row.uuid))
            else:
                self.assertNotIn("outing", item)
        row.day += timedelta(days=1)
        row.save()
        self.assertNotIn("outing", self.call("get", self.path)["items"][0])

    def test_owner_takeover_and_replay(self):
        lease = self.start()
        target = self.path + lease["session_id"] + "/"
        update = dict(self.cell(), generation=lease["generation"], seq="1")
        self.call("put", target, **update)
        self.call("put", target, 409, **update)
        self.assertFalse(self.call("get", self.path)["items"])
        self.client.force_authenticate(self.b)
        (item,) = self.call("get", self.path)["items"]
        self.assertNotIn("uid", item)
        self.assertNotIn("point", item)
        self.call("delete", target, 404)
        self.client.force_authenticate(self.a)
        new = self.start(True)
        self.call("delete", target)
        self.call(
            "put", self.path + new["session_id"] + "/", generation=new["generation"], seq="1", **self.cell()
        )
        self.client.force_authenticate(self.b)
        self.assertEqual(len(self.call("get", self.path)["items"]), 1)
        with override_settings(IM_AVATARS=False):
            self.call("get", self.path, 403)

    def test_privacy_and_preview(self):
        self.call("post", self.base + "location-preview/", 422, **self.cell("a:0:0"))
        self.call("post", self.base + "location-preview/", 400, **self.cell(), lat=30)
        token = self.call("post", self.base + "location-preview/", **self.cell())
        self.assertEqual(token["level"], "destination")
        from .sharing import resolve_preview
        from .core import Failure

        self.assertIsNone(resolve_preview(self.a, self.room, token["preview_id"])["area_id"])
        with self.assertRaises(Failure):
            resolve_preview(self.b, self.room, token["preview_id"])
        stale = dict(self.cell(), sampled_at=(now() - timedelta(seconds=65)).isoformat())
        self.call("post", self.base + "location-preview/", 422, **stale)

    def test_area_name_requires_published_sight_within_300m(self):
        from .sharing import _area_label

        center = {"lon": 110, "lat": 30}
        dest = self.room.destination
        dest.guide = {"sights": [
            {"name": "无坐标"},
            {"name": "无效", "lon": "110", "lat": 30},
            {"name": "远处", "lon": 110, "lat": 30.0028},
        ]}
        self.assertEqual(_area_label(dest, center, 3), "片区 3")
        dest.guide["sights"].append({"name": "山脊", "lon": 110, "lat": 30.0026})
        self.assertEqual(_area_label(dest, center, 3), "山脊")
        dest.status = "hidden"
        self.assertEqual(_area_label(dest, center, 3), "片区 3")

    def test_anonymous_batch(self):
        self.room.destination.guide = {"sights": [
            {"name": "山脊", "lon": 110.015, "lat": 30.017},
            {"name": "金顶", "lon": 110.015, "lat": 30.016},
        ]}
        self.room.destination.save(update_fields=["guide"])
        path = self.root + "presence/sessions/"
        for i in range(10):
            self.client.force_authenticate(get_user_model().objects.create_user(username=f"anon{i}"))
            record = self.call(
                "post",
                path,
                takeover=False,
                client_session_id=str(uuid4()),
                room_id=str(self.room.uuid),
                policy_version=1,
                boundary_revision=1,
            )
            self.call(
                "put",
                path + record["session_id"] + "/",
                generation=record["generation"],
                seq="1",
                **self.cell("g:11001:3001" if i < 5 else "g:11002:3001"),
            )
        instant = now()
        with patch("map_chat.sharing.now", return_value=instant):
            batch = self.call("get", self.base + "presence/")
            self.assertEqual([a["name"] for a in batch["areas"]], ["金顶", "片区 2"])
            self.assertAlmostEqual(batch["areas"][0]["center"]["lat"], 30.015)
            preview = self.call("post", self.base + "location-preview/", **self.cell("a:44006:12006"))
            self.assertEqual(preview["label"], "金顶")
            self.assertEqual(batch["range"], "10–19")
            self.call("delete", path + record["session_id"] + "/")
            self.assertEqual(batch, self.call("get", self.base + "presence/"))
        with patch("map_chat.sharing.now", return_value=instant + timedelta(seconds=31)):
            protected = self.call("get", self.base + "presence/")
            self.assertEqual(protected["areas"], [])
            self.assertEqual(protected["range"], "5–9")
        with patch("map_chat.sharing.now", return_value=instant + timedelta(seconds=121)):
            expired = self.call("get", self.base + "presence/")
            self.assertEqual(expired["status"], "insufficient")
            self.assertNotIn("range", expired)

    def test_team_exit_invalidates_old_fix(self):
        plan = Plan.objects.create(
            client_uuid=uuid4(),
            organizer=self.a,
            lifecycle="confirmed",
            max_people=5,
            starts_at=now(),
            ends_eta=now() + timedelta(hours=3),
        )
        member = Participant.objects.create(
            plan=plan, user=self.b, status="accepted", confirmed_revision=1, requested_at=now()
        )
        version = Room.objects.get(plan=plan).member_revision
        root = self.root + f"teams/{plan.uuid}/"
        lease = self.call(
            "post",
            root + "live/",
            takeover=False,
            policy_version=1,
            client_session_id=str(uuid4()),
            member_revision=version,
            itinerary_revision=1,
        )
        path = root + "live/" + lease["session_id"] + "/"
        update = dict(
            generation=lease["generation"],
            seq="1",
            sampled_at=now().isoformat(),
            member_revision=version,
            point=dict(lon=110.01, lat=30.01),
            accuracy_m=5,
        )
        self.call("put", path, **update)
        self.assertFalse(Receipt.objects.filter(operation__in=["teamStart", "teamUpdate"]).exists())
        self.client.force_authenticate(self.b)
        self.assertEqual(len(self.call("get", root + "positions/")["items"]), 1)
        with override_settings(IM_TEAM_LIVE=False):
            self.call("get", root + "positions/", 403)
        member.status = "withdrawn"
        member.save()
        self.call("get", root + "positions/", 403)
        self.client.force_authenticate(self.a)
        self.assertFalse(self.call("get", root + "positions/")["items"])
        self.call("put", path, 409, **dict(update, seq="2"))
        self.assertTrue(self.call("delete", path)["ok"])
