import base64
import gzip
from hashlib import md5, sha256
from io import BytesIO
from unittest.mock import patch
from uuid import uuid4

from django.contrib.auth import get_user_model
from django.test import override_settings
from PIL import Image
from rest_framework.test import APITestCase

from file_manager.models import ManagedFile

from .models import HikingUploadSession

BASE = "/api/v1/hiking/"
def _jpeg_fixture():
    buffer = BytesIO()
    Image.new("RGB", (8, 6), "green").save(buffer, format="JPEG")
    return buffer.getvalue()


PHOTO = _jpeg_fixture()
PHOTO_MD5 = base64.b64encode(md5(PHOTO).digest()).decode("ascii")


class FakeBucket:
    # Deliberately provides no HEAD, GET, copy, delete or PUT methods.
    def sign_url(self, method, key, expires, **kwargs):
        return f"https://fake-oss.invalid/{key}?method={method}"


@override_settings(ALIYUN_OSS_BUCKET="test-file-bucket", HIKING_OSS_ENV="dev")
class HikingFileTests(APITestCase):
    def setUp(self):
        self.user = get_user_model().objects.create_user(username="hiking-owner")
        self.client.force_authenticate(self.user)
        self.activity_id = str(uuid4())
        self.client_file_uuid = str(uuid4())
        self.bucket = FakeBucket()
        bucket_mock = patch("hiking_records.storage.bucket_for_upload", return_value=self.bucket)
        bucket_mock.start()
        self.addCleanup(bucket_mock.stop)

    def request_data(self, data=PHOTO, purpose="activity_photo", mime_type="image/jpeg"):
        return {
            "activity_id": self.activity_id, "client_file_uuid": self.client_file_uuid,
            "purpose": purpose, "mime_type": mime_type,
            "content_md5": base64.b64encode(md5(data).digest()).decode("ascii"),
            **({"width": 8, "height": 6} if purpose == "activity_photo" else {}),
            "size_bytes": len(data), "sha256": sha256(data).hexdigest(),
        }

    def start(self, data=None):
        return self.client.post(BASE + "uploads/", data or self.request_data(), format="json")

    def complete(self, upload_id):
        return self.client.post(f"{BASE}uploads/{upload_id}/complete/", {}, format="json")

    def test_direct_photo_and_track_without_oss_or_task(self):
        for purpose, mime, raw in [("activity_photo", "image/jpeg", PHOTO),
                                   ("activity_track", "application/gzip", gzip.compress(b"{}"))]:
            self.client_file_uuid = str(uuid4())
            request = self.request_data(raw, purpose, mime)
            grant = self.start(request).json()["data"]
            self.assertEqual(grant["headers"]["x-oss-forbid-overwrite"], "true")
            self.assertEqual(grant["headers"]["x-oss-object-acl"], "private")
            self.assertEqual(grant["headers"]["Content-MD5"], request["content_md5"])
            self.assertEqual(grant["headers"]["Content-Length"], str(len(raw)))
            retry = self.start(request).json()["data"]
            self.assertIs(grant["is_new"], True)
            self.assertIs(retry["is_new"], False)
            self.assertEqual(retry["upload_id"], grant["upload_id"])
            self.assertEqual(retry["url"], grant["url"])
            with self.captureOnCommitCallbacks(execute=True) as callbacks:
                reply = self.complete(grant["upload_id"])
            self.assertFalse(callbacks)
            self.assertEqual(reply.status_code, 200)
            self.assertEqual(reply.json()["data"]["state"], "ready")
            self.assertEqual(self.complete(grant["upload_id"]).json(), reply.json())
            self.assertNotIn("url", self.start(request).json()["data"])
        self.assertEqual(ManagedFile.objects.count(), 2)
        self.assertFalse(ManagedFile.objects.filter(is_public=True).exists())

    def test_invalid_metadata_cannot_obtain_grant(self):
        for field in ("content_md5", "width", "height", "sha256"):
            data = self.request_data()
            data.pop(field)
            self.assertEqual(self.start(data).status_code, 400)
        self.assertEqual(self.start({**self.request_data(), "size_bytes": 49 * 1024**2}).status_code, 201)

    def test_access_requires_owner_and_matching_activity(self):
        grant = self.start().json()["data"]
        self.client.force_authenticate(get_user_model().objects.create_user(username="other"))
        self.assertEqual(self.complete(grant["upload_id"]).status_code, 404)
        self.assertEqual(self.start().status_code, 404)
        self.client.force_authenticate(self.user)
        self.assertEqual(self.start({**self.request_data(), "activity_id": str(uuid4())}).status_code, 409)
        self.assertFalse(ManagedFile.objects.exists())

    def test_private_transfer_does_not_log_signed_url(self):
        with self.assertLogs(level="INFO") as captured:
            response = self.start()
        data = response.json()["data"]
        logs = "\n".join(captured.output)
        self.assertNotIn(data["url"], logs)
        self.assertNotIn(self.request_data()["sha256"], logs)

    def test_conflicts_do_not_change_manifest(self):
        self.assertEqual(self.start().status_code, 201)
        result = self.start({**self.request_data(), "sha256": "0" * 64})
        self.assertEqual(result.status_code, 409)
        self.assertEqual(result.json()["msg"], "UPLOAD_IDEMPOTENCY_CONFLICT")
        self.assertEqual(HikingUploadSession.objects.get().sha256, self.request_data()["sha256"])
