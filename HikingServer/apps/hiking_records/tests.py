import base64
import gzip
import json
from hashlib import md5, sha256
from io import BytesIO
from types import SimpleNamespace
from unittest.mock import patch
from uuid import uuid4

import oss2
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
    def __init__(self):
        self.objects = {}
        self.copy_count = 0

    def get_object_acl(self, key):
        if key not in self.objects:
            raise AssertionError("unexpected ACL probe on absent key")
        return SimpleNamespace(acl="private")

    def sign_url(self, method, key, expires, **kwargs):
        return f"https://fake-oss.invalid/{key}?method={method}"

    def add(self, key, data, mime_type):
        self.objects[key] = (data, mime_type)

    def head_object(self, key):
        if key not in self.objects:
            raise oss2.exceptions.NotFound(404, {}, b"", {})
        data, mime = self.objects[key]
        return SimpleNamespace(content_length=len(data), etag=sha256(data).hexdigest(), content_type=mime)

    def get_object(self, key, headers=None, process=None, params=None):
        if process is not None:
            assert process == "image/info"
            if key not in self.objects:
                raise oss2.exceptions.NotFound(404, {}, b"", {})
            data = self.objects[key][0]
            try:
                with Image.open(BytesIO(data)) as image:
                    fields = {"FileSize": len(data), "ImageWidth": image.width, "ImageHeight": image.height,
                              "Format": image.format}
            except OSError:
                raise oss2.exceptions.ServerError(400, {}, b"", {"Code": "InvalidImage"}) from None
            source = BytesIO(json.dumps({k: {"value": str(v)} for k, v in fields.items()}).encode())
            source.content_type = "application/json"
            source.headers = {}
            source.etag = "info-etag"
            return source
        head = self.head_object(key)
        if headers and head.etag != headers["If-Match"]:
            raise oss2.exceptions.PreconditionFailed(412, {}, b"", {})
        source = BytesIO(self.objects[key][0])
        source.content_length = head.content_length
        source.content_type = head.content_type
        source.etag = head.etag
        return source

    def copy_object(self, bucket_name, source, target, headers):
        if headers["x-oss-copy-source-if-match"] != self.head_object(source).etag:
            raise oss2.exceptions.PreconditionFailed(412, {}, b"", {})
        if target in self.objects:
            raise oss2.exceptions.ServerError(409, {}, b"", {"Code": "FileAlreadyExists"})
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
        self.enterContext(patch("hiking_records.storage.worker_bucket", return_value=self.bucket))
        bucket_mock = patch("hiking_records.storage.bucket_for_upload", return_value=self.bucket)
        bucket_mock.start()
        self.addCleanup(bucket_mock.stop)

    def request_data(self, data=PHOTO, purpose="activity_photo", mime_type="image/jpeg"):
        return {
            "activity_id": self.activity_id, "client_file_uuid": self.client_file_uuid,
            "purpose": purpose, "mime_type": mime_type,
            **({"content_md5": PHOTO_MD5} if purpose == "activity_photo" else {}),
            "size_bytes": len(data), "sha256": sha256(data).hexdigest(),
        }

    def start(self, data=None):
        return self.client.post(BASE + "uploads/", data or self.request_data(), format="json")

    def complete(self, upload_id):
        from .tasks import verify_activity_file
        url = f"{BASE}uploads/{upload_id}/"
        response = self.client.post(url + "complete/", {}, format="json")
        if response.status_code != 202:
            return response
        self.assertEqual(response.json()["data"]["state"], "verifying")
        verify_activity_file(HikingUploadSession.objects.get(uuid=upload_id).pk)
        return self.client.get(url)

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
        self.assertEqual(data["headers"], {"Content-Type": "image/jpeg", "x-oss-object-acl": "private",
                                           "Content-MD5": PHOTO_MD5,
                                           "x-oss-forbid-overwrite": "true", "Content-Length": str(len(PHOTO))})
        self.assertEqual(response["Cache-Control"], "private, no-store")
        upload = HikingUploadSession.objects.get()
        self.assertIn(upload.final_key, data["url"])
        self.assertEqual(
            upload.final_key, f"hiking/dev/private/activities/{self.activity_id}/photos/{upload.file_uuid}/original.jpg"
        )
        self.assertEqual(self.links([data["file_id"]]).status_code, 404)
        not_uploaded = self.complete(data["upload_id"])
        self.assertEqual(not_uploaded.status_code, 200)
        self.assertEqual(not_uploaded.json()["data"]["state"], "pending")
        retry = self.start().json()["data"]
        self.assertFalse(retry["is_new"])
        self.assertEqual(retry["upload_id"], data["upload_id"])
        self.assertEqual(retry["file_id"], data["file_id"])
        self.bucket.add(upload.final_key, PHOTO, upload.mime_type)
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
        self.assertEqual(self.bucket.copy_count, 0)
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
        track = gzip.compress(json.dumps({
            "schema_version": 1, "activity_id": self.activity_id, "revision": 1, "source": "phone_gps",
            "segments": [],
        }).encode())
        manifest = self.request_data(track, purpose="activity_track", mime_type="application/gzip")
        response = self.start(manifest).json()["data"]
        upload = HikingUploadSession.objects.get()
        self.bucket.add(upload.final_key, track[:-1] + bytes([track[-1] ^ 1]), upload.mime_type)
        failure = self.complete(response["upload_id"])
        self.assertEqual(failure.status_code, 422)
        self.assertEqual(ManagedFile.objects.count(), 0)
        self.assertEqual(self.bucket.copy_count, 0)
        upload.refresh_from_db()
        self.assertIsNone(upload.verification_token)
        damaged = upload.final_key
        retry = self.start(manifest).json()["data"]
        self.assertEqual(response["file_id"], retry["file_id"])
        upload.refresh_from_db()
        self.assertNotEqual(upload.final_key, damaged)
        self.bucket.add(upload.final_key, track, upload.mime_type)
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
        self.bucket.add(upload.final_key, PHOTO, upload.mime_type)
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

    def test_hk31_metadata_timeout_recovers_single_attachment(self):
        session = self.start().json()["data"]
        row = HikingUploadSession.objects.get()
        self.bucket.add(row.final_key, PHOTO, row.mime_type)
        with patch.object(self.bucket, "get_object", side_effect=oss2.exceptions.RequestError(TimeoutError())):
            self.assertEqual(self.complete(session["upload_id"]).json()["data"]["state"], "verifying")
        from django.utils import timezone
        HikingUploadSession.objects.update(verification_due=timezone.now())
        self.assertEqual(self.bucket.objects[row.final_key][0], PHOTO)
        self.assertIn(row.final_key, self.bucket.objects)
        self.assertFalse(ManagedFile.objects.exists())
        self.assertEqual(self.start().json()["data"]["upload_id"], session["upload_id"])
        for _ in range(2):
            self.assertEqual(self.complete(session["upload_id"]).json()["data"]["file_id"], session["file_id"])
        self.commit_photo(session["file_id"])
        self.assertEqual(self.links([session["file_id"]]).status_code, 200)
        self.assertEqual(self.bucket.copy_count, 0)
        self.assertEqual(self.bucket.objects, {row.final_key: (PHOTO, row.mime_type)})
        self.assertEqual(ManagedFile.objects.count(), 1)
        self.assertEqual(HikingUploadSession.objects.count(), 1)
        self.assertEqual(row.activity.revisions.get().revision_files.count(), 1)

    def test_private_confirmation_verifies_only_metadata_once(self):
        for invalid in ("", "aaa", "a" * 24, "!" * 24):
            self.assertEqual(self.start({**self.request_data(), "content_md5": invalid}).status_code, 400)
        session = self.start().json()["data"]
        row = HikingUploadSession.objects.get()
        self.bucket.add(row.final_key, PHOTO, row.mime_type)
        with patch.object(self.bucket, "get_object", wraps=self.bucket.get_object) as read, \
                patch.object(self.bucket, "head_object") as head, patch.object(self.bucket, "delete_object") as delete:
            for _ in range(2):
                self.assertEqual(self.complete(session["upload_id"]).status_code, 200)
            read.assert_called_once_with(row.final_key, process="image/info", params={})
            head.assert_not_called()
            delete.assert_not_called()
        self.assertEqual(ManagedFile.objects.count(), 1)
        self.assertEqual(self.bucket.copy_count, 0)
        self.assertFalse(hasattr(row, "photo_asset"))

    def test_hk31_corrupt_original_reference_cannot_sign(self):
        session = self.start().json()["data"]
        row = HikingUploadSession.objects.get()
        self.bucket.add(row.final_key, PHOTO, row.mime_type)
        self.assertEqual(self.complete(session["upload_id"]).status_code, 200)
        self.commit_photo(session["file_id"])
        with patch.object(self.bucket, "sign_url", wraps=self.bucket.sign_url) as sign:
            self.assertEqual(self.links([session["file_id"]]).status_code, 200)
            self.assertEqual(sign.call_args.kwargs["params"]["response-cache-control"], "private, no-store")
        row.final_key = row.final_key.replace(self.activity_id, str(uuid4()))
        row.save(update_fields=["final_key"])
        with patch.object(self.bucket, "sign_url") as sign:
            reply = self.links([session["file_id"]])
            self.assertEqual(reply.status_code, 404)
            self.assertNotIn(b"https://", reply.content)
            sign.assert_not_called()
