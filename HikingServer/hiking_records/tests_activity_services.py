from datetime import datetime, timedelta, timezone
from uuid import uuid4

from django.contrib.auth import get_user_model
from django.test import TestCase

from common.exceptions import APIError
from file_manager.models import ManagedFile
from . import activity_services
from .models import HikingActivity, HikingActivityRevision, HikingUploadSession


class ActivityRevisionRulesTests(TestCase):
    def setUp(self):
        self.owner = get_user_model().objects.create_user(username="revision-activity-owner")
        self.activity_id = uuid4()
        self.started_at = datetime(2026, 12, 10, 0, 0, tzinfo=timezone.utc)
        activity_services.put_activity(
            self.owner, self.activity_id, {"started_at": self.started_at, "activity_type": "hiking"}, "new",
        )
        self.activity = HikingActivity.objects.get(uuid=self.activity_id)
        self.snapshot = uuid4()

    def ready_upload(self, purpose, mime_type, metadata):
        file = ManagedFile.objects.create(user=self.owner, original_name="source", storage_type="hiking_oss")
        return HikingUploadSession.objects.create(
            activity=self.activity, owner=self.owner, client_file_uuid=uuid4(), purpose=purpose,
            file=file, file_uuid=file.file_uuid, mime_type=mime_type, size_bytes=100, sha256="f" * 64,
            bucket="fixture-oss", staging_key=f"uploads/{file.file_uuid}", final_key=f"private/{file.file_uuid}",
            processed_metadata=metadata,
        )

    def payload(self, **overrides):
        return {
            "snapshot_id": self.snapshot, "base_revision": 0, "status": "finished",
            "started_at": self.started_at, "ended_at": self.started_at + timedelta(seconds=20),
            "active_s": 20, "elapsed_s": 20, "distance_m": 40, "stats_algorithm_version": "ios-1",
            **overrides,
        }

    def test_route_segment_uses_verified_length(self):
        track = self.ready_upload("activity_track", "application/gzip", {"segment_lengths_m": {"main": 40.0}})
        waypoint_id = uuid4()
        waypoint = {
            "snapshot_id": self.snapshot, "object_revision": 0, "category": "hazard", "geometry_kind": "track_segment",
            "location_source": "manual", "lon": 114.0, "lat": 27.0, "segment_id": "main",
            "name": "Rocky stretch", "start_offset_m": 5.0, "end_offset_m": 60.0,
        }
        activity_services.put_waypoint(self.owner, self.activity_id, waypoint_id, waypoint, "waypoint-create")
        payload = self.payload(track_file_id=track.file_uuid, waypoint_ids=[waypoint_id])
        with self.assertRaises(APIError) as result:
            activity_services.commit_revision(self.owner, self.activity_id, payload, "reject-long")
        self.assertEqual(result.exception.msg, "INVALID_WAYPOINT_SEGMENT")
        self.assertFalse(HikingActivityRevision.objects.exists())

        activity_services.put_waypoint(
            self.owner, self.activity_id, waypoint_id, {**waypoint, "object_revision": 1, "end_offset_m": 20}, "waypoint-edit",
        )
        response = activity_services.commit_revision(self.owner, self.activity_id, payload, "accept")
        self.assertEqual(response["server_revision"], 1)
        detail = activity_services.get_activity(self.owner, self.activity_id)
        self.assertEqual(detail["waypoints"][0]["end_offset_m"], 20)

    def test_verified_photo_dimensions_freeze_into_revision(self):
        photo = self.ready_upload("activity_photo", "image/png", {"width": 24, "height": 12})
        attachment_id = uuid4()
        activity_services.put_attachment(self.owner, self.activity_id, attachment_id, {
            "snapshot_id": self.snapshot, "file_id": photo.file_uuid, "role": "activity_photo", "sort_order": 0,
        }, "attachment-create")
        activity_services.commit_revision(
            self.owner, self.activity_id, self.payload(attachment_ids=[attachment_id]), "attach",
        )
        photo.processed_metadata = {"width": 99, "height": 99}
        photo.save(update_fields=["processed_metadata"])
        self.assertEqual(
            activity_services.get_activity(self.owner, self.activity_id)["attachments"][0]["processed_metadata"],
            {"width": 24, "height": 12},
        )
