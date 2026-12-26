from unittest.mock import patch

from django.test import TestCase

from .geo_store import PublicTrace
from .models import Route, RouteVersion, TrackIndex

API = "/api/v1/hiking/"


class NearbyDeliveryTests(TestCase):
    def publish(self, lon, *, inline=False, indexed=False):
        route = Route.objects.create()
        geometry = {"type": "MultiLineString", "coordinates": [[[lon, 31], [lon, 31.001], [lon, 31.002]]]}
        version = RouteVersion.objects.create(
            route=route, version_no=1, title="山路", difficulty="easy", distance_m=222,
            geometry=PublicTrace(geometry["coordinates"], track=None) if inline else geometry,
        )
        route.status = Route.Status.PUBLISHED
        route.published_version = version
        route.save()
        if indexed:
            TrackIndex.objects.create(version=version, revision=1, source_hash="a"*64, start_lon=lon, start_lat=31)
        return version

    def test_distance_pagination_and_pending_index_without_oss(self):
        near = self.publish(179.999, indexed=True)
        across = self.publish(-179.999)
        inline = self.publish(179.99, inline=True)
        self.publish(170, indexed=True)
        params = dict(lon=179.999, lat=31, radius_m=1100, limit=1)
        with patch("hiking_routes.geo_store.load", side_effect=AssertionError("OSS read")), \
                patch("hiking_routes.publication_files.bucket_for_upload") as bucket:
            for version in [near, across, inline]:
                page = self.client.get(API+"routes/nearby/", params).json()["data"]
                item, = page["items"]
                self.assertEqual(item["version_id"], str(version.uuid))
                self.assertEqual("geometry_object" in item, version != inline)
                if version == near:
                    self.assertEqual(item["start_distance_m"], 0)
                if version == across:
                    self.assertAlmostEqual(item["start_distance_m"], 191, delta=2)
                params["cursor"] = page["next_cursor"]
            self.assertIsNone(params["cursor"])
            bucket.assert_not_called()

    def test_direct_detail_and_withdrawal(self):
        version = self.publish(117)
        path = API + f"route-versions/{version.uuid}/"
        with patch("hiking_routes.geo_store.load", side_effect=AssertionError("OSS read")), \
                patch("hiking_routes.publication_files.bucket_for_upload") as bucket:
            bucket.return_value.sign_url.return_value = "https://unit.oss-cn-beijing.aliyuncs.com/test"
            detail = self.client.get(path).json()["data"]
            obj = detail["geometry_object"]
            self.assertEqual(set(obj), {"size", "sha256"})
            bucket.assert_not_called()
            inline = self.publish(116, inline=True)

            def links():
                return self.client.post(API + "geometry-links/", {
                    "version_ids": [str(version.uuid), str(inline.uuid)]
                }, content_type="application/json")
            response = links()
            self.assertIn("no-store", response["Cache-Control"])
            link, = response.json()["data"]["items"]
            self.assertEqual(link["version_id"], str(version.uuid))
            self.assertEqual(link["sha256"], obj["sha256"])
            self.assertEqual(link["size"], obj["size"])
            version.route.status = Route.Status.WITHDRAWN
            version.route.save()
            self.assertEqual(links().json()["data"]["items"], [])
            bucket.return_value.sign_url.assert_called_once()

    def test_unregistered_mobile_preview_is_never_served_as_a_full_route(self):
        version = self.publish(116, inline=True)
        with patch("hiking_routes.geo_store.load", side_effect=AssertionError("OSS read")):
            summary, = self.client.get(API + "spatial-catalog/", {
                "routes": str(version.route.uuid),
            }).json()["data"]["items"]
            detail = self.client.get(API + f"route-versions/{version.uuid}/").json()["data"]
            for item in (summary, detail):
                self.assertIsNone(item["geometry"])
                self.assertNotIn("geometry_object", item)
