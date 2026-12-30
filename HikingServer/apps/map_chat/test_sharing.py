from datetime import timedelta
from unittest.mock import patch
from uuid import uuid4

from django.contrib.auth import get_user_model
from django.core.cache.backends.locmem import LocMemCache
from django.test import TestCase, override_settings
from django.utils.dateparse import parse_datetime
from django.utils.timezone import now
from rest_framework.test import APIClient

from hiking_plans.models import Participant, Plan
from hiking_routes.models import Destination, DestinationBoundary

from .models import Block, Receipt, Room
from .sharing import CACHE
from .urls import route, spec, validate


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

    @staticmethod
    def exact():
        return dict(boundary_revision=1, sampled_at=now().isoformat(),
                    point={"lon": 110.003456, "lat": 30.004321}, accuracy_band="good")

    def test_switch_sliding_lease_renews_only_on_valid_sample_and_expires(self):
        body = {"client_session_id": str(uuid4()), "takeover": False, "boundary_revision": 1, "policy_version": 1}
        origin = now().replace(microsecond=0)
        with patch("map_chat.sharing.now", return_value=origin):
            lease = self.call("post", self.path, **body)
            self.assertEqual(lease["interval_seconds"], 60)
            self.assertEqual(parse_datetime(lease["lease_until"]), origin + timedelta(seconds=90))
            path = self.path + lease["session_id"] + "/"
            self.client.force_authenticate(self.b)
            self.assertEqual(self.call("get", self.path)["items"], [])
            self.client.force_authenticate(self.a)
        for seq, elapsed in enumerate((0, 45, 120), 1):
            instant = origin + timedelta(seconds=elapsed)
            with patch("map_chat.sharing.now", return_value=instant):
                sample = dict(self.exact(), sampled_at=instant.isoformat(), generation=lease["generation"], seq=str(seq))
                ack = self.call("put", path, **sample)
                self.assertEqual(parse_datetime(ack["lease_until"]), instant + timedelta(seconds=90))
                self.assertEqual(ack["lease_until"], ack["expires_at"])
                self.assertEqual(self.call("post", self.path, **body)["lease_until"], ack["lease_until"])
        with patch("map_chat.sharing.now", return_value=origin + timedelta(seconds=180)):
            self.call("put", path, 422, **dict(sample, seq="4", point={"lat": 30.1, "lon": 109.99999},
                                                 sampled_at=(origin + timedelta(seconds=180)).isoformat()))
            self.client.force_authenticate(self.b)
            self.assertEqual(len(self.call("get", self.path)["items"]), 1)
        with patch("map_chat.sharing.now", return_value=origin + timedelta(seconds=211)):
            self.assertEqual(self.call("get", self.path)["items"], [])
            self.client.force_authenticate(self.a)
            self.call("put", path, 409, **dict(sample, seq="5",
                                                 sampled_at=(origin + timedelta(seconds=211)).isoformat()))
        self.assertFalse(Receipt.objects.filter(operation__in=["avatarStart", "avatarUpdate"]).exists())

    @staticmethod
    def exact():
        return dict(boundary_revision=1, sampled_at=now().isoformat(),
                    point={"lon": 110.003456, "lat": 30.004321}, accuracy_band="good")

    def test_switch_stop_twice_and_late_put_cannot_revive_or_cancel_new_session(self):
        def start():
            return self.call("post", self.path, client_session_id=str(uuid4()), takeover=False,
                             boundary_revision=1, policy_version=1)

        first = start()
        path = self.path + first["session_id"] + "/"
        self.call("put", path, **self.exact(), seq="1", generation=first["generation"])
        self.assertTrue(self.call("delete", path)["ok"])
        second = start()
        self.call("put", self.path + second["session_id"] + "/", **self.exact(),
                  seq="1", generation=second["generation"])
        self.assertTrue(self.call("delete", path)["ok"])
        self.call("put", path, 404, **self.exact(), seq="2", generation=first["generation"])
        self.client.force_authenticate(self.b)
        self.assertEqual([p["session_id"] for p in self.call("get", self.path)["items"]], [second["session_id"]])

    def test_room_switch_and_reordered_packets_do_not_cross_rooms(self):
        start = {"client_session_id": str(uuid4()), "takeover": True, "boundary_revision": 1, "policy_version": 1}
        old = self.call("post", self.path, **start)
        old_path = self.path + old["session_id"] + "/"
        self.call("put", old_path, seq="1", generation=old["generation"], **self.exact())
        dest = Destination.objects.create(name="邻山", region_code="CN", status="published")
        dest.active_boundary = DestinationBoundary.objects.create(
            destination=dest, revision=1, quality="verified", reason="test",
            geometry=self.room.destination.active_boundary.geometry,
        )
        dest.save()
        room = Room.objects.get(destination=dest)
        path = self.root + f"rooms/{room.uuid}/avatar-shares/"
        other = self.call("post", path, **dict(start, client_session_id=str(uuid4())))
        target = path + other["session_id"] + "/"
        self.call("put", target, seq="1", generation=other["generation"], **self.exact())
        self.call("post", self.path, 409, **start)
        self.call("delete", old_path)
        self.call("put", old_path, 404, seq="2", generation=old["generation"], **self.exact())
        self.client.force_authenticate(self.b)
        self.assertEqual(self.call("get", self.path)["items"], [])
        self.assertEqual(len(self.call("get", path)["items"]), 1)
        self.client.force_authenticate(self.a)
        with override_settings(IM_AVATARS=False):
            self.call("put", target, 403, seq="2", generation=other["generation"], **self.exact())
            self.assertTrue(self.call("delete", target)["ok"])

    def test_boundary_revision_cannot_be_changed_inside_a_session(self):
        body = {"client_session_id": str(uuid4()), "takeover": False, "boundary_revision": 1, "policy_version": 1}
        lease = self.call("post", self.path, **body)
        path = self.path + lease["session_id"] + "/"
        destination = self.room.destination
        destination.active_boundary = DestinationBoundary.objects.create(
            destination=destination, revision=2, quality="verified", reason="test",
            geometry=destination.active_boundary.geometry,
        )
        destination.save()
        for revision in (1, 2):
            self.call("put", path, 409, generation=lease["generation"], seq="1",
                      **dict(self.exact(), boundary_revision=revision))
        self.call("delete", path)
        self.call("post", self.path, 409, **dict(body, boundary_revision=2))

    def test_old_consent_deadline_is_never_extended(self):
        lease = self.start()
        end = parse_datetime(lease["lease_until"])
        sample = end - timedelta(seconds=30)
        with patch("map_chat.sharing.now", return_value=sample):
            result = self.call("put", self.path + lease["session_id"] + "/", seq="1",
                               generation=lease["generation"], **dict(self.exact(), sampled_at=sample.isoformat()))
            self.assertEqual(result["lease_until"], lease["lease_until"])
            self.assertEqual(result["expires_at"], lease["lease_until"])

    def test_nearby_avatars_obey_radius_room_and_viewer_permissions(self):
        path = self.root + "avatar-shares/nearby/"
        center = dict(lat=30, lon=110)
        lease = self.start()
        target = self.path + lease["session_id"] + "/"
        avatar = self.call("put", target, generation=lease["generation"], seq="1", **self.exact())["own_avatar"]
        self.assertEqual(self.call("get", path, **center)["items"], [])
        self.client.force_authenticate(self.b)
        self.call("get", path, status=400, lat=30)
        self.assertEqual(self.call("get", path, lat=30.1, lon=110)["items"], [])
        # Just over 5 km from the rounded center, potentially within 5 km of the fix.
        self.assertFalse(self.call("get", path, lat=30.05, lon=110)["items"])
        self.assertTrue(self.call("get", path, lat=30.05, lon=110, rounded="true")["items"])
        self.assertEqual(self.call("get", path, **center)["items"],
                         [dict(room_id=str(self.room.uuid), avatar=avatar)])
        block = Block.objects.create(actor=self.b, target=self.a)
        self.assertFalse(self.call("get", path, **center)["items"])
        block.delete()
        Room.objects.filter(pk=self.room.pk).update(avatar_enabled=False)
        self.assertFalse(self.call("get", path, **center)["items"])
        Room.objects.filter(pk=self.room.pk).update(avatar_enabled=True)
        self.client.force_authenticate(self.a)
        self.call("delete", target)
        self.client.force_authenticate(self.b)
        self.assertFalse(self.call("get", path, **center)["items"])

    def test_two_public_avatars_and_stop_independent_of_anonymous_counts(self):
        def publish():
            lease = self.start()
            target = self.path + lease["session_id"] + "/"
            ack = self.call("put", target, generation=lease["generation"], seq="1", **self.exact())
            return target, ack["own_avatar"]

        path_a, a = publish()
        self.assertEqual(a["center"], self.exact()["point"])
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

    def test_map_look_respects_profile_visibility_without_outing(self):
        from hiking_routes.models import HikingProfile
        look = dict(hair=1, hat=0, coat=2, gear=1, skill=3, character="Russell")
        profile, _ = HikingProfile.objects.update_or_create(
            user=self.a, defaults={"is_public": True, "plaza_look": look})
        lease = self.start()
        self.call("put", self.path + lease["session_id"] + "/", generation=lease["generation"],
                  seq="1", **self.exact())
        self.client.force_authenticate(self.b)
        item = self.call("get", self.path)["items"][0]
        self.assertEqual(item["look"], look)
        self.assertNotIn("outing", item)
        profile.is_public = False
        profile.save(update_fields=["is_public"])
        self.assertNotIn("look", self.call("get", self.path)["items"][0])

    def test_map_invitation_requires_public_opt_in_today(self):
        from hiking_plans.outings import Outing, today
        row = Outing.objects.create(destination=self.room.destination, user=self.a, day=today())
        lease = self.start()
        self.call("put", self.path + lease["session_id"] + "/", generation=lease["generation"],
                  seq="1", **self.exact())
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
        update = dict(self.exact(), generation=lease["generation"], seq="1")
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
            "put", self.path + new["session_id"] + "/", generation=new["generation"], seq="1", **self.exact()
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
        from .core import Failure
        from .sharing import resolve_preview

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
        from hiking_routes.models import HikingProfile
        look = dict(hair=0, hat=1, coat=0, gear=1, skill=2, character="Carl")
        HikingProfile.objects.update_or_create(user=self.a, defaults={"is_public": True, "plaza_look": look})
        (member_pin,) = self.call("get", root + "positions/")["items"]
        self.assertEqual(member_pin["look"], look)
        with override_settings(IM_TEAM_LIVE=False):
            self.call("get", root + "positions/", 403)
        member.status = "withdrawn"
        member.save()
        self.call("get", root + "positions/", 403)
        self.client.force_authenticate(self.a)
        self.assertFalse(self.call("get", root + "positions/")["items"])
        self.call("put", path, 409, **dict(update, seq="2"))
        self.assertTrue(self.call("delete", path)["ok"])
