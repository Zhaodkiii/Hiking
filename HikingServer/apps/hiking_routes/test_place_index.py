from unittest.mock import patch
from uuid import uuid4

from django.contrib.auth import get_user_model
from django.core.management import call_command
from django.test import TestCase
from django.utils.timezone import now
from rest_framework.test import APIClient

from hiking_records.models import HikingActivity
from hiking_records.spatial import profile
from .geometry import distance
from .models import Destination, DestinationBoundary, RouteVersion, TrackIndex
from .place_index import memberships, drain
from .services import published_routes

TRACK = [[[116.90, 31.81], [117.01, 31.81]]]
PRIVATE = "/api/v1/hiking/me/place-activities/"


class PlaceIndexTests(TestCase):
    def setUp(self):
        self.owner = get_user_model().objects.create_user("track-owner")
        self.api = APIClient()
        self.api.force_authenticate(self.owner)
        self.dest = Destination.objects.create(name="区", region_code="340111", status="published")
        self.set_boundary(117, 1)
        self.public = f"/api/v1/hiking/destinations/{self.dest.uuid}/routes/"

    def set_boundary(self, x, revision):
        self.dest.active_boundary = DestinationBoundary.objects.create(
            destination=self.dest, revision=revision, reason="test",
            geometry={"type": "Polygon", "coordinates": [[
                [x, 31.8], [x+.02, 31.8], [x+.02, 31.82], [x, 31.82], [x, 31.8],
            ]]})
        self.dest.save()

    def items(self, relation="all"):
        response = self.api.get(PRIVATE, {"destination_id": self.dest.uuid, "relation": relation})
        self.assertEqual(response.status_code, 200)
        self.assertIn("no-store", response["Cache-Control"])
        return response.json()["data"]["items"]

    @patch("hiking_routes.place_index.private_track", return_value=(profile(TRACK, distance), {"distance_m": 10400}))
    def test_historical_activity(self, read):
        activity = HikingActivity.objects.create(uuid=uuid4(), owner=self.owner, status="finished", sync_revision=1)
        self.assertEqual(drain()["indexed"], 1)
        self.assertEqual(drain()["indexed"], 0)
        read.assert_called_once()
        rows = self.items()
        self.assertEqual(len(rows), 1)
        self.assertNotIn("geometry", rows[0])
        self.assertFalse(rows[0]["place_match"]["primary"])
        self.assertEqual(self.items("via"), rows)
        self.assertEqual(self.items("end"), rows)
        self.assertEqual(self.items("start"), [])
        self.assertEqual(self.api.get(self.public, {"relation": "all"}).json()["data"]["items"], [])
        self.api.force_authenticate(get_user_model().objects.create_user("other-reader"))
        self.assertEqual(self.items(), [])
        self.assertEqual(self.api.get(PRIVATE, {"activity_id": activity.uuid}).json()["data"]["items"], [])
        self.api.force_authenticate(self.owner)
        self.set_boundary(118, 2)
        self.assertEqual(self.items(), [])
        self.assertEqual(drain()["indexed"], 1)
        read.assert_called_once()
        self.assertEqual(self.items(), [])
        activity.destination_id = self.dest.uuid
        activity.destination_assignment = "manual"
        activity.sync_revision += 1
        activity.save()
        drain()
        self.assertTrue(self.items()[0]["place_match"]["primary"])
        activity.deleted_at = now()
        activity.save()
        self.assertEqual(self.items(), [])
        drain()
        self.assertFalse(TrackIndex.objects.exists())

    def test_primary_and_graze(self):
        line = [[[117.001, 31.81], [117.011, 31.81]]]
        self.assertTrue(memberships(line, [self.dest], infer=True)[0].primary)
        self.assertFalse(memberships(line, [self.dest])[0].primary)
        graze = [[[116.999, 31.81], [117.001, 31.81], [116.999, 31.81]]]
        self.assertEqual(memberships(graze, [self.dest]), [])
        self.assertFalse(memberships([graze[0][:2]], [self.dest])[0].via)

    def test_public_secondary_destination(self):
        call_command("seed_hiking_routes", "--demo", verbosity=0)
        route = published_routes().first()
        RouteVersion.objects.filter(pk=route.published_version_id).update(
            demo=False, geometry={"type": "MultiLineString", "coordinates": TRACK})
        self.assertEqual(drain()["failed"], 0)
        for relation in ("all", "via", "end"):
            rows = self.api.get(self.public, {"relation": relation}).json()["data"]["items"]
            self.assertEqual(len(rows), 1)
            self.assertTrue(rows[0]["place_match"]["end_hit"])
        self.assertEqual(self.api.get(self.public, {"relation": "start"}).json()["data"]["items"], [])
        self.assertEqual(self.api.get(self.public).json()["data"]["items"], [])

    def test_new_place_pages_only_matching_boxes_and_preserves_other_links(self):
        first = [HikingActivity.objects.create(
            uuid=uuid4(), owner=self.owner, status="finished", sync_revision=1) for _ in range(4)]
        far = [[[100, 30], [100.1, 30]]]
        with patch("hiking_routes.place_index.private_track",
                   side_effect=lambda a: (profile(far if a.pk == first[-1].pk else TRACK, distance), {})):
            self.assertEqual(drain()["indexed"], 4)
        old = list(TrackIndex.objects.filter(places__destination=self.dest).values_list("places__pk", flat=True))
        original = self.dest
        self.dest = Destination.objects.create(name="新区", region_code="340112", status="published")
        self.set_boundary(116.895, 1)
        with patch("hiking_routes.place_index.private_track", side_effect=AssertionError("read original")):
            self.assertEqual(drain(2), {"indexed": 2, "failed": 0})
            self.assertEqual(drain(2), {"indexed": 1, "failed": 0})
            self.assertEqual(len(self.items("start")), 3)
            self.assertEqual(self.items("end"), [])
            self.dest.status = "hidden"
            self.dest.save()
            self.assertEqual(drain()["indexed"], 3)
            self.assertEqual(self.items(), [])
        self.assertEqual(old, list(TrackIndex.objects.filter(
            places__destination=original).values_list("places__pk", flat=True)))

    def test_failed_job_retries_without_overwriting_valid_index(self):
        from django.core.cache import cache, caches
        from .models import SpatialJob
        activity = HikingActivity.objects.create(uuid=uuid4(), owner=self.owner, status="finished", sync_revision=1)
        with patch("hiking_routes.place_index.private_track", return_value=(profile(TRACK, distance), {})):
            self.assertEqual(drain()["indexed"], 1)
        link = TrackIndex.objects.get(activity=activity).places.get()
        self.set_boundary(117.001, 2)
        cache.clear()
        caches["map_chat"].clear()
        with patch("hiking_routes.geo_store._fetch", side_effect=ValueError("checksum")):
            with self.assertLogs("hiking_routes.place_index", level="ERROR"):
                self.assertEqual(drain()["failed"], 1)
        self.assertEqual(SpatialJob.objects.get().attempts, 1)
        self.assertEqual(TrackIndex.objects.get(activity=activity).places.get().pk, link.pk)
        self.assertEqual(self.items(), [])
        SpatialJob.objects.update(due=now())
        self.assertEqual(drain()["indexed"], 1)
        self.assertEqual(len(self.items()), 1)

    def test_public_match_uses_summary_even_with_empty_route_cache(self):
        from django.core.cache import cache
        from .geo_store import _fetch
        call_command("seed_hiking_routes", "--demo", verbosity=0)
        route = published_routes().first()
        RouteVersion.objects.filter(pk=route.published_version_id).update(
            demo=False, geometry={"type": "MultiLineString", "coordinates": TRACK})
        cache.clear()
        with patch("hiking_routes.geo_store._fetch", wraps=_fetch) as fetch:
            self.assertEqual(drain()["failed"], 0)
            self.assertTrue(TrackIndex.objects.get(version=route.published_version).places.filter(
                destination=self.dest, end_hit=True).exists())
            self.assertFalse(any("/route/" in call.args[0]["key"] for call in fetch.call_args_list))
        ref = DestinationBoundary.objects.values_list("geometry", flat=True).get(pk=self.dest.active_boundary_id)
        self.assertNotIn("coordinates", ref)
        self.assertIn("/boundary/", ref["key"])
