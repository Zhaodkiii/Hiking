from hashlib import sha256
from unittest.mock import patch
from uuid import uuid4

from django.contrib.auth import get_user_model
from django.test import override_settings
from rest_framework.test import APITestCase

from file_manager.models import ManagedFile

from .models import HikingActivity, HikingUploadSession

BASE = "/api/v1/hiking/"
START = "2026-12-10T00:00:00Z"
END = "2026-12-10T00:01:00Z"


def ready_photo(owner, activity_id):
    """Use a verified file row to exercise revision authorization independently of OSS."""
    activity = HikingActivity.objects.get(uuid=activity_id)
    file_id = uuid4()
    key = f"hiking/dev/private/activities/{activity.uuid}/photos/{file_id}/original.jpg"
    sha = sha256(b"example activity photo").hexdigest()
    managed_file = ManagedFile.objects.create(
        user=owner, file_uuid=file_id, original_name="original.jpg",
        mime_type="image/jpeg", object_key=key, file_size=22, is_public=False,
    )
    return HikingUploadSession.objects.create(
        owner=owner, activity=activity, client_file_uuid=uuid4(), file_uuid=file_id,
        purpose=HikingUploadSession.Purpose.PHOTO, mime_type="image/jpeg",
        size_bytes=22, sha256=sha, bucket="activity-http-test",
        final_key=key, file=managed_file,
    )


@override_settings(ALIYUN_OSS_BUCKET="activity-http-test", HIKING_OSS_ENV="dev")
class HikingActivityHTTPTests(APITestCase):
    def setUp(self):
        self.owner = get_user_model().objects.create_user(username="activity-http-owner")
        self.other = get_user_model().objects.create_user(username="activity-http-other")
        self.client.force_authenticate(self.owner)
        self.activity_id = uuid4()
        self.activity_url = f"{BASE}activities/{self.activity_id}/"

    def write(self, method, url, data, key=None):
        return getattr(self.client, method)(url, data, format="json", HTTP_IDEMPOTENCY_KEY=key or str(uuid4()))

    def shell(self, url=None):
        return self.write("put", url or self.activity_url, {"started_at": START, "activity_type": "hiking"})

    def revision_payload(self, snapshot_id=None, base_revision=0, **overrides):
        return {
            "snapshot_id": str(snapshot_id or uuid4()),
            "base_revision": base_revision,
            "status": "finished",
            "started_at": START,
            "ended_at": END,
            "active_s": 60,
            "elapsed_s": 60,
            "distance_m": 0,
            "stats_algorithm_version": "1",
            **overrides,
        }

    def register(self, payload, *, url=None, waypoints=(), attachments=()):
        endpoint = (url or self.activity_url) + f"snapshots/{payload['snapshot_id']}/"
        return self.client.put(endpoint, {
            "revision": payload, "waypoints": waypoints, "attachments": attachments,
        }, format="json")

    def ready_file(self, activity_id=None):
        return ready_photo(self.owner, activity_id or self.activity_id)

    def test_atomic_client_snapshot_without_separate_shell(self):
        payload = self.revision_payload(distance_m=42)
        url = self.activity_url + f"snapshots/{payload['snapshot_id']}/"
        body = {"shell": {"started_at": START, "activity_type": "hiking"},
                "revision": payload, "waypoints": [], "attachments": []}
        first = self.client.put(url, body, format="json")
        self.assertEqual(first.status_code, 201, first.data)
        self.assertEqual(self.client.put(url, body, format="json").json(), first.json())
        self.assertEqual(self.client.get(self.activity_url).json()["data"]["distance_m"], 42)

    def test_track_endpoints_are_client_supplied(self):
        self.assertEqual(self.shell().status_code, 201)
        upload = self.ready_file()
        upload.purpose = HikingUploadSession.Purpose.TRACK
        upload.mime_type = "application/gzip"
        upload.save()
        pair = [[117.0, 31.0], [117.5, 31.5]]
        payload = self.revision_payload(track_file_id=str(upload.file_uuid), track_endpoints=pair)
        with patch("hiking_records.storage.bucket_for_upload", side_effect=AssertionError("OSS read")):
            self.assertEqual(self.register(payload).status_code, 201)
            self.assertEqual(self.client.get(self.activity_url).json()["data"]["track_endpoints"], pair)

    def test_destination_in_activity_commit(self):
        from hiking_routes.models import Destination
        place = Destination.objects.create(name="合肥市包河区", region_code="340111", status="published")
        self.assertEqual(self.shell().status_code, 201)
        data = self.revision_payload(destination_assignment="manual")
        self.assertEqual(self.register(data).status_code, 400)
        data["destination_id"] = str(place.uuid)
        self.assertEqual(self.register(data).status_code, 201)
        detail = self.client.get(self.activity_url).json()["data"]
        self.assertEqual(detail["destination_id"], str(place.uuid))
        self.assertEqual(detail["destination_name"], place.name)
        self.assertEqual(detail["destination_assignment"], "manual")

    def test_destination_change_is_private_versioned_and_idempotent(self):
        from hiking_routes.models import Destination

        visible = Destination.objects.create(name="武功山", region_code="3603", status=Destination.Status.PUBLISHED)
        hidden = Destination.objects.create(name="草稿", region_code="3603")
        self.assertEqual(self.shell().status_code, 201)
        self.assertEqual(self.register(self.revision_payload()).status_code, 201)
        url = self.activity_url + "destination/"
        payload = {"base_revision": 1, "assignment": "manual", "destination_id": str(visible.uuid)}
        self.assertEqual(self.write("patch", url, {**payload, "destination_id": str(hidden.uuid)}).status_code, 404)
        key = str(uuid4())
        reply = self.write("patch", url, payload, key=key)
        self.assertEqual(reply.status_code, 200, reply.data)
        self.assertEqual(reply.data["data"]["server_revision"], 2)
        self.assertEqual(reply.data["data"]["destination_id"], str(visible.uuid))
        self.assertEqual(self.write("patch", url, payload, key=key).data, reply.data)
        self.assertEqual(self.write("patch", url, payload).status_code, 409)
        old = self.client.get(self.activity_url + "revisions/1/").data["data"]
        self.assertIsNone(old["destination_id"])
        self.client.force_authenticate(self.other)
        self.assertEqual(self.write("patch", url, {**payload, "base_revision": 2}).status_code, 404)
        self.client.force_authenticate(self.owner)
        self.assertEqual(self.write("patch", url, {
            "base_revision": 2, "assignment": "skipped", "destination_id": None,
        }).data["data"]["destination_assignment"], "skipped")

    def test_shell_revision_receipt_and_owner_authorization(self):
        created = self.shell()
        self.assertEqual(created.status_code, 201, created.data)
        self.assertEqual(created.json()["data"]["server_revision"], 0)
        self.assertEqual(created["Cache-Control"], "private, no-store")
        self.assertEqual(self.client.get(BASE + "activities/").json()["data"]["items"], [])

        payload = self.revision_payload()
        first = self.register(payload)
        self.assertEqual(first.status_code, 201, first.data)
        receipt = first.json()["data"]
        self.assertEqual(receipt["server_revision"], 1)
        self.assertEqual(len(receipt["manifest_hash"]), 64)
        self.assertEqual(self.register(payload).json()["data"], receipt)
        self.assertEqual(self.register({**payload, "distance_m": 1}).status_code, 409)
        self.assertEqual(self.register(self.revision_payload()).status_code, 409)
        latest = self.client.get(self.activity_url).json()["data"]
        self.assertEqual(latest["server_revision"], 1)
        archived = self.client.get(self.activity_url + "revisions/1/")
        self.assertEqual(archived.status_code, 200, archived.data)
        self.assertEqual(archived["Cache-Control"], "private, no-store")
        self.assertEqual(archived.json()["data"], latest)
        self.assertEqual(self.client.get(self.activity_url + "revisions/2/").status_code, 404)

        self.client.force_authenticate(self.other)
        self.assertEqual(self.client.get(self.activity_url).status_code, 404)
        self.assertEqual(self.client.get(self.activity_url + "revisions/1/").status_code, 404)
        self.assertEqual(self.register(self.revision_payload()).status_code, 404)
        self.assertEqual(self.client.get(BASE + "changes/").json()["data"]["changes"], [])

    def test_single_marker_photo_can_grow_and_shrink_across_snapshots(self):
        self.assertEqual(self.shell().status_code, 201)
        marker = str(uuid4())
        point = {"waypoint_id": marker, "category": "junction", "geometry_kind": "point",
                 "name": "Fork", "lon": 114.0, "lat": 27.0, "location_source": "recorded"}
        ids = [marker] + [str(uuid4()) for _ in range(9)]
        photos = [{"attachment_id": uid, "file_id": str(self.ready_file().file_uuid),
                   "role": "waypoint_photo", "waypoint_id": marker, "sort_order": i}
                  for i, uid in enumerate(ids)]
        del photos[0]["sort_order"]

        def save(base, inventory, changes):
            return self.register(self.revision_payload(base_revision=base, waypoint_ids=[marker],
                                 attachment_ids=inventory), waypoints=[] if base else [point], attachments=changes)

        self.assertEqual(save(0, ids[:1], photos[:1]).status_code, 201)
        self.assertEqual(save(1, ids[:9], photos[1:9]).status_code, 201)
        self.assertEqual(save(2, ids, photos[9:]).status_code, 422)
        data = self.client.get(self.activity_url).json()["data"]
        self.assertEqual([a["sort_order"] for a in data["attachments"]], list(range(9)))
        self.assertEqual({a["waypoint_id"] for a in data["attachments"]}, {marker})
        self.assertEqual(save(2, ids[:1], []).status_code, 201)
        self.assertEqual(self.client.get(self.activity_url).json()["data"]["attachment_ids"], [marker])

    def test_snapshot_inventory_controls_attachments_and_revision_file_links(self):
        self.assertEqual(self.shell().status_code, 201)
        selected = self.ready_file()
        review_photo = self.ready_file()
        unselected = self.ready_file()
        waypoint_id, attachment_id, review_photo_id = (str(uuid4()) for _ in range(3))
        first_snapshot = str(uuid4())
        waypoint = {
            "waypoint_id": waypoint_id, "category": "junction", "geometry_kind": "point",
            "name": "North junction", "lon": 114.0, "lat": 27.0, "location_source": "recorded",
        }
        attachment = {
            "attachment_id": attachment_id, "file_id": str(selected.file_uuid),
            "role": "waypoint_photo", "waypoint_id": waypoint_id,
        }
        self.assertEqual(
            self.register(self.revision_payload(waypoint_ids=[waypoint_id], attachment_ids=[attachment_id])).status_code,
            422,
        )
        review_attachment = {
            "attachment_id": review_photo_id, "file_id": str(review_photo.file_uuid), "role": "review_photo",
        }
        review = {
            "rating": 4, "notes": "以岔口路牌为准",
            "photo_attachment_ids": [review_photo_id], "cover_attachment_id": review_photo_id,
        }
        first = self.register(self.revision_payload(
            first_snapshot, waypoint_ids=[waypoint_id], attachment_ids=[attachment_id, review_photo_id],
            review=review,
        ), waypoints=[waypoint], attachments=[attachment, review_attachment])
        self.assertEqual(first.status_code, 201, first.data)
        first_detail = self.client.get(self.activity_url).json()["data"]
        self.assertEqual(first_detail["waypoints"][0]["object_revision"], 1)
        self.assertEqual(first_detail["waypoint_ids"], [waypoint_id])
        self.assertEqual(first_detail["attachment_ids"], [attachment_id, review_photo_id])
        self.assertEqual(first_detail["review"]["notes"], review["notes"])

        with patch("hiking_records.views.sign_get", return_value="https://oss.example.invalid/private"):
            for upload, status in ((selected, 200), (unselected, 404)):
                response = self.client.post(BASE + "file-links/", {
                    "activity_id": str(self.activity_id), "file_ids": [str(upload.file_uuid)], "server_revision": 1,
                }, format="json")
                self.assertEqual(response.status_code, status, response.data)

        second_snapshot = str(uuid4())
        # Removing a marker keeps its photo only when it is explicitly reassigned.
        self.assertEqual(self.register(self.revision_payload(
            second_snapshot, 1, attachment_ids=[attachment_id, review_photo_id], review=review,
        )).status_code, 422)
        album_photo = {**attachment, "role": "activity_photo", "waypoint_id": None, "object_revision": 1}
        edited = self.revision_payload(
            second_snapshot, 1, attachment_ids=[attachment_id, review_photo_id],
            review={**review, "rating": 2, "notes": "改走另一条支路"},
        )
        stale = self.register(edited, attachments=[{**album_photo, "object_revision": 0}])
        self.assertEqual(stale.status_code, 409)
        self.assertEqual(self.client.get(self.activity_url).json()["data"], first_detail)
        second = self.register(edited, attachments=[album_photo])
        self.assertEqual(second.status_code, 201, second.data)
        detail = self.client.get(self.activity_url).json()["data"]
        self.assertEqual(detail["waypoint_ids"], [])
        self.assertEqual(detail["attachments"][0]["role"], "activity_photo")
        self.assertEqual(detail["attachments"][0]["object_revision"], 2)
        self.assertEqual(detail["review"]["rating"], 2)

        third_snapshot = str(uuid4())
        third = self.register(self.revision_payload(third_snapshot, 2))
        self.assertEqual(third.status_code, 201, third.data)
        latest = self.client.get(self.activity_url).json()["data"]
        self.assertEqual(latest["attachment_ids"], [])
        self.assertEqual(latest["file_ids"], [])

        archived = self.client.get(self.activity_url + "revisions/1/")
        self.assertEqual(archived.status_code, 200, archived.data)
        self.assertEqual(archived.json()["data"], first_detail)
        old_file_ids = [str(selected.file_uuid), str(review_photo.file_uuid)]
        self.assertCountEqual(archived.json()["data"]["file_ids"], old_file_ids)
        with patch("hiking_records.views.sign_get", return_value="https://oss.example.invalid/private"):
            links = {"activity_id": str(self.activity_id), "file_ids": old_file_ids}
            historical = self.client.post(BASE + "file-links/", {**links, "server_revision": 1}, format="json")
            self.assertEqual(historical.status_code, 200, historical.data)
            self.assertEqual([item["file_id"] for item in historical.json()["data"]["files"]], old_file_ids)
            current = self.client.post(BASE + "file-links/", {**links, "server_revision": 3}, format="json")
            self.assertEqual(current.status_code, 404, current.data)

    def test_file_links_require_revision_and_reject_mixed_inventory_before_signing(self):
        self.assertEqual(self.shell().status_code, 201)
        visible, unreferenced = self.ready_file(), self.ready_file()
        attachment_id = str(uuid4())
        result = self.register(self.revision_payload(attachment_ids=[attachment_id]), attachments=[{
            "attachment_id": attachment_id, "file_id": str(visible.file_uuid), "role": "activity_photo",
        }])
        self.assertEqual(result.status_code, 201, result.data)
        body = {"activity_id": str(self.activity_id), "file_ids": [str(visible.file_uuid)]}
        with patch("hiking_records.views.sign_get", return_value="https://oss.example.invalid/private") as sign:
            self.assertEqual(self.client.post(BASE + "file-links/", body, format="json").status_code, 400)
            body.update(server_revision=1)
            body["file_ids"].append(str(unreferenced.file_uuid))
            self.assertEqual(self.client.post(BASE + "file-links/", body, format="json").status_code, 404)
            sign.assert_not_called()

    def test_fixed_watermark_and_incremental_tombstone(self):
        second_id = uuid4()
        second_url = f"{BASE}activities/{second_id}/"
        for url in (self.activity_url, second_url):
            self.assertEqual(self.shell(url).status_code, 201)
            self.assertEqual(self.register(self.revision_payload(), url=url).status_code, 201)
        first_page = self.client.get(BASE + "activities/", {"limit": 1}).json()["data"]
        self.assertEqual(len(first_page["items"]), 1)
        self.assertIsNotNone(first_page["next_page_token"])

        # Delete the activity the recovering client has yet to encounter on page two.
        first_id = first_page["items"][0]["activity_id"]
        pending_id = str(second_id) if first_id == str(self.activity_id) else str(self.activity_id)
        pending_url = f"{BASE}activities/{pending_id}/"
        key = str(uuid4())
        remove = self.write("delete", pending_url, {"base_revision": 1}, key)
        self.assertEqual(remove.status_code, 200, remove.data)
        self.assertIsNotNone(remove.json()["data"]["deleted_at"])
        replay = self.write("delete", pending_url, {"base_revision": 1}, key)
        self.assertEqual(replay.json()["data"], remove.json()["data"])
        self.assertEqual(self.client.get(pending_url).status_code, 404)
        self.assertEqual(self.client.get(pending_url + "revisions/1/").status_code, 404)
        self.assertIn(self.shell(pending_url).status_code, (404, 409))

        second_page = self.client.get(BASE + "activities/", {
            "snapshot_cursor": first_page["snapshot_cursor"],
            "page_token": first_page["next_page_token"], "limit": 1,
        })
        self.assertEqual(second_page.status_code, 200, second_page.data)
        historical_page = second_page.json()["data"]
        self.assertEqual(historical_page["snapshot_cursor"], first_page["snapshot_cursor"])
        self.assertEqual([(item["activity_id"], item["server_revision"]) for item in historical_page["items"]],
                         [(pending_id, 1)])
        self.assertIsNone(historical_page["next_page_token"])
        incremental = self.client.get(BASE + "changes/", {"cursor": first_page["snapshot_cursor"]}).json()["data"]
        self.assertEqual([(change["activity_id"], change["kind"]) for change in incremental["changes"]],
                         [(pending_id, "delete")])
        self.assertFalse(incremental["has_more"])
        self.assertGreater(incremental["next_cursor"], first_page["snapshot_cursor"])

    def test_rejects_nonfinite_metrics_and_requires_idempotency_key(self):
        self.assertEqual(self.shell().status_code, 201)
        for invalid in ("NaN", "-Infinity", "Infinity", True):
            self.assertEqual(self.register(self.revision_payload(distance_m=invalid)).status_code, 400)
        self.assertEqual(self.client.delete(self.activity_url, {"base_revision": 0}, format="json").status_code, 400)
        self.assertEqual(self.client.get(BASE + "activities/", {"page_token": "token-without-cursor"}).status_code, 400)
