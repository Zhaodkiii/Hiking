from datetime import timedelta
from hashlib import sha256
from io import BytesIO
from unittest.mock import patch
from uuid import uuid4

import oss2
from django.contrib.auth import get_user_model
from django.test import override_settings
from django.utils import timezone
from rest_framework.test import APITestCase

from file_manager.models import ManagedFile

from . import photo_assets
from .models import (
    HikingActivity,
    HikingActivityRevision,
    HikingUploadSession,
    PendingActivitySnapshot,
)
from .pending_snapshots import process
from .photo_assets import render_photo
from .tasks import recover_pending_snapshots
from .tests import PHOTO, PHOTO_MD5, FakeBucket

BASE = "/api/v1/hiking/"


@override_settings(HIKING_OSS_ENV="dev", ALIYUN_OSS_BUCKET="test-file-bucket")
class PendingSnapshotTests(APITestCase):
    def setUp(self):
        self.owner = get_user_model().objects.create_user(username="s-owner")
        self.other = get_user_model().objects.create_user(username="s-other")
        self.client.force_authenticate(self.owner)
        self.activity_id = uuid4()
        self.root = BASE + f"activities/{self.activity_id}/"
        self.start = "2026-12-15T01:00:00Z"
        self.snapshot_id = str(uuid4())
        self.client_id = str(uuid4())
        self.marker = str(uuid4())
        self.attachment = str(uuid4())
        self.bucket = FakeBucket()
        self.enterContext(patch("hiking_records.storage.bucket_for_upload", return_value=self.bucket))
        self.enterContext(patch("hiking_records.storage.worker_bucket", return_value=self.bucket))
        self.assertEqual(self.client.put(self.root, {
            "started_at": self.start, "activity_type": "hiking",
        }, format="json", HTTP_IDEMPOTENCY_KEY="shell").status_code, 201)
        self.source = HikingActivity.objects.get(uuid=self.activity_id)
        managed = ManagedFile.objects.create(user=self.owner, original_name="track", storage_type="hiking_oss")
        self.track = HikingUploadSession.objects.create(
            activity=self.source, owner=self.owner, client_file_uuid=uuid4(), purpose="activity_track",
            file=managed, file_uuid=managed.file_uuid, mime_type="application/gzip", size_bytes=100,
            sha256="b" * 64, bucket="test-file-bucket", final_key="private/track",
        )

    @property
    def url(self):
        return self.root + f"pending-snapshots/{self.snapshot_id}/"

    def payload(self):
        return {
            "revision": {
                "snapshot_id": self.snapshot_id, "status": "finished", "base_revision": 0,
                "started_at": self.start, "ended_at": "2026-12-15T01:01:00Z",
                "active_s": 60, "elapsed_s": 60, "distance_m": 20, "stats_algorithm_version": "v1",
                "waypoint_ids": [self.marker], "attachment_ids": [self.attachment],
                "track_file_id": str(self.track.file_uuid),
            },
            "track": {"file_id": str(self.track.file_uuid)},
            "waypoints": [{"waypoint_id": self.marker, "object_revision": 0,
                           "geometry_kind": "point", "category": "scenic", "lat": 27, "lon": 114,
                           "name": "Lookout", "location_source": "recorded"}],
            "attachments": [{"attachment_id": self.attachment, "client_file_uuid": self.client_id,
                             "mime_type": "image/jpeg", "size_bytes": len(PHOTO), "sha256": sha256(PHOTO).hexdigest(),
                             "role": "waypoint_photo", "waypoint_id": self.marker, "object_revision": 0}],
        }

    def sign(self):
        photo = self.payload()["attachments"][0]
        self.assertEqual(self.client.post(BASE + "uploads/", {
            **photo, "activity_id": str(self.activity_id), "purpose": "activity_photo", "content_md5": PHOTO_MD5,
        }, format="json").status_code, 201)
        return HikingUploadSession.objects.get(client_file_uuid=self.client_id)

    def register(self, expected=201):
        response = self.client.put(self.url, self.payload(), format="json")
        self.assertEqual(response.status_code, expected, response.content)
        return response.json()["data"]

    def test_unconfirmed_upload_audit_preserves_offline_files_and_excludes_active_sessions(self):
        from .tasks import audit_stale_uploads

        upload = self.sign()
        self.bucket.add(upload.final_key, PHOTO, upload.mime_type)
        self.assertEqual(audit_stale_uploads(), 0)
        row = HikingUploadSession.objects.filter(pk=upload.pk)
        row.update(created_at=timezone.now() - timedelta(days=2),
                   verification_expires_at=timezone.now() + timedelta(minutes=1))
        self.assertEqual(audit_stale_uploads(), 0)
        row.update(verification_expires_at=None)
        self.assertEqual(audit_stale_uploads(), 1)
        self.register()
        self.assertEqual(audit_stale_uploads(), 0)
        self.assertIn(upload.final_key, self.bucket.objects)

    def test_offline_registration_then_worker_detects_put_and_commits_once(self):
        receipt = self.register()
        self.assertEqual(receipt["state"], "pending")
        self.assertEqual(receipt["missing"], [self.client_id])
        self.assertEqual(receipt["track_file_id"], str(self.track.file_uuid))
        self.assertEqual(receipt["track_sha256"], self.track.sha256)
        self.assertEqual(receipt["photo_hashes"], {self.attachment: sha256(PHOTO).hexdigest()})
        self.assertEqual(self.register(200), receipt)
        self.assertEqual(self.client.get(BASE + "changes/").json()["data"]["changes"], [])
        row = PendingActivitySnapshot.objects.get()
        process(row.pk)
        self.assertEqual(self.bucket.objects, {})
        self.assertEqual(HikingUploadSession.objects.count(), 1)
        self.assertFalse(HikingActivityRevision.objects.exists())
        upload = self.sign()
        self.bucket.add(upload.final_key, PHOTO, "image/jpeg")
        PendingActivitySnapshot.objects.update(next_at=timezone.now())
        process(row.pk)
        process(row.pk)
        result = self.client.get(self.url).json()["data"]
        self.assertEqual(result["state"], "ready", result)
        self.assertEqual(result["server_revision"], 1)
        self.assertEqual(result["photo_file_ids"], {self.attachment: str(upload.file_uuid)})
        self.assertEqual(result["ready_count"], 1)
        self.assertEqual(len(result["manifest_hash"]), 64)
        self.assertEqual(self.register(200), result)
        self.assertEqual(HikingActivityRevision.objects.count(), 1)
        self.assertEqual(self.bucket.copy_count, 0)
        detail = self.client.get(self.root).json()["data"]
        self.assertEqual(detail["waypoints"][0]["object_revision"], 1)
        self.assertEqual(detail["attachments"][0]["file_id"], str(upload.file_uuid))
        self.assertEqual(len(self.client.get(BASE + "changes/").json()["data"]["changes"]), 1)

    def confirm(self, upload):
        from .tasks import verify_activity_file
        response = self.client.post(BASE + f"uploads/{upload.uuid}/complete/")
        self.assertEqual(response.status_code, 202)
        verify_activity_file(upload.pk)
        return self.client.get(BASE + f"uploads/{upload.uuid}/")

    def test_already_confirmed_media_and_inherited_attachments(self):
        upload = self.sign()
        self.bucket.add(upload.final_key, PHOTO, "image/jpeg")
        self.assertEqual(self.confirm(upload).status_code, 200)
        data = self.payload()
        data["attachments"] = [{"attachment_id": self.attachment, "file_id": str(upload.file_uuid),
                                "waypoint_id": self.marker, "role": "waypoint_photo", "object_revision": 0}]
        response = self.client.put(self.url, data, format="json")
        self.assertEqual(response.status_code, 201, response.content)
        self.assertEqual(response.json()["data"]["state"], "ready")
        self.assertEqual(response.json()["data"]["photo_hashes"][self.attachment], upload.sha256)
        self.snapshot_id = str(uuid4())
        change = self.payload()
        change["revision"]["base_revision"] = 1
        change["waypoints"][0].update(object_revision=1, name="New lookout")
        change["attachments"] = []
        result = self.client.put(self.url, change, format="json")
        self.assertEqual(result.status_code, 201, result.content)
        self.assertEqual(result.json()["data"]["server_revision"], 2)
        detail = self.client.get(self.root).json()["data"]
        self.assertEqual(detail["waypoints"][0]["object_revision"], 2)
        self.assertEqual(detail["attachments"][0]["object_revision"], 1)

    def test_retired_revision_and_item_endpoints_are_unavailable(self):
        self.register()
        for method, suffix in (
            ("post", "revisions/"),
            ("get", f"revisions/by-snapshot/{self.snapshot_id}/"),
            ("put", f"waypoints/{self.marker}/"),
            ("delete", f"waypoints/{self.marker}/"),
            ("put", f"attachments/{self.attachment}/"),
            ("delete", f"attachments/{self.attachment}/"),
        ):
            with self.subTest(method=method, suffix=suffix):
                response = getattr(self.client, method)(self.root + suffix, format="json")
                self.assertEqual(response.status_code, 404)
        self.assertEqual(PendingActivitySnapshot.objects.get().state, "pending")
        self.assertFalse(HikingActivityRevision.objects.exists())

    def test_wrong_account_mismatch_and_tampered_upload_cannot_publish(self):
        upload = self.sign()
        wrong = self.payload()
        wrong["attachments"][0]["sha256"] = "a" * 64
        self.assertEqual(self.client.put(self.url, wrong, format="json").status_code, 422)
        self.register()
        changed = self.payload()
        changed["revision"]["distance_m"] = 1000
        self.assertEqual(self.client.put(self.url, changed, format="json").status_code, 409)
        self.client.force_authenticate(self.other)
        self.assertEqual(self.client.get(self.url).status_code, 404)
        self.assertEqual(self.client.put(self.url, self.payload(), format="json").status_code, 404)
        self.bucket.add(upload.final_key, b"tamper", "image/jpeg")
        process(PendingActivitySnapshot.objects.get().pk)
        self.assertEqual(PendingActivitySnapshot.objects.get().state, "blocked")
        self.assertFalse(HikingActivityRevision.objects.exists())

    def test_damaged_original_can_be_replaced_only_by_verified_original(self):
        upload = self.sign()
        self.register()
        row = PendingActivitySnapshot.objects.get()
        self.bucket.add(upload.final_key, b"tamper", upload.mime_type)
        process(row.pk)
        row.refresh_from_db()
        self.assertEqual((row.state, row.error_code), ("blocked", "FILE_VERIFICATION_FAILED"))
        changed = self.payload()["attachments"][0]
        changed["sha256"] = "f" * 64
        self.assertEqual(self.client.post(BASE + "uploads/", {
            **changed, "activity_id": str(self.activity_id), "purpose": "activity_photo", "content_md5": PHOTO_MD5,
        }, format="json").status_code, 409)
        self.assertEqual(self.client.post(BASE + f"uploads/{upload.uuid}/renew/").status_code, 200)
        upload.refresh_from_db()
        self.bucket.add(upload.final_key, PHOTO, upload.mime_type)
        with self.captureOnCommitCallbacks(execute=True), patch("hiking_records.tasks.process_pending_snapshot.apply_async"):
            response = self.confirm(upload)
        self.assertEqual(response.status_code, 200)
        row.refresh_from_db()
        self.assertEqual((row.state, row.error_code), ("pending", ""))
        process(row.pk)
        self.assertEqual(self.client.get(self.url).json()["data"]["state"], "ready")
        self.assertEqual(HikingActivityRevision.objects.count(), 1)
        self.assertEqual(self.bucket.copy_count, 0)

    def test_renewed_repair_recovers_when_phone_disappears_after_put(self):
        upload = self.sign()
        self.register()
        row = PendingActivitySnapshot.objects.get()
        self.bucket.add(upload.final_key, b"bad", upload.mime_type)
        process(row.pk)
        row.refresh_from_db()
        self.assertEqual(row.state, "blocked")
        result = self.client.post(BASE + f"uploads/{upload.uuid}/renew/")
        self.assertEqual(result.status_code, 200)
        row.refresh_from_db()
        self.assertEqual(row.state, "pending")
        self.assertGreater(row.next_at, timezone.now())
        rejected = upload.final_key
        upload.refresh_from_db()
        self.assertNotEqual(rejected, upload.final_key)
        self.bucket.add(upload.final_key, PHOTO, upload.mime_type)
        PendingActivitySnapshot.objects.update(next_at=timezone.now())
        process(row.pk)
        self.assertEqual(self.client.get(self.url).json()["data"]["state"], "ready")
        self.assertEqual(HikingActivityRevision.objects.count(), 1)

    def test_photo_position_requires_pair_and_verified_track_segment(self):
        self.track.processed_metadata = {"segment_lengths_m": {"main": 17.443}}
        self.track.save(update_fields=["processed_metadata"])
        data = self.payload()
        for segment, offset, code in (
            ("main", None, 400), (None, 2, 400), ("main", -1, 400),
            ("unknown", 0, 422), ("main", 17444, 422),
        ):
            with self.subTest(segment=segment, offset=offset):
                data["attachments"][0].update(role="activity_photo", waypoint_id=None,
                                               segment_id=segment, offset_mm=offset)
                self.assertEqual(self.client.put(self.url, data, format="json").status_code, code)
        self.assertFalse(PendingActivitySnapshot.objects.exists())
        data["attachments"][0]["offset_mm"] = 17443
        self.assertEqual(self.client.put(self.url, data, format="json").status_code, 201)
        upload = self.sign()
        self.bucket.add(upload.final_key, PHOTO, upload.mime_type)
        process(PendingActivitySnapshot.objects.get().pk)
        detail = self.client.get(self.root).json()["data"]["attachments"][0]
        self.assertEqual((detail["segment_id"], detail["offset_mm"]), ("main", 17443))

    def test_active_verification_does_not_issue_a_second_put(self):
        upload = self.sign()
        upload.verification_expires_at = timezone.now() + timedelta(minutes=1)
        upload.verification_token = uuid4()
        upload.save()
        url = BASE + f"uploads/{upload.uuid}/"
        for response, status in ((self.client.post(url + "complete/"), 202), (self.client.get(url), 200),
                                 (self.client.post(url + "renew/"), 200)):
            self.assertEqual(response.status_code, status)
            data = response.json()["data"]
            self.assertEqual(data["state"], "verifying")
            self.assertGreater(data["retry_after_s"], 0)
            self.assertNotIn("url", data)
        self.assertEqual(self.bucket.copy_count, 0)

    def test_thousand_attachment_paging_and_hard_limit(self):
        data = self.payload()
        items = data["attachments"] = [dict(data["attachments"][0], attachment_id=str(uuid4()),
                                            client_file_uuid=str(uuid4())) for _ in range(1000)]
        data["revision"]["attachment_ids"] = [item["attachment_id"] for item in items]
        data["waypoints"] = [*data["waypoints"], *[
            dict(data["waypoints"][0], waypoint_id=str(uuid4())) for _ in range(999)
        ]]
        data["revision"]["waypoint_ids"] = [item["waypoint_id"] for item in data["waypoints"]]
        response = self.client.put(self.url, data, format="json")
        self.assertEqual(response.status_code, 201, response.content[:200])
        result = response.json()["data"]
        self.assertEqual(result["total_count"], 1000)
        missing = list(result["missing"])
        while result["next_offset"] is not None:
            result = self.client.get(self.url, {"offset": result["next_offset"], "limit": 100}).json()["data"]
            missing.extend(result["missing"])
        self.assertEqual(missing, [item["client_file_uuid"] for item in items])
        extra = dict(items[-1], attachment_id=str(uuid4()), client_file_uuid=str(uuid4()))
        items.append(extra)
        data["revision"]["attachment_ids"].append(extra["attachment_id"])
        self.assertEqual(self.client.put(self.url, data, format="json").status_code, 400)
        self.assertEqual(PendingActivitySnapshot.objects.get().total_count, 1000)

    def test_media_resume_skips_saved_variants_and_prevents_overwrite(self):
        upload = self.sign()
        self.bucket.add(upload.final_key, PHOTO, upload.mime_type)
        self.assertEqual(self.confirm(upload).status_code, 200)
        upload.refresh_from_db()
        photo_assets.schedule_photo(upload)
        asset = upload.photo_asset

        def read_stored(key):
            return BytesIO(self.bucket.objects[key][0])

        def store(key, data, headers):
            self.assertEqual(headers["x-oss-forbid-overwrite"], "true")
            self.assertEqual(headers["x-oss-object-acl"], "private")
            if key.endswith("/thumb.jpg"):
                raise oss2.exceptions.ServerError(503, {}, b"", {"Code": "ServiceUnavailable"})
            self.bucket.add(key, data, "image/jpeg")

        with patch.object(self.bucket, "get_object", side_effect=read_stored), \
                patch.object(self.bucket, "put_object", create=True, side_effect=store):
            render_photo(asset.pk)
        asset.refresh_from_db()
        self.assertEqual(asset.state, "retry_wait")
        self.assertTrue(asset.display)
        self.assertIsNone(asset.thumbnail)
        asset.next_at = timezone.now()
        asset.save()

        def collision(key, data, headers):
            self.assertTrue(key.endswith("/thumb.jpg"))
            self.bucket.add(key, data, "image/jpeg")
            raise oss2.exceptions.ServerError(409, {}, b"", {"Code": "FileAlreadyExists"})

        with patch.object(self.bucket, "get_object", side_effect=read_stored), \
                patch.object(self.bucket, "put_object", create=True, side_effect=collision), \
                patch.object(photo_assets, "_jpeg", wraps=photo_assets._jpeg) as jpeg:
            render_photo(asset.pk)
            self.assertEqual(jpeg.call_count, 1)
            self.assertEqual(jpeg.call_args.args[1], (450, 450))
        asset.refresh_from_db()
        self.assertEqual(asset.state, "ready")
        self.assertTrue(asset.thumbnail)
        # Both checkpoints persisted, but a prior worker died before the ready update.
        asset.state, asset.next_at, asset.token = "processing", timezone.now(), uuid4()
        asset.save()
        with patch.object(self.bucket, "get_object") as read, patch.object(photo_assets, "_jpeg") as jpeg:
            render_photo(asset.pk)
            read.assert_not_called()
            jpeg.assert_not_called()
        asset.refresh_from_db()
        self.assertEqual(asset.state, "ready")

    def test_collision_different_content_is_never_accepted(self):
        upload = self.sign()
        self.bucket.add(upload.final_key, PHOTO, upload.mime_type)
        self.assertEqual(self.confirm(upload).status_code, 200)
        upload.refresh_from_db()
        photo_assets.schedule_photo(upload)
        asset = upload.photo_asset
        conflict = oss2.exceptions.ServerError(409, {}, b"", {"Code": "ObjectAlreadyExists"})
        with patch.object(self.bucket, "get_object_acl", return_value=self.bucket.get_object_acl(upload.final_key)), \
                patch.object(self.bucket, "get_object", side_effect=[BytesIO(PHOTO), BytesIO(b"wrong")]), \
                patch.object(self.bucket, "put_object", create=True, side_effect=conflict) as put:
            render_photo(asset.pk)
            self.assertEqual(put.call_count, 1)
        asset.refresh_from_db()
        self.assertEqual((asset.state, asset.error_code), ("blocked", "ROUTE_SOURCE_FILE_MISMATCH"))
        self.assertIsNone(asset.display)
        self.assertIsNone(asset.thumbnail)

    def test_expired_lease_recovered_and_old_snapshot_superseded(self):
        self.register()
        row = PendingActivitySnapshot.objects.get()
        PendingActivitySnapshot.objects.update(token=uuid4(), next_at=timezone.now() + timedelta(minutes=1))
        with patch("hiking_records.tasks.process_pending_snapshot.delay") as dispatch:
            recover_pending_snapshots()
            dispatch.assert_not_called()
            PendingActivitySnapshot.objects.update(next_at=timezone.now())
            recover_pending_snapshots()
            dispatch.assert_called_once_with(row.pk)
        self.snapshot_id = str(uuid4())
        self.register()
        process(row.pk)
        row.refresh_from_db()
        self.assertEqual(row.state, "conflict")
        self.assertFalse(HikingActivityRevision.objects.exists())

    def test_delete_stops_waiting_snapshot(self):
        self.register()
        result = self.client.delete(self.root, {"base_revision": 0}, format="json", HTTP_IDEMPOTENCY_KEY="remove")
        self.assertEqual(result.status_code, 200, result.content)
        row = PendingActivitySnapshot.objects.get()
        self.assertEqual(row.state, "conflict")
        process(row.pk)
        self.assertEqual(self.client.get(self.url).status_code, 404)
        self.assertFalse(HikingActivityRevision.objects.filter(kind="upsert").exists())

    def test_oss_put_without_phone_receipt_completes_the_accepted_route(self):
        import gzip
        import json

        from hiking_routes.models import Destination, Route, RoutePublicationJob
        from hiking_routes.publication_jobs import process_job
        from hiking_routes.snapshot_publication import confirmation_hash

        class MediaBucket(FakeBucket):
            def put_object(self, key, data, headers):
                self.add(key, data, headers["Content-Type"])

        oss = MediaBucket()
        self.enterContext(patch("hiking_records.storage.bucket_for_upload", return_value=oss))
        self.enterContext(patch("hiking_routes.publication_files.worker_bucket", return_value=oss))
        self.enterContext(patch("hiking_records.storage.worker_bucket", return_value=oss))
        track = gzip.compress(json.dumps({"segments": [{"id": "main", "points": [
            {"lat": 27, "lon": 114}, {"lat": 27, "lon": 114.005},
        ]}]}).encode())
        self.track.size_bytes = len(track)
        self.track.sha256 = sha256(track).hexdigest()
        self.track.save(update_fields=["size_bytes", "sha256"])
        oss.add(self.track.final_key, track, self.track.mime_type)
        self.register()
        snapshot = PendingActivitySnapshot.objects.get()
        destination = Destination.objects.create(name="山路", region_code="CN-JX-PX", status="published", revision=1)
        body = {
            "activity_id": str(self.activity_id), "snapshot_id": self.snapshot_id, "scope_schema": 1,
            "destination_id": str(destination.uuid), "destination_revision": 1, "title": "徒步线路",
            "description": "", "difficulty": "moderate", "route_type": "loop", "coverage": "complete",
            "trim_start_m": 0, "trim_end_m": 0,
        }
        body["scope_hash"] = confirmation_hash(body, snapshot.manifest, {
            "waypoints": [{"id": self.marker, "name": "Lookout", "lat": 27, "lon": 114}],
            "photos": [{"id": self.attachment, "waypoint_id": self.marker}],
        })
        response = self.client.post(BASE + "route-publications/", body, format="json", HTTP_IDEMPOTENCY_KEY="post")
        self.assertEqual(response.status_code, 202, response.content)
        job = RoutePublicationJob.objects.get()
        process_job(job.pk)
        job.refresh_from_db()
        self.assertEqual(job.state, "waiting_source")
        self.assertFalse(Route.objects.exists())
        upload = self.sign()
        oss.add(upload.final_key, PHOTO, upload.mime_type)
        with patch.object(oss, "get_object", wraps=oss.get_object) as read:
            with self.captureOnCommitCallbacks(execute=True):
                process(snapshot.pk)
            read.assert_called_once_with(upload.final_key, process="image/info", params={})
            self.assertFalse(hasattr(upload, "photo_asset"))
        process_job(job.pk)
        job.refresh_from_db()
        self.assertEqual(job.state, "waiting_media")
        upload.refresh_from_db()
        render_photo(upload.photo_asset.pk)
        job.refresh_from_db()
        self.assertLessEqual(job.next_at, timezone.now())
        process_job(job.pk)
        job.refresh_from_db()
        self.assertEqual(job.state, "published", job.error_code)
        self.assertEqual(Route.objects.count(), 1)
        self.assertEqual(len(job.preview.published_version.public_waypoints[0]["photos"]), 1)
        self.assertEqual(HikingActivityRevision.objects.count(), 1)
