import base64
from unittest.mock import patch
from uuid import uuid4

from django.test import TestCase
from map_chat import test_sharing

from .models import HikingActivity


class LiveTests(TestCase):
    setUp = test_sharing.SharingTests.setUp
    call = test_sharing.SharingTests.call
    start = test_sharing.SharingTests.start

    def open(self):
        lease = self.start()
        sid = lease["session_id"]
        self.call(
            "put",
            self.path + sid + "/",
            **test_sharing.SharingTests.exact(),
            generation=lease["generation"],
            seq="1",
        )
        self.activity = uuid4()
        self.read = f"/api/v1/hiking/live/{sid}/"
        self.write = f"/api/v1/hiking/activities/{self.activity}/live/"
        self.blob = {"size": 14, "sha": "a" * 64, "md5": base64.b64encode(b"x" * 16).decode()}
        self.payload = {"session": sid, "track": self.blob, "markers": self.blob}
        self.sid = sid

    def publish(self):
        grant = self.client.post(self.write, self.payload, format="json")
        self.assertEqual(grant.status_code, 200, grant.content)
        data = grant.json()["data"]
        self.assertEqual(set(data["grants"]), {"track", "markers"}.intersection(self.payload))
        body = dict(
            self.payload,
            receipt=data["receipt"],
            summary={
                "status": "paused",
                "distance": 204,
                "ascent": 2,
                "seconds": 125,
                "route": "",
                "count": 0,
                "photos": [],
            },
        )
        result = self.client.post(self.write, body, format="json")
        self.assertEqual(result.status_code, 200, result.content)
        self.assertFalse(self.client.post(self.write, self.payload, format="json").json()["data"]["grants"])

    @patch("hiking_records.live.bucket_for_upload")
    def test_combined_track(self, bucket):
        bucket.return_value.sign_url.return_value = "https://oss.example/file"
        self.open()
        del self.payload["markers"]
        self.publish()
        self.client.force_authenticate(self.b)
        data = self.client.get(self.read).json()["data"]
        self.assertIn("track", data)
        self.assertNotIn("markers", data)

    @patch("hiking_records.live.bucket_for_upload")
    def test_public_lease_and_revocation(self, bucket):
        bucket.return_value.sign_url.return_value = "https://oss.example/file"
        self.open()
        self.publish()
        self.client.force_authenticate(self.b)
        data = self.client.get(self.read).json()["data"]
        self.assertEqual(data["summary"]["status"], "paused")
        self.assertEqual(data["track"]["sha"], self.blob["sha"])
        self.assertEqual(self.client.get(self.read + f"photos/{uuid4()}/").status_code, 404)
        self.assertEqual(self.client.post(self.write, self.payload, format="json").status_code, 403)
        self.client.force_authenticate(self.a)
        self.client.delete(self.write)
        self.client.force_authenticate(self.b)
        self.assertFalse(self.client.get(self.read).json()["data"]["available"])

    @patch("hiking_records.live.bucket_for_upload")
    def test_expired_or_stopped_avatar(self, bucket):
        bucket.return_value.sign_url.return_value = "https://oss.example/file"
        self.open()
        self.publish()
        self.call("delete", self.path + self.sid + "/")
        self.client.force_authenticate(self.b)
        self.assertFalse(self.client.get(self.read).json()["data"]["available"])

    @patch("common.oss_direct.worker_bucket")
    @patch("hiking_records.live.bucket_for_upload")
    def test_reuse_and_lock(self, bucket, worker):
        bucket.return_value.sign_url.return_value = "https://oss.example/file"
        self.open()
        self.publish()
        result = self.client.post(
            "/api/v1/hiking/uploads/",
            {
                "activity_id": str(self.activity),
                "client_file_uuid": str(self.activity),
                "purpose": "activity_track",
                "mime_type": "application/gzip",
                "sha256": self.blob["sha"],
                "content_md5": self.blob["md5"],
                "size_bytes": 14,
            },
            format="json",
        )
        self.assertEqual(result.status_code, 201, result.content)
        self.assertEqual(result.json()["data"]["state"], "ready")
        worker.return_value.copy_object.assert_called_once()
        self.assertEqual(self.client.post(self.write, self.payload, format="json").status_code, 409)
        self.assertEqual(HikingActivity.objects.get(uuid=self.activity).uploads.count(), 1)

    @patch("hiking_records.live.bucket_for_upload")
    def test_read_requires_current_visible_author(self, bucket):
        from django.utils.timezone import now
        from map_chat.models import Author

        bucket.return_value.sign_url.return_value = "https://oss.example/file"
        self.open()
        self.publish()
        self.client.force_authenticate(self.b)
        Author.objects.filter(room=self.room, user=self.a).update(disabled_at=now())
        self.assertFalse(self.client.get(self.read).json()["data"]["available"])

    @patch("hiking_records.live.bucket_for_upload")
    def test_unsigned_receipt_does_not_publish(self, bucket):
        bucket.return_value.sign_url.return_value = "https://oss.example/file"
        self.open()
        grant = self.client.post(self.write, self.payload, format="json").json()["data"]
        self.assertNotIn("x-oss-forbid-overwrite", grant["grants"]["track"]["headers"])
        self.assertEqual(grant["grants"]["track"]["headers"]["x-oss-object-acl"], "private")
        result = self.client.post(self.write, dict(self.payload, receipt="invalid"), format="json")
        self.assertEqual(result.status_code, 400)
        self.client.force_authenticate(self.b)
        self.assertFalse(self.client.get(self.read).json()["data"]["available"])

    @patch("hiking_records.tasks.worker_bucket")
    def test_cleanup_never_removes_active_or_final_objects(self, worker):
        from datetime import timedelta

        from django.utils.timezone import now

        from .tasks import clean_archived_live_files

        old = now() - timedelta(hours=1)
        active = HikingActivity.objects.create(owner=self.a, uuid=uuid4(), live_at=old)
        done = HikingActivity.objects.create(owner=self.a, uuid=uuid4(), live_at=old, sync_revision=1)
        clean_archived_live_files()
        calls = worker.return_value.delete_object.call_args_list
        self.assertEqual(len(calls), 2)
        self.assertTrue(all(f"/{done.uuid}/live/" in call.args[0] for call in calls))
        active.refresh_from_db()
        self.assertEqual(active.live_at, old)
