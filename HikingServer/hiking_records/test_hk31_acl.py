"""A valid checksum is necessary but insufficient for reusing historical bytes."""
from io import BytesIO
from types import SimpleNamespace as Row
from unittest.mock import MagicMock, patch
from uuid import uuid4

import oss2
from django.test import SimpleTestCase, override_settings

from common.exceptions import APIError
from common.oss_acl import require_private_reuse
from hiking_records import photo_assets, storage
from hiking_routes import geo_store, publication_files


@override_settings(ALIYUN_OSS_BUCKET="test", HIKING_OSS_ENV="test")
class ExistingObjectConsentTests(SimpleTestCase):
    def setUp(self):
        self.bucket = MagicMock()
        self.bucket.get_object_acl.return_value = Row(acl="default")
        self.conflict = oss2.exceptions.ServerError(409, {}, b"", {"Code": "FileAlreadyExists"})
        self.upload = Row(bucket="test", final_key="final", staging_key="stage", uuid=uuid4(), mime_type="image/jpeg")
        self.enterContext(patch.object(storage, "bucket_for_upload", return_value=self.bucket))
        self.enterContext(patch.object(publication_files, "bucket_for_upload", return_value=self.bucket))

    def tearDown(self):
        self.bucket.put_object_acl.assert_not_called()
        self.bucket.delete_object.assert_not_called()

    def test_private_only_and_matching_versions(self):
        for value in ("default", "public-read", "public-read-write", None, "", "Private"):
            with self.subTest(acl=value), self.assertRaises(APIError):
                self.bucket.get_object_acl.return_value = Row(acl=value)
                require_private_reuse(self.bucket, "key")
        self.bucket.get_object_acl.return_value = Row(acl="private", versionid="v2")
        with self.assertRaisesMessage(APIError, "UPLOADED_OBJECT_CHANGED"):
            require_private_reuse(self.bucket, "key", head=Row(versionid="v1"))
        require_private_reuse(self.bucket, "key", head=Row(versionid="v2"))
        self.bucket.get_object_acl.side_effect = oss2.exceptions.RequestError(TimeoutError())
        with self.assertRaisesMessage(APIError, "OSS_ACL_UNAVAILABLE"):
            require_private_reuse(self.bucket, "key")

    def test_private_copy_check_only_for_collisions(self):
        missing = oss2.exceptions.NotFound(404, {}, b"", {})
        staged = Row(etag="opaque")
        self.bucket.head_object.side_effect = [missing, staged, missing, staged, staged]
        with patch.object(storage, "_verify_object") as verify:
            storage.verify_and_promote(self.upload)
            self.bucket.get_object_acl.assert_not_called()
            self.bucket.copy_object.side_effect = self.conflict
            with self.assertRaisesMessage(APIError, "OSS_OBJECT_NOT_PRIVATE"):
                storage.verify_and_promote(self.upload)
            self.bucket.get_object_acl.assert_called_once_with("final")
            self.assertEqual(verify.call_count, 2)

    def test_original_recovery_never_reads_default_content(self):
        self.bucket.head_object.return_value = Row()
        with self.assertRaisesMessage(APIError, "OSS_OBJECT_NOT_PRIVATE"):
            storage.verify_and_promote(self.upload)
        self.bucket.get_object.assert_not_called()
        self.bucket.copy_object.assert_not_called()

    def test_rendering_and_package_collisions_must_be_private(self):
        def write_track():
            publication_files._write(uuid4(), uuid4(), "track.geojson", "track", True, b"data")

        for write in (write_track, lambda: photo_assets._write(self.upload, "thumb.jpg", b"data")):
            self.bucket.reset_mock()
            self.bucket.put_object.side_effect = None
            write()
            self.bucket.get_object_acl.assert_not_called()
            self.bucket.put_object.side_effect = self.conflict
            with self.assertRaisesMessage(APIError, "OSS_OBJECT_NOT_PRIVATE"):
                write()
            self.bucket.get_object_acl.assert_called_once()
            self.bucket.get_object.assert_not_called()

    @override_settings(HIKING_TEST_GEO_STORE=None)
    def test_geo_cache_cannot_substitute_for_acl(self):
        with patch.object(geo_store, "cache") as cache:
            cache.get.return_value = b"{}"
            with self.assertRaisesMessage(APIError, "OSS_OBJECT_NOT_PRIVATE"):
                geo_store.store("boundary", {})
            self.bucket.put_object.assert_not_called()
            self.bucket.put_object.side_effect = self.conflict
            cache.get.return_value = None
            with self.assertRaisesMessage(APIError, "OSS_OBJECT_NOT_PRIVATE"):
                geo_store.store("boundary", {})
            self.assertEqual(self.bucket.get_object_acl.call_count, 2)

    def test_kmz_import_and_race(self):
        from hiking_routes.management.commands import import_hiking_kmz as command

        with patch.object(command, "bucket_for_upload", return_value=self.bucket):
            self.bucket.object_exists.return_value = True
            with self.assertRaisesMessage(APIError, "OSS_OBJECT_NOT_PRIVATE"):
                command.put("key", b"photo", "image/jpeg")
            self.bucket.object_exists.return_value = False
            self.bucket.put_object.side_effect = self.conflict
            with self.assertRaisesMessage(APIError, "OSS_OBJECT_NOT_PRIVATE"):
                command.put("key", b"photo", "image/jpeg")
            self.bucket.put_object.side_effect = None
            self.bucket.get_object.return_value = BytesIO(b"photo")
            command.put("key", b"photo", "image/jpeg")
            self.assertEqual(self.bucket.get_object_acl.call_count, 2)
