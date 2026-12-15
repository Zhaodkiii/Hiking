from hashlib import sha256
import gzip
from io import BytesIO
import json
from types import SimpleNamespace
from unittest.mock import patch
from uuid import uuid4

import oss2
from PIL import Image
from django.contrib.auth import get_user_model
from django.test import override_settings
from rest_framework.test import APITestCase

from file_manager.models import ManagedFile
from .models import HikingUploadSession


BASE = "/api/v1/hiking/"
def _jpeg_fixture():
    buffer = BytesIO()
    Image.new("RGB", (8, 6), "green").save(buffer, format="JPEG")
    return buffer.getvalue()


PHOTO = _jpeg_fixture()


class FakeBucket:
    def __init__(self):
        self.objects = {}
        self.copy_count = 0

    def sign_url(self, method, key, expires, **kwargs):
        return f"https://fake-oss.invalid/{key}?method={method}"

    def add(self, key, data, mime_type):
        self.objects[key] = (data, mime_type)

    def head_object(self, key):
        if key not in self.objects:
            raise oss2.exceptions.NotFound(404, {}, b"", {})
        data, mime = self.objects[key]
        return SimpleNamespace(content_length=len(data), etag=sha256(data).hexdigest(), content_type=mime)

    def get_object(self, key, headers):
        if self.head_object(key).etag != headers["If-Match"]:
            raise oss2.exceptions.PreconditionFailed(412, {}, b"", {})
        return BytesIO(self.objects[key][0])

    def copy_object(self, bucket_name, source, target, headers):
        if headers["x-oss-copy-source-if-match"] != self.head_object(source).etag:
            raise oss2.exceptions.PreconditionFailed(412, {}, b"", {})
        if target in self.objects:
            raise oss2.exceptions.Conflict(409, {}, b"", {})
        self.objects[target] = self.objects[source]
        self.copy_count += 1

    def delete_object(self, key):
        self.objects.pop(key, None)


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
            "size_bytes": len(data), "sha256": sha256(data).hexdigest(),
        }

    def start(self, data=None):
        return self.client.post(BASE + "uploads/", data or self.request_data(), format="json")

    def complete(self, upload_id):
        return self.client.post(f"{BASE}uploads/{upload_id}/complete/", {}, format="json")

    def links(self, file_ids):
        return self.client.post(
            BASE + "file-links/", {"activity_id": self.activity_id, "file_ids": file_ids, "server_revision": 1}, format="json"
        )

    def commit_photo(self, file_id):
        url = f"{BASE}activities/{self.activity_id}/"
        shell = {"started_at": "2026-12-10T00:00:00Z", "activity_type": "hiking"}
        reply = self.client.put(url, shell, format="json", HTTP_IDEMPOTENCY_KEY=str(uuid4()))
        self.assertEqual(reply.status_code, 201, reply.data)
        snapshot, attachment = str(uuid4()), str(uuid4())
        reply = self.client.put(url + f"pending-snapshots/{snapshot}/", {
            "revision": {
                "snapshot_id": snapshot, "base_revision": 0, "started_at": shell["started_at"],
                "status": "finished", "ended_at": "2026-12-10T00:01:00Z", "active_s": 60,
                "elapsed_s": 60, "distance_m": 0, "stats_algorithm_version": "1",
                "attachment_ids": [attachment],
            },
            "waypoints": [],
            "attachments": [{"attachment_id": attachment, "role": "activity_photo", "file_id": file_id}],
        }, format="json")
        self.assertEqual(reply.status_code, 201, reply.data)

    def test_retry_keeps_upload_and_object_identity(self):
        response = self.start()
        self.assertEqual(response.status_code, 201)
        data = response.json()["data"]
        self.assertTrue(data["is_new"])
        self.assertEqual(data["headers"], {"Content-Type": "image/jpeg", "x-oss-object-acl": "private"})
        self.assertEqual(response["Cache-Control"], "private, no-store")
        upload = HikingUploadSession.objects.get()
        self.assertIn(f"hiking/dev/uploads/{self.user.pk}/{upload.uuid}/", upload.staging_key)
        self.assertEqual(
            upload.final_key, f"hiking/dev/private/activities/{self.activity_id}/photos/{upload.file_uuid}/original.jpg"
        )
        self.assertEqual(self.links([data["file_id"]]).status_code, 404)
        not_uploaded = self.complete(data["upload_id"])
        self.assertEqual(not_uploaded.status_code, 409)
        self.assertEqual(not_uploaded.json()["msg"], "OBJECT_NOT_UPLOADED")
        retry = self.start().json()["data"]
        self.assertFalse(retry["is_new"])
        self.assertEqual(retry["upload_id"], data["upload_id"])
        self.assertEqual(retry["file_id"], data["file_id"])
        self.bucket.add(upload.staging_key, PHOTO, upload.mime_type)
        self.assertEqual(self.complete(data["upload_id"]).status_code, 200)
        finished = self.complete(data["upload_id"]).json()["data"]
        self.assertEqual(finished["state"], "ready")
        self.assertEqual(finished["file_id"], data["file_id"])
        self.assertNotIn("url", self.start().json()["data"])
        self.assertEqual(self.links([finished["file_id"]]).status_code, 404)
        self.commit_photo(finished["file_id"])
        links = self.links([finished["file_id"]]).json()["data"]["files"]
        self.assertTrue(links[0]["url"].endswith(f"/{upload.final_key}?method=GET"))
        self.assertEqual(links[0]["sha256"], sha256(PHOTO).hexdigest())
        self.assertEqual(self.bucket.objects, {upload.final_key: (PHOTO, "image/jpeg")})
        self.assertEqual(self.bucket.copy_count, 1)
        self.assertEqual(ManagedFile.objects.count(), 1)
        self.assertEqual(HikingUploadSession.objects.count(), 1)
        self.assertEqual(self.client.get("/api/v1/files/").json()["data"], [])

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

    def test_bad_digest_blocks_attachment(self):
        response = self.start().json()["data"]
        upload = HikingUploadSession.objects.get()
        self.bucket.add(upload.staging_key, PHOTO[:-1] + b"x", upload.mime_type)
        failure = self.complete(response["upload_id"])
        self.assertEqual(failure.status_code, 422)
        self.assertEqual(ManagedFile.objects.count(), 0)
        self.assertEqual(self.bucket.copy_count, 0)
        upload.refresh_from_db()
        self.assertIsNone(upload.verification_token)
        self.bucket.add(upload.staging_key, PHOTO, upload.mime_type)
        self.assertEqual(self.complete(response["upload_id"]).status_code, 200)

    def test_already_promoted_track_is_recovered_without_copy(self):
        data = gzip.compress(json.dumps({
            "schema_version": 1, "activity_id": self.activity_id, "revision": 1, "source": "phone_gps",
            "segments": [],
        }).encode())
        request = self.request_data(data, purpose="activity_track", mime_type="application/gzip")
        self.assertEqual(self.start(request).status_code, 201)
        upload = HikingUploadSession.objects.get()
        self.assertTrue(upload.final_key.endswith(f"/snapshots/{self.client_file_uuid}/track.json.gz"))
        self.bucket.add(upload.final_key, data, upload.mime_type)
        self.assertEqual(self.complete(upload.uuid).status_code, 200)
        self.assertEqual(self.bucket.copy_count, 0)

    def test_access_requires_owner_and_matching_activity(self):
        response = self.start().json()["data"]
        upload = HikingUploadSession.objects.get()
        self.bucket.add(upload.staging_key, PHOTO, upload.mime_type)
        self.assertEqual(self.complete(upload.uuid).status_code, 200)
        self.assertEqual(self.client.get(f"{BASE}activities/{self.activity_id}/files/").status_code, 404)

        self.commit_photo(response["file_id"])
        self.assertEqual(self.links([response["file_id"]]).status_code, 200)
        other = get_user_model().objects.create_user(username="hiking-other")
        self.client.force_authenticate(other)
        self.assertEqual(self.start().status_code, 404)
        self.assertEqual(self.complete(upload.uuid).status_code, 404)
        self.assertEqual(self.client.post(f"{BASE}uploads/{upload.uuid}/renew/").status_code, 404)
        self.assertEqual(self.links([response["file_id"]]).status_code, 404)
        self.assertEqual(self.client.get(f"{BASE}activities/{self.activity_id}/files/").status_code, 404)
