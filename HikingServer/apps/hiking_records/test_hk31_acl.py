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
        self.upload = Row(bucket="test", final_key="final", uuid=uuid4(), mime_type="image/jpeg")
        self.enterContext(patch.object(storage, "worker_bucket", return_value=self.bucket))
        self.enterContext(patch.object(publication_files, "worker_bucket", return_value=self.bucket))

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

    def test_altered_direct_upload_path_fails_before_grant_or_validation(self):
        self.upload.activity = Row(uuid=uuid4(), owner_id=2)
        self.upload.owner_id = 2
        self.upload.file_uuid = uuid4()
        self.upload.client_file_uuid = uuid4()
        self.upload.generation = None
        self.upload.purpose = "activity_photo"
        for action in (storage.sign_put, storage.verify_upload):
            with self.assertRaisesMessage(APIError, "FILE_NOT_FOUND"):
                action(self.upload)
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

        with patch.object(command, "worker_bucket", return_value=self.bucket):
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
