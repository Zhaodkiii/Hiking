import json
import sqlite3
import tempfile
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

from django.contrib.auth import get_user_model
from django.test import TestCase, override_settings
from rest_framework.test import APIClient
from shapely.geometry import shape, Point

from .osm import candidate
from .test_s3_acceptance import ADMIN, rectangle


class BoundaryLookupTests(TestCase):
    url = ADMIN + "boundary-search/"

    def setUp(self):
        self.client = APIClient()
        self.admin = get_user_model().objects.create_superuser("osm-operator", password="fixture-password")
        self.area = rectangle(117, 31, 117.2, 31.2)
        self.area["coordinates"].extend(rectangle(117.05, 31.05, 117.15, 31.15)["coordinates"])

    def test_search_and_apply_to_draft(self):
        self.assertIn(self.client.get(self.url, {"q": "合肥"}).status_code, (401, 403))
        self.client.force_authenticate(get_user_model().objects.create_user("osm-reader"))
        self.assertEqual(self.client.get(self.url, {"q": "合肥"}).status_code, 403)
        self.client.force_authenticate(self.admin)
        with tempfile.TemporaryDirectory() as folder, override_settings(OSM_BOUNDARY_DIR=folder):
            with closing(sqlite3.connect(Path(folder) / "安徽省.sqlite3")) as db:
                db.execute("CREATE TABLE areas(id,name,kind,terms,geometry,date)")
                db.execute("INSERT INTO areas VALUES ('way/1','大蜀山','公园','大蜀山',?,'2026-12-16')",
                           (json.dumps(self.area),))
                db.commit()
            response = self.client.get(self.url, {"q": "合肥大蜀山", "online": "false"})
            self.assertIn("no-store", response["Cache-Control"])
            item, = response.json()["data"]["items"]
        geom = shape(item["geometry"])
        self.assertFalse(geom.covers(Point(117.1, 31.1)))
        self.assertTrue(geom.contains(Point(item["center_lon"], item["center_lat"])))
        draft = self.client.post(ADMIN, {"name": item["name"], "region_code": "CN-AH"},
                                 format="json").json()["data"]
        saved = self.client.put(ADMIN + draft["id"] + "/boundary-draft/", {
            "draft_revision": draft["draft_revision"], "source_kind": "osm", "quality": "approximate",
            "geometry": item["geometry"], "source_ref": item["source_ref"],
        }, format="json")
        self.assertEqual(saved.status_code, 200, saved.content)

    @override_settings(OSM_SEARCH_URL="https://example.invalid/search")
    @patch("httpx.stream")
    def test_only_real_polygons_and_cached(self, stream):
        self.client.force_authenticate(self.admin)
        response = stream.return_value.__enter__.return_value
        row = dict(osm_type="relation", osm_id=13, name="公园", geojson=self.area)
        response.iter_bytes.return_value = [json.dumps([row, row, dict(row, osm_type="node")]).encode()]
        for _ in range(2):
            data = self.client.get(self.url, {"q": "公园", "online": "true"}).json()["data"]
            self.assertEqual([r["id"] for r in data["items"]], ["relation/13"])
        stream.assert_called_once()
        self.assertEqual(self.client.get(self.url, {"q": "其他", "online": "true"}).status_code, 429)
        self.assertIsNone(candidate("way/4", "河流", "", "", {"type": "Point", "coordinates": [117, 31]}))
