from datetime import timedelta
from io import StringIO
from unittest.mock import patch
from uuid import uuid4

from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.core.management import call_command
from django.test import TestCase, override_settings
from django.utils.timezone import now
from rest_framework.test import APIClient

from accounts.models import SocialIdentity
from map_chat.models import Message, MessageFlag, Room
from map_chat.team_routes import resolve

from .models import Destination, DestinationBoundary, Route

BASE = "/api/v1/hiking/"
CAT = BASE + "spatial-catalog/"


@override_settings(IM_ENABLED=True, IM_TRAIL_ROUTES=True)
class SpatialCatalogTests(TestCase):
    @classmethod
    def setUpTestData(cls):
        call_command("seed_hiking_routes", "--demo", "--with-guide", stdout=StringIO())
        cls.route = Route.objects.get(seed_key="demo-loop")
        cls.place = cls.route.destination
        cls.room, _ = Room.objects.update_or_create(
            destination=cls.place, defaults=dict(type="destination", state="open", timezone="Asia/Shanghai")
        )

    def setUp(self):
        cache.clear()

    def test_cold_web_requests_never_get_oss(self):
        self.enterContext(patch("hiking_routes.geo_store._fetch", side_effect=AssertionError("OSS GET")))
        self.enterContext(patch("hiking_routes.geo_store.load", side_effect=AssertionError("resolved geometry")))
        version = self.route.published_version
        version.demo = False
        version.save(update_fields=["demo"])
        for path in [
            "destinations/", f"destinations/{self.place.uuid}/", "routes/?include_destinations=true",
            f"route-versions/{version.uuid}/", f"spatial-catalog/rooms/?ids={self.room.uuid}",
        ]:
            with self.subTest(path=path):
                response = self.client.get(BASE + path)
                self.assertEqual(response.status_code, 200, response.content)
        with patch("hiking_routes.geo_store.GeoJSONField.from_db_value", side_effect=AssertionError("parsed route")):
            self.assertEqual(resolve(uuid=version.uuid).pk, version.pk)

    def test_inventory_visibility_changes_and_filtered_rooms(self):
        def manifest():
            return self.client.get(CAT).json()["data"]

        def token():
            return next(d["token"] for d in manifest()["destinations"] if d["id"] == str(self.place.uuid))

        self.enterContext(patch("hiking_routes.geo_store._fetch", side_effect=AssertionError("OSS GET")))
        self.assertIn({"id": str(self.route.uuid), "version_id": str(self.route.published_version.uuid)},
                      manifest()["routes"])
        before = token()
        d, = self.client.get(CAT, {"destinations": self.place.uuid}).json()["data"]["items"]
        self.assertEqual(d["token"], before)
        self.assertIsNone(d["geometry"])
        self.assertEqual(len(d["boundary_object"]["bounds"]), 4)
        self.assertTrue(d["guide"]["photos"])
        self.assertIn("forecast_available", d)
        self.assertEqual(d["room_id"], str(self.room.uuid))
        r, = self.client.get(CAT, {"routes": self.route.uuid}).json()["data"]["items"]
        self.assertIn("geometry_object", r)
        ids = {"ids": f"{self.room.uuid},{uuid4()}"}
        found = self.client.get(CAT + "rooms/", ids)
        self.assertIn("no-store", found["Cache-Control"])
        item, = found.json()["data"]["items"]
        self.assertEqual(item["room_id"], str(self.room.uuid))
        self.assertNotIn("preview", item)
        Room.objects.filter(pk=self.room.pk).update(state="closed")
        second = token()
        self.assertNotEqual(second, before)
        self.assertEqual(self.client.get(CAT + "rooms/", ids).json()["data"]["items"], [])
        Route.objects.filter(pk=self.route.pk).update(status="withdrawn")
        self.assertNotEqual(second, token())
        self.assertEqual(self.client.get(CAT, {"routes": self.route.uuid}).json()["data"]["items"], [])
        Destination.objects.filter(pk=self.place.pk).update(status="hidden")
        self.assertNotIn(str(self.place.uuid), [d["id"] for d in manifest()["destinations"]])
        self.assertEqual(self.client.get(CAT, {"destinations": self.place.uuid}).json()["data"]["items"], [])

    def test_rooms_batch_respects_hidden_messages_with_no_inbox(self):
        client = APIClient()
        user = get_user_model().objects.create_user(username="catalog-reader")
        client.force_authenticate(user)
        stamp = now()
        for seq, text in enumerate(["shown", "hidden"], start=1):
            msg = Message.objects.create(
                room=self.room, client_message_id=uuid4(), request_hash="a"*64, kind="system", state="published",
                publish_seq=seq, published_at=stamp, expires_at=stamp + timedelta(hours=1), body=text,
            )
        MessageFlag.objects.create(message=msg, user=user, kind="hidden")
        data = client.get(CAT + "rooms/", {"ids": self.room.uuid}).json()["data"]
        item, = data["items"]
        self.assertEqual(item["preview"]["latest_visible_message"], "shown")
        self.assertEqual(item["preview"]["unread"], 1)

    def test_room_ids_are_deduplicated_and_require_visible_destinations(self):
        self.enterContext(patch("hiking_routes.geo_store.load", side_effect=AssertionError("resolved geometry")))
        path = CAT + "rooms/"
        place = Destination.objects.create(name="山口", region_code="CN", status="published")
        other = Room.objects.get(destination=place)
        Room.objects.filter(pk=other.pk).update(state="read_only")
        boundary = DestinationBoundary.objects.filter(pk=self.place.active_boundary_id)
        boundary.update(quality="verified")
        ids = {"ids": f"{other.uuid},{self.room.uuid},{other.uuid}"}
        page = self.client.get(path, ids).json()["data"]
        self.assertIsNone(page["next_cursor"])
        first, second = page["items"]
        self.assertEqual(first["room_id"], str(other.uuid))
        self.assertEqual(first["state"], "read_only")
        self.assertNotIn("boundary_revision", first)
        self.assertEqual(second["boundary_revision"], self.place.active_boundary.revision)
        self.assertNotIn("distance_m", second)
        self.assertNotIn("preview", second)
        boundary.update(quality="approximate")
        Destination.objects.filter(pk=place.pk).update(status="hidden")
        item, = self.client.get(path, ids).json()["data"]["items"]
        self.assertEqual(item["room_id"], str(self.room.uuid))
        self.assertNotIn("boundary_revision", item)

    def test_room_batch_validates_ids_and_account_access(self):
        path = CAT + "rooms/"
        ids = {"ids": str(self.room.uuid)}
        for params in ({}, {"ids": "bad"}, {"ids": ",".join([str(uuid4())] * 21)}):
            self.assertEqual(self.client.get(path, params).status_code, 400)
        with override_settings(IM_ENABLED=False):
            self.assertEqual(self.client.get(path, ids).status_code, 503)
        user = get_user_model().objects.create_user(username="device-only")
        SocialIdentity.objects.create(user=user, provider="device", provider_uid=str(uuid4()))
        client = APIClient()
        client.force_authenticate(user)
        self.assertEqual(client.get(path, ids).status_code, 403)

    def test_batch_limits(self):
        for params in [{"destinations": "bad"}, {"routes": ",".join([str(uuid4())] * 21)},
                       {"destinations": uuid4(), "routes": uuid4()}]:
            self.assertEqual(self.client.get(CAT, params).status_code, 400)

    def test_signed_boundary_link_is_version_scoped_and_not_cached(self):
        path = BASE + f"destinations/{self.place.uuid}/"
        with patch("hiking_routes.publication_files.bucket_for_upload") as signer, \
             patch("hiking_routes.geo_store.load", side_effect=AssertionError("read geometry")):
            metadata = self.client.get(path).json()["data"]["boundary_object"]
            self.assertEqual(set(metadata), {"size", "sha256", "bounds"})
            self.assertEqual(len(metadata["bounds"]), 4)
            signer.assert_not_called()
            signer.return_value.sign_url.return_value = "https://unit.oss-cn-beijing.aliyuncs.com/boundary"
            version_id = str(self.route.published_version.uuid)

            def links():
                return self.client.post(BASE + "geometry-links/", {
                    "destination_ids": [str(self.place.uuid), str(uuid4()), str(self.place.uuid)],
                    "version_ids": [version_id],
                }, content_type="application/json")
            with self.assertNumQueries(2):
                response = links()
            self.assertIn("no-store", response["Cache-Control"])
            version, link = response.json()["data"]["items"]
            self.assertEqual(version["version_id"], str(self.route.published_version.uuid))
            self.assertEqual(link["destination_id"], str(self.place.uuid))
            self.assertIn("expires_at", link)
            self.assertEqual(link["sha256"], metadata["sha256"])
            self.assertEqual(link["size"], metadata["size"])
            Destination.objects.filter(pk=self.place.pk).update(status="hidden")
            self.assertEqual(links().json()["data"]["items"], [])
            signer.assert_called_once()
            self.assertEqual(signer.return_value.sign_url.call_count, 2)

    def test_geometry_links_bounds_and_identifier_validation(self):
        route = str(self.route.published_version.uuid)
        for body in [{}, {"version_ids": ["bad"]}, {"destination_ids": [], "version_ids": []},
                     {"destination_ids": [str(self.place.uuid)], "version_ids": [route] * 20},
                     {"version_ids": [route], "key": "not-an-id"}]:
            with self.subTest(body=body):
                self.assertEqual(self.client.post(BASE + "geometry-links/", body,
                                                  content_type="application/json").status_code, 400)

    def test_list_omits_waypoints_and_gallery_but_keeps_cover(self):
        version = self.route.published_version
        version.public_photos = [{"file_id": "cover"}, {"file_id": "second"}]
        version.public_waypoints = [{"id": str(uuid4())}]
        version.save(update_fields=["public_photos", "public_waypoints"])
        row, = self.client.get(CAT, {"routes": self.route.uuid}).json()["data"]["items"]
        self.assertNotIn("waypoints", row)
        self.assertEqual(row["photos"], version.public_photos[:1])

    def test_destination_gallery_includes_waypoint_only_photos(self):
        version = self.route.published_version
        photos = [{"file_id": str(uuid4()), "thumbnail_file_id": str(uuid4())} for _ in range(15)]
        version.public_photos = []
        version.public_waypoints = [{"photos": photos + photos}]
        version.save(update_fields=["public_photos", "public_waypoints"])
        url = BASE + f"destinations/{self.place.uuid}/routes/"
        def fetch(**params):
            items = self.client.get(url, {"relation": "all", **params}).json()["data"]["items"]
            return next(i for i in items if i["version_id"] == str(version.uuid))
        self.assertEqual(fetch()["photos"], [])
        row = fetch(gallery="true")
        self.assertNotIn("waypoints", row)
        self.assertEqual(len({p["file_id"] for p in row["photos"]}), 9)
        self.assertEqual(row["photos"], fetch(gallery="true")["photos"])

    def test_home_photo_sampling_and_place_supplement(self):
        version = self.route.published_version
        photos = [{"file_id": str(uuid4()), "thumbnail_file_id": str(uuid4())} for _ in range(15)]
        version.public_photos = photos[:1]
        version.public_waypoints = [{"photos": photos + [None, {}]}]
        version.save(update_fields=["public_photos", "public_waypoints"])
        url = BASE + "map-window/"
        query = dict(west=-180000, east=180000, south=-90000, north=90000, markers="direct")
        def fetch(layer):
            return self.client.get(url, dict(query, layer=layer)).json()["data"]
        def route():
            return next(r for r in fetch("mixed")["items"] if r["id"] == str(self.route.uuid))
        row = route()
        self.assertNotIn("waypoints", row)
        self.assertEqual(len(set(p["file_id"] for p in row["photos"])), 9)
        self.assertTrue(all(p in photos for p in row["photos"]))
        self.assertEqual(row["photos"], route()["photos"])

        def place():
            return next(p for p in fetch("places")["destinations"] if p["id"] == str(self.place.uuid))
        urls = [f"https://example.org/{n}.jpg" for n in range(11)]
        self.place.guide = {"photos": [urls[0]] * 2, "sights": [{"photo_url": urls[1]}]}
        self.place.save(update_fields=["guide"])
        card = place()
        self.assertEqual(card["guide"]["photos"], urls[:2])
        self.assertEqual(sum(len(r["photos"]) for r in card["preview_routes"]), 7)
        self.place.guide = {"photos": urls}
        self.place.save(update_fields=["guide"])
        self.assertEqual(place()["guide"]["photos"], urls[:9])
        self.place.guide = {}
        self.place.save(update_fields=["guide"])
        version.public_photos = []
        version.public_waypoints = [{"photos": photos[:2] * 2}]
        version.save(update_fields=["public_photos", "public_waypoints"])
        self.assertEqual(len(route()["photos"]), 2)
        self.assertEqual(sum(len(r["photos"]) for r in place()["preview_routes"]), 2)
        self.route.status = Route.Status.WITHDRAWN
        self.route.save(update_fields=["status"])
        self.assertNotIn("preview_routes", place())

    def test_map_windows(self):
        client = APIClient()
        url = BASE + "map-window/"
        world = dict(west=-180000,east=180000,south=-85000,north=85000)
        self.assertEqual(client.get(url,dict(world,east=-180000)).status_code,400)
        result = client.get(url, world)
        self.assertIn("max-age=300", result["Cache-Control"])
        self.assertEqual(client.get(url, world, HTTP_IF_NONE_MATCH=result["ETag"]).status_code, 304)
        data = result.json()["data"]
        self.assertIsNone(data["next_cursor"])
        for layer, omitted in (("routes", "places"), ("places", "routes")):
            clusters = client.get(url, dict(world, layer=layer)).json()["data"]["clusters"]
            self.assertTrue(all(cell[omitted] == 0 for cell in clusters))
        self.assertFalse(data["items"])
        self.assertFalse(data["destinations"])
        self.assertGreater(sum(c["routes"] for c in data["clusters"]),0)
        self.assertLessEqual(len(data["clusters"]),100)
        x,y = int(self.place.center_lon*1000),int(self.place.center_lat*1000)
        window = dict(west=x-500,east=x+500,south=y-500,north=y+500)
        data = client.get(url,window).json()["data"]
        self.assertIn(str(self.route.uuid),[r["id"] for r in data["items"]])
        self.assertLessEqual(len(data["items"]),20)
        data = client.get(url,dict(window,layer="places")).json()["data"]
        self.assertFalse(data["items"])
        self.assertIn(str(self.place.uuid),[p["id"] for p in data["destinations"]])
        self.assertFalse(client.get(CAT,{"places_only":"1"}).json()["data"]["routes"])

    def test_direct_map_markers(self):
        url = BASE + "map-window/"
        query = dict(west=-180000, east=180000, south=-90000, north=90000,
                     layer="places", markers="direct", overview="true")
        def fetch(**kwargs):
            return self.client.get(url, {**query, **kwargs}).json()["data"]
        data = fetch()
        self.assertNotIn("clusters", data)
        self.assertEqual(data["items"], [])
        marker = next(m for m in data["markers"] if m["id"] == str(self.place.uuid))
        self.assertEqual(marker["center_lon"], self.place.center_lon)
        self.assertEqual(marker["name"], self.place.name)
        self.assertNotIn("guide", marker)
        self.assertTrue(marker["published_route_count"])
        self.assertFalse(fetch(region="nonexistent")["markers"])
        self.assertNotIn("markers", fetch(layer="routes"))
        self.route.status = Route.Status.WITHDRAWN
        self.route.save(update_fields=["status"])
        updated = next(m for m in fetch()["markers"] if m["id"] == marker["id"])
        self.assertEqual(updated["published_route_count"], marker["published_route_count"] - 1)

    def test_regional_markers_keep_dense_and_isolated_places_on_pan(self):
        x, y = self.place.center_lon, self.place.center_lat
        for i in range(12):
            Destination.objects.create(name=f"Neighbor {i}", region_code=self.place.region_code,
                                       center_lon=x, center_lat=y, status=Destination.Status.PUBLISHED)
        far = Destination.objects.create(name="Isolated", region_code=self.place.region_code,
                                         center_lon=x+4, center_lat=y, status=Destination.Status.PUBLISHED)

        def markers(offset):
            query = dict(west=int(x*1000)-5000+offset, east=int(x*1000)+5000+offset,
                         north=int(y*1000)+8000, south=int(y*1000)-8000,
                         layer="places", markers="direct", region=self.place.region_code)
            data = self.client.get(BASE + "map-window/", query).json()["data"]
            self.assertNotIn("clusters", data)
            return [row["id"] for row in data["markers"]]

        ids = markers(0)
        self.assertEqual(ids, markers(100))
        self.assertIn(str(self.place.uuid), ids)
        self.assertIn(str(far.uuid), ids)
        self.assertEqual(len(ids), 4)

    def test_direct_markers_are_independent_of_pages(self):
        x, y = self.place.center_lon, self.place.center_lat
        Destination.objects.bulk_create([
            Destination(name=f"Place {i}", region_code="POI", center_lon=x + i / 100,
                        center_lat=y, status=Destination.Status.PUBLISHED) for i in range(25)
        ])
        query = dict(west=int(x*1000)-1, east=int(x*1000)+250,
                     north=int(y*1000)+10, south=int(y*1000)-10,
                     layer="places", markers="direct", region="POI")
        url = BASE + "map-window/"
        first = self.client.get(url, query).json()["data"]
        second = self.client.get(url, dict(query, cursor=first["next_cursor"])).json()["data"]
        ids = {m["id"] for m in first["markers"]}
        self.assertEqual(len(first["destinations"]), 20)
        self.assertTrue(ids.intersection(p["id"] for p in second["destinations"]))
        self.assertNotIn("markers", second)
        self.assertEqual(len(first["destinations"] + second["destinations"]), 25)

    def test_world_cache_honors_withdrawal(self):
        from .map_window import _overviews
        _overviews.clear()
        self.addCleanup(_overviews.clear)
        world = dict(west=-180000, east=180000, south=-90000, north=90000)
        def count():
            data = self.client.get(BASE + "map-window/", world).json()["data"]
            return sum(row["routes"] for row in data["clusters"])
        before = count()
        self.assertEqual(before, count())
        self.route.status = Route.Status.WITHDRAWN
        self.route.save(update_fields=["status"])
        self.assertEqual(count(), before - 1)

    def test_window_index_missing_and_partial_start(self):
        from .models import TrackIndex
        x, y = self.place.center_lon, self.place.center_lat
        window = dict(west=int(1000*x)-10, east=int(1000*x)+10,
                      south=int(1000*y)-10, north=int(1000*y)+10)
        def matches():
            data = self.client.get(BASE + "map-window/", window).json()["data"]
            return sum(row["id"] == str(self.route.uuid) for row in data["items"])
        version = self.route.published_version
        TrackIndex.objects.filter(version=version).delete()
        self.assertEqual(matches(), 1)
        for lon, lat, expected in ((x, y, 1), (None, y, 1), (x, None, 1),
                                   (None, None, 1), (x+1, y, 0), (None, y+1, 0)):
            TrackIndex.objects.update_or_create(version=version, defaults=dict(
                revision=1, source_hash="test", start_lon=lon, start_lat=lat))
            self.assertEqual(matches(), expected)
