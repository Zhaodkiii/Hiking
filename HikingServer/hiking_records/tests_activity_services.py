from datetime import UTC, datetime, timedelta
from uuid import uuid4

from django.contrib.auth import get_user_model
from django.test import TestCase

from common.exceptions import APIError
from file_manager.models import ManagedFile

from . import activity_services, pending_snapshots
from .models import HikingActivity, HikingActivityRevision, HikingUploadSession


class ActivityRevisionRulesTests(TestCase):
    def setUp(self):
        self.owner = get_user_model().objects.create_user(username="revision-activity-owner")
        self.activity_id = uuid4()
        self.started_at = datetime(2026, 12, 10, 0, 0, tzinfo=UTC)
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

    def register(self, revision, *, waypoints=(), attachments=()):
        request = pending_snapshots.PendingRequest(data={
            "revision": revision, "waypoints": list(waypoints), "attachments": list(attachments),
        })
        request.is_valid(raise_exception=True)
        snapshot, created = pending_snapshots.register(
            self.owner, self.activity_id, self.snapshot, request.validated_data,
        )
        self.assertTrue(created)
        self.assertEqual(snapshot.state, "ready")
        return snapshot.revision

    def test_route_segment_uses_verified_length(self):
        track = self.ready_upload("activity_track", "application/gzip", {"segment_lengths_m": {"main": 40.0}})
        waypoint_id = uuid4()
        waypoint = {
            "waypoint_id": waypoint_id, "object_revision": 0, "category": "hazard", "geometry_kind": "track_segment",
            "location_source": "manual", "lon": 114.0, "lat": 27.0, "segment_id": "main",
            "name": "Rocky stretch", "start_offset_m": 5.0, "end_offset_m": 60.0,
        }
        payload = self.payload(track_file_id=track.file_uuid, waypoint_ids=[waypoint_id])
        with self.assertRaises(APIError) as result:
            self.register(payload, waypoints=[waypoint])
        self.assertEqual(result.exception.msg, "INVALID_WAYPOINT_SEGMENT")
        self.assertFalse(HikingActivityRevision.objects.exists())

        self.assertFalse(self.activity.pending_snapshots.exists())
        revision = self.register(payload, waypoints=[{**waypoint, "end_offset_m": 20}])
        self.assertEqual(revision.revision, 1)
        detail = activity_services.get_activity(self.owner, self.activity_id)
        self.assertEqual(detail["waypoints"][0]["end_offset_m"], 20)

    def test_verified_photo_dimensions_freeze_into_revision(self):
        photo = self.ready_upload("activity_photo", "image/png", {"width": 24, "height": 12})
        attachment_id = uuid4()
        self.register(self.payload(attachment_ids=[attachment_id]), attachments=[{
            "attachment_id": attachment_id, "file_id": photo.file_uuid, "role": "activity_photo", "sort_order": 0,
        }])
        photo.processed_metadata = {"width": 99, "height": 99}
        photo.save(update_fields=["processed_metadata"])
        self.assertEqual(
            activity_services.get_activity(self.owner, self.activity_id)["attachments"][0]["processed_metadata"],
            {"width": 24, "height": 12},
        )
