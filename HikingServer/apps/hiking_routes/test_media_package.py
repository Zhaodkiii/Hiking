import hashlib
import json
from io import BytesIO
from types import SimpleNamespace
from unittest.mock import patch
from uuid import uuid4

import oss2
from django.test import SimpleTestCase, override_settings

from common.exceptions import APIError

from .management.catalog_package import _write, create_package


class Bucket:
    def __init__(self):
        self.objects = {}
        self.error = "FileAlreadyExists"

    def get_object_acl(self, key):
        if key not in self.objects:
            raise AssertionError("unexpected ACL probe on absent key")
        return SimpleNamespace(acl="private")

    def put_object(self, key, data, headers):
        if key in self.objects:
            raise oss2.exceptions.ServerError(409, {}, b"", {"Code": self.error})
        self.objects[key] = data

    def get_object(self, key):
        return BytesIO(self.objects[key])


@override_settings(HIKING_OSS_ENV="test", ALIYUN_OSS_BUCKET="test")
class MediaPackageTests(SimpleTestCase):
    def setUp(self):
        self.bucket = Bucket()
        patcher = patch("hiking_routes.management.catalog_package.worker_bucket", return_value=self.bucket)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.version_id, self.route_id = uuid4(), uuid4()
        self.waypoint = str(uuid4())

    def descriptors(self, index):
        asset = uuid4()
        def variant(name):
            digest = hashlib.sha256(f"{index}{name}".encode()).hexdigest()
            return {"bucket": "test", "size": 312987, "sha256": digest,
                        "final_key": f"hiking/test/media/99/{asset}/v1/{digest}/{name}.jpg"}
        return self.waypoint if index % 2 else None, variant("display"), variant("thumb")

    def package(self, photos):
        return create_package({"title": "山路", "geometry": {"coordinates": [[[116, 31], [116, 32]]]}},
                              self.version_id, self.route_id, 1, [{"id": self.waypoint}], photos)

    def test_thousand_photos_are_references_with_version_local_ids(self):
        photos = [self.descriptors(i) for i in range(1000)]
        assets, points, gallery = self.package(photos)
        self.assertEqual(len(self.bucket.objects), 3)
        self.assertEqual(len(assets), 2003)
        self.assertEqual(len(points[0]["photos"]), 500)
        self.assertEqual(len(gallery), 500)
        self.assertEqual(points[0]["photos"][0]["sort_order"], 2)
        self.assertEqual(gallery[0]["sort_order"], 1)
        manifest = self.bucket.objects[assets[-1]["final_key"]]
        self.assertNotIn(b"/media/", manifest)
        self.assertNotIn(b"final_key", manifest)
        self.assertEqual(len(json.loads(manifest)["files"]), 2002)
        self.version_id = uuid4()
        newer, _, _ = self.package(photos)
        self.assertEqual(len(self.bucket.objects), 6)
        self.assertEqual(newer[0]["final_key"], assets[0]["final_key"])
        self.assertNotEqual(newer[0]["uuid"], assets[0]["uuid"])

    def test_disallow_original_or_mismatched_pair(self):
        point, display, thumb = self.descriptors(1)
        with self.assertRaisesMessage(APIError, "INVALID_ROUTE_PHOTO"):
            self.package([(point, display, self.descriptors(2)[2])])
        display["final_key"] = "hiking/test/private/secret.jpg"
        with self.assertRaisesMessage(APIError, "INVALID_ROUTE_PHOTO"):
            self.package([(point, display, thumb)])
        self.assertEqual(self.bucket.objects, {})

    def test_recover_only_verified_existing_content(self):
        def put():
            return _write(self.route_id, self.version_id, "track.geojson", "track", True, b"track")
        first = put()
        for code in ["FileAlreadyExists", "ObjectAlreadyExists"]:
            self.bucket.error = code
            self.assertEqual(put(), first)
        self.bucket.objects[first["final_key"]] = b"wrong"
        with self.assertRaisesMessage(APIError, "ROUTE_SOURCE_FILE_MISMATCH"):
            put()
        self.bucket.error = "OperationAborted"
        with self.assertRaisesMessage(APIError, "OSS_UNAVAILABLE"):
            put()
