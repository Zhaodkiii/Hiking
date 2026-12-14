import gzip
import hashlib
import json
from io import BytesIO
from unittest.mock import patch
from uuid import uuid4

from django.contrib.auth import get_user_model
from django.test import override_settings
from django.utils import timezone
from PIL import Image
from rest_framework.test import APIClient, APITestCase

from common.exceptions import APIError
from file_manager.models import ManagedFile
from hiking_records.models import HikingActivity, HikingActivityRevision, HikingRevisionFile, HikingUploadSession

from .models import Destination, Route, UserRoutePreview

BASE = "/api/v1/hiking/"


class ObjectStorage:
    def __init__(self):
        self.objects = {}
        self.fail_path = None

    def get_object(self, key):
        return BytesIO(self.objects[key])

    def put_object(self, key, content, *, headers):
        assert headers["x-oss-object-acl"] == "private"
        assert headers["x-oss-forbid-overwrite"] == "true"
        if self.fail_path and key.endswith(self.fail_path):
            raise APIError("OSS_UNAVAILABLE", status_code=503)
        if key in self.objects:
            assert self.objects[key] == content
        self.objects[key] = content

    def delete_object(self, key):
        del self.objects[key]

    def sign_url(self, method, key, ttl, **kwargs):
        assert method in ("GET", "PUT") and ttl > 0
        return f"https://test-oss.invalid/{key}"

    def bytes_at(self, descriptor):
        return self.objects[descriptor["url"].split("https://test-oss.invalid/")[1]]


@override_settings(ALIYUN_OSS_BUCKET="s4-test", HIKING_OSS_ENV="test")
class UserRoutePublicationTests(APITestCase):
    def setUp(self):
        users = get_user_model()
        self.author = users.objects.create_user("s4-author")
        self.reader = users.objects.create_user("s4-reader")
        self.client.force_authenticate(self.author)
        self.other = APIClient()
        self.other.force_authenticate(self.reader)
        self.anonymous = APIClient()
        self.destination = Destination.objects.create(
            name="武功山北线", region_code="CN-JX-PX", status=Destination.Status.PUBLISHED, revision=1,
        )
        self.storage = ObjectStorage()
        for target in ("hiking_routes.publication_files.bucket_for_upload", "hiking_records.storage.bucket_for_upload"):
            self.enterContext(patch(target, return_value=self.storage))

    def data(self, reply, expected=200):
        self.assertEqual(reply.status_code, expected, reply.content)
        return reply.json()["data"]

    def preview(self, client=None, **source):
        if not source:
            source = {"gpx": '<gpx version="1.1"><rte><rtept lon="114" lat="27"/><rtept lon="114.005" lat="27"/></rte></gpx>'}
        if "gpx" in source:
            raw = source.pop("gpx").encode()
            signed = self.data((client or self.client).post(BASE + "route-gpx-uploads/", {
                "size_bytes": len(raw), "sha256": hashlib.sha256(raw).hexdigest(),
            }, format="json"), 201)
            key = signed["url"].split("https://test-oss.invalid/")[1]
            self.storage.put_object(key, raw, headers=signed["headers"])
            source["gpx_token"] = signed["token"]
        return (client or self.client).post(BASE + "route-previews/", {
            "destination_id": str(self.destination.uuid), "title": "验证路线",
            "difficulty": "moderate", "route_type": "point_to_point", **source,
        }, format="json")

    def publish(self, preview, client=None, key=None):
        return (client or self.client).post(
            BASE + "route-publications/", {"preview_id": preview["preview_id"]},
            format="json", HTTP_IDEMPOTENCY_KEY=key or str(uuid4()),
        )

    def assert_manifest(self, route):
        descriptor = self.data(self.anonymous.get(
            BASE + f"routes/{route['id']}/versions/{route['version_no']}/offline-manifest/",
        ))
        manifest_bytes = self.storage.bytes_at(descriptor)
        self.assertEqual(hashlib.sha256(manifest_bytes).hexdigest(), descriptor["sha256"])
        manifest = json.loads(manifest_bytes)
        self.assertEqual(manifest["version_id"], route["version_id"])
        self.assertEqual(manifest["total_bytes"], sum(item["size"] for item in manifest["files"]))
        response = self.anonymous.post(BASE + "file-links/", {
            "route_id": route["id"], "version_no": route["version_no"],
            "file_ids": [asset["file_id"] for asset in manifest["files"]],
        }, format="json")
        links = self.data(response)["files"]
        files = {}
        for item, link in zip(manifest["files"], links):
            contents = self.storage.bytes_at(link)
            self.assertEqual(item["file_id"], link["file_id"])
            self.assertEqual(len(contents), item["size"])
            self.assertEqual(hashlib.sha256(contents).hexdigest(), item["sha256"])
            files[item["path"]] = contents
        return manifest, files

    def upload(self, activity, contents, purpose, mime, suffix):
        file_uuid = uuid4()
        final_key = f"private/{activity.uuid}/{file_uuid}.{suffix}"
        managed = ManagedFile.objects.create(
            user=self.author, file_uuid=file_uuid, original_name=f"source.{suffix}", object_key=final_key,
            file_size=len(contents), mime_type=mime, is_public=False,
        )
        self.storage.objects[final_key] = contents
        return HikingUploadSession.objects.create(
            owner=self.author, activity=activity, client_file_uuid=uuid4(), file_uuid=file_uuid,
            purpose=purpose, mime_type=mime, size_bytes=len(contents),
            sha256=hashlib.sha256(contents).hexdigest(), bucket="s4-test",
            staging_key=f"uploads/{file_uuid}", final_key=final_key, file=managed, ready_at=timezone.now(),
        )

    def activity_fixture(self):
        activity = HikingActivity.objects.create(
            uuid=uuid4(), owner=self.author, activity_type="hiking", status="finished", sync_revision=1,
        )
        photo = BytesIO()
        exif = Image.Exif()
        exif[0x010E] = "private photo metadata"
        Image.new("RGB", (100, 80), (98, 15, 22)).save(photo, "JPEG", exif=exif)
        images = [
            self.upload(activity, photo.getvalue(), HikingUploadSession.Purpose.PHOTO, "image/jpeg", "jpg")
            for _ in range(2)
        ]
        source_points = ((0, [114, 114.001, 114.002]), (1, [114.01, 114.011, 114.012]))
        segments = [{
            "id": str(index), "start_reason": "start" if index == 0 else "resume", "points": [
                {"seq": i, "lon": lon, "lat": 27, "time": "2026-12-10T00:00:00Z",
                 "altitude_m": 9999 if index == 0 and i == 0 else 200 + 10 * index + i}
                for i, lon in enumerate(values)
            ],
        } for index, values in source_points]
        track = self.upload(activity, gzip.compress(json.dumps({
            "schema_version": 1, "activity_id": str(activity.uuid), "revision": 1,
            "source": "phone_gps", "segments": segments,
        }).encode()), HikingUploadSession.Purpose.TRACK, "application/gzip", "gz")
        waypoint_ids = [str(uuid4()), str(uuid4())]
        attachment_ids = [str(uuid4()), str(uuid4())]
        waypoints = [
            {"waypoint_id": identifier, "geometry_kind": "point", "lon": lon, "lat": 27, "category": "scenic",
             "name": name, "description": "", "observed_at": "2026-12-10T00:00:00Z"}
            for identifier, lon, name in zip(waypoint_ids, (114.0004, 114.0016), ("裁去起点", "保留点"))
        ]
        attachments = [
            {"attachment_id": identifier, "waypoint_id": waypoint, "file_id": str(upload.file_uuid), "role": "waypoint_photo"}
            for identifier, waypoint, upload in zip(attachment_ids, waypoint_ids, images)
        ]
        revision = HikingActivityRevision.objects.create(
            activity=activity, owner=self.author, revision=1, base_revision=0, change_cursor=1,
            kind="upsert", track_upload=track, manifest_hash="a" * 64, request_hash="b" * 64,
            manifest={"status": "finished", "waypoints": waypoints, "attachments": attachments},
        )
        for upload in [track, *images]:
            HikingRevisionFile.objects.create(revision=revision, upload=upload)
        return activity, waypoint_ids, attachment_ids, images

    def test_replaced_preview_cannot_publish_previous_crop(self):
        first = self.data(self.preview(), 201)
        newer = self.data(self.preview(
            gpx='<gpx><rte><rtept lon="114" lat="27"/><rtept lon="114.005" lat="27"/></rte></gpx>',
            trim_start_m=100, replaces_preview_id=first["preview_id"],
        ), 201)
        self.assertEqual(self.publish(first).status_code, 410)
        self.assertEqual(self.publish(newer).status_code, 201)
        self.assertEqual(self.data(self.client.get(BASE + "route-previews/"))["items"], [])

    def test_gpx_upload_bound_to_owner_size_and_digest(self):
        raw = b"<gpx/>"
        signed = self.data(self.client.post(BASE + "route-gpx-uploads/", {
            "size_bytes": len(raw), "sha256": hashlib.sha256(raw).hexdigest(),
        }, format="json"), 201)
        key = signed["url"].split("https://test-oss.invalid/")[1]
        self.storage.objects[key] = b"tamper"
        self.assertEqual(self.preview(self.other, gpx_token=signed["token"]).status_code, 403)
        self.assertEqual(self.preview(gpx_token=signed["token"]).status_code, 422)
        self.assertFalse(UserRoutePreview.objects.exists())

    def test_publish_own_frozen_activity_with_sanitized_selection(self):
        activity, waypoints, attachments, images = self.activity_fixture()
        source = {
            "activity_id": str(activity.uuid), "source_revision": 1, "trim_start_m": 90,
            "waypoint_ids": waypoints, "attachment_ids": attachments,
        }
        self.assertEqual(self.preview(self.other, **source).status_code, 404)
        self.assertEqual(self.preview(**{**source, "attachment_ids": [str(uuid4())]}).status_code, 422)
        preview = self.data(self.preview(**source), 201)
        self.assertEqual([item["id"] for item in preview["waypoints"]], [waypoints[1]])
        self.assertEqual([item["id"] for item in preview["photos"]], [attachments[1]])
        original_point = 114
        self.assertGreater(preview["geometry"]["coordinates"][0][0][0], original_point)
        self.assertEqual(len(preview["geometry"]["coordinates"]), 2)
        self.assertEqual(self.publish(preview, self.other).status_code, 404)
        key = str(uuid4())
        route = self.data(self.publish(preview, key=key), 201)
        self.assertEqual([[sample["altitude_m"] for sample in run] for run in route["elevation_profile"]],
                         [[201, 202], [210, 211, 212]])
        UserRoutePreview.objects.filter(uuid=preview["preview_id"]).update(expires_at=timezone.now())
        self.assertEqual(self.data(self.publish(preview, key=key), 201), route)
        path = BASE + "me/routes/"
        params = {"activity_id": str(activity.uuid)}
        owned = self.data(self.client.get(path, params))["items"]
        self.assertEqual(len(owned), 1)
        self.assertEqual(owned[0]["source_activity_id"], str(activity.uuid))
        self.assertEqual(owned[0]["trim"], [90, 0])
        self.assertNotIn("_trim", preview)
        self.assertNotIn("source_activity_id", route)
        self.assertEqual(self.data(self.other.get(path, params))["items"], [])
        manifest, files = self.assert_manifest(route)
        self.assertEqual(len(manifest["files"]), 4)
        rendered = json.dumps(manifest, ensure_ascii=False) + files["waypoints.json"].decode() + files["track.geojson"].decode()
        for secret in [str(activity.uuid), *waypoints, *attachments, *(str(image.file_uuid) for image in images)]:
            self.assertNotIn(secret, rendered)
        self.assertNotIn("2026-12-10", files["track.geojson"].decode())
        self.assertNotIn("裁去起点", rendered)
        for name in ("photos/1/display.jpg", "photos/1/thumb.jpg"):
            with Image.open(BytesIO(files[name])) as image:
                self.assertEqual(len(image.getexif()), 0)
                self.assertNotIn("exif", image.info)
        self.assertEqual(self.anonymous.post(BASE + "file-links/", {
            "route_id": route["id"], "version_no": 1, "file_ids": [str(images[1].file_uuid)],
        }, format="json").status_code, 404)
        self.assertEqual(self.anonymous.post(BASE + "file-links/", {
            "activity_id": str(activity.uuid), "file_ids": [str(images[1].file_uuid)],
        }, format="json").status_code, 401)
        self.assertEqual(self.other.post(BASE + "file-links/", {
            "activity_id": str(activity.uuid), "file_ids": [str(images[1].file_uuid)],
        }, format="json").status_code, 404)

    def test_gpx_waypoints_survive_preview_publication_and_offline_package(self):
        gpx = """
            <gpx xmlns="http://www.topografix.com/GPX/1/1">
              <wpt lon="114" lat="27"><name>起点敏感点</name></wpt>
              <wpt lon="114.004" lat="27"><name>武功山岔路</name><desc>向北上山</desc></wpt>
              <wpt lon="114.008" lat="27.002" />
              <trk><trkseg><trkpt lon="114" lat="27"/><trkpt lon="114.005" lat="27"/></trkseg>
                   <trkseg><trkpt lon="114.007" lat="27"/><trkpt lon="114.01" lat="27"/></trkseg></trk>
            </gpx>
        """
        untouched = self.data(self.preview(gpx=gpx), 201)
        self.assertEqual([p["name"] for p in untouched["waypoints"]], ["起点敏感点", "武功山岔路", "航点 3"])
        disabled = self.data(self.preview(gpx=gpx, include_gpx_waypoints=False), 201)
        self.assertEqual(disabled["waypoints"], [])
        crowded = gpx.replace("<trk>", '<wpt lon="114.004" lat="27"/>' * 98 + "<trk>")
        overflow = self.preview(gpx=crowded)
        self.assertEqual((overflow.status_code, overflow.json()["msg"]), (422, "GPX_TOO_MANY_WAYPOINTS"))
        self.assertEqual(self.data(self.preview(gpx=crowded, include_gpx_waypoints=False), 201)["waypoints"], [])
        cropped = self.data(self.preview(gpx=gpx, trim_start_m=85), 201)
        self.assertEqual([p["name"] for p in cropped["waypoints"]], ["武功山岔路", "航点 3"])
        self.assertTrue(any("起点敏感点" in warning for warning in cropped["warnings"]))
        route = self.data(self.publish(cropped), 201)
        _, files = self.assert_manifest(route)
        offline = json.loads(files["waypoints.json"])["waypoints"]
        self.assertEqual(offline, route["waypoints"])
        self.assertEqual((offline[0]["lon"], offline[0]["lat"], offline[0]["description"]), (114.004, 27, "向北上山"))
        self.assertEqual(len(route["geometry"]["coordinates"]), 2)

    def test_gpx_elevation_preserves_gaps_and_never_publishes_cropped_samples(self):
        gpx = """
            <gpx xmlns="http://www.topografix.com/GPX/1/1"><trk>
              <trkseg>
                <trkpt lon="114" lat="27"><ele>9988</ele></trkpt>
                <trkpt lon="114.001" lat="27"><ele>101</ele></trkpt>
                <trkpt lon="114.002" lat="27"><ele>102</ele></trkpt>
                <trkpt lon="114.003" lat="27"><ele>NaN</ele></trkpt>
                <trkpt lon="114.004" lat="27"><ele>104</ele></trkpt>
                <trkpt lon="114.005" lat="27"><ele>105</ele></trkpt>
              </trkseg><trkseg>
                <trkpt lon="114.01" lat="27"><ele>201</ele></trkpt>
                <trkpt lon="114.011" lat="27"><ele>202</ele></trkpt>
                <trkpt lon="114.012" lat="27"><ele>9998</ele></trkpt>
              </trkseg>
            </trk></gpx>
        """
        preview = self.data(self.preview(gpx=gpx, trim_start_m=45, trim_end_m=45), 201)
        profile = preview["elevation_profile"]
        self.assertEqual([[sample["altitude_m"] for sample in run] for run in profile],
                         [[101, 102], [104, 105], [201, 202]])
        distances = [sample["distance_m"] for run in profile for sample in run]
        self.assertEqual(sorted(distances), distances)
        self.assertGreater(distances[0], 0)
        self.assertLess(distances[-1], preview["distance_m"])
        route = self.data(self.publish(preview), 201)
        detail = self.data(self.anonymous.get(BASE + f"routes/{route['id']}/versions/1/"))
        manifest, files = self.assert_manifest(route)
        for payload in (route, detail, manifest["route"]):
            self.assertEqual(payload["elevation_profile"], profile)
        self.assertNotIn("elevation_profile", self.data(self.anonymous.get(BASE + "routes/"))["items"][0])
        track = json.loads(files["track.geojson"])
        self.assertTrue(all(len(point) == 2 for feature in track["features"]
                            for point in feature["geometry"]["coordinates"]))

    def test_version_is_pinned_and_withdrawal_revokes_new_download_links(self):
        old = self.data(self.publish(self.data(self.preview(), 201)), 201)
        route_id = old["id"]
        favorite = BASE + f"me/favorites/{route_id}/"
        for _ in range(2):
            self.assertEqual(self.other.put(favorite).status_code, 204)
        self.assertTrue(self.data(self.other.get(favorite))["is_favorite"])
        self.assertEqual(self.data(self.client.get(BASE + "me/favorites/"))["items"], [])
        old_manifest, _ = self.assert_manifest(old)

        preview = self.data(self.preview(
            route_id=route_id, expected_version_id=old["version_id"],
            gpx='<gpx><trk><trkseg><trkpt lon="114.1" lat="27"/><trkpt lon="114.2" lat="27"/></trkseg></trk></gpx>',
        ), 201)
        self.storage.fail_path = "offline/manifest.json"
        self.assertEqual(self.publish(preview).status_code, 503)
        self.assertEqual(self.data(self.anonymous.get(BASE + f"routes/{route_id}/"))["version_id"], old["version_id"])
        self.storage.fail_path = None
        new = self.data(self.publish(preview), 201)
        self.assertEqual(new["version_no"], 2)
        self.assertEqual(self.data(self.anonymous.get(BASE + f"routes/{route_id}/versions/1/"))["version_id"], old["version_id"])
        self.assertEqual(self.data(self.anonymous.get(BASE + f"routes/{route_id}/versions/2/"))["version_id"], new["version_id"])
        self.assertEqual(self.assert_manifest(old)[0], old_manifest)
        self.assertNotEqual(self.assert_manifest(new)[0], old_manifest)
        self.assertEqual(self.anonymous.post(BASE + "file-links/", {
            "route_id": route_id, "version_no": 2, "file_ids": [old_manifest["files"][0]["file_id"]],
        }, format="json").status_code, 404)
        self.assertEqual(self.other.post(BASE + f"routes/{route_id}/withdraw/", {}, format="json").status_code, 404)
        self.assertEqual(self.client.post(BASE + f"routes/{route_id}/withdraw/", {
            "expected_version_id": new["version_id"], "reason": "校验撤回",
        }, format="json").status_code, 204)
        self.assertEqual(Route.objects.get(uuid=route_id).withdrawal_reason, "校验撤回")
        self.assertEqual(self.anonymous.get(BASE + f"routes/{route_id}/versions/1/offline-manifest/").status_code, 404)
        self.assertEqual(self.anonymous.post(BASE + "file-links/", {
            "route_id": route_id, "version_no": 1, "file_ids": [old_manifest["files"][0]["file_id"]],
        }, format="json").status_code, 404)
        self.assertEqual(self.data(self.other.get(BASE + "me/favorites/"))["items"], [
            {"route_id": route_id, "available": False, "route": None},
        ])
        self.assertEqual(self.other.delete(favorite).status_code, 204)

    def test_old_preview_cannot_republish_withdrawn_route(self):
        gpx = '<gpx><rte><rtept lon="114" lat="27"/><rtept lon="114.005" lat="27"/></rte></gpx>'
        route = self.data(self.publish(self.data(self.preview(gpx=gpx), 201)), 201)
        route_id, version_id = route["id"], route["version_id"]
        old_preview = self.data(self.preview(route_id=route_id, expected_version_id=version_id, gpx=gpx), 201)
        self.assertEqual(self.client.post(BASE + f"routes/{route_id}/withdraw/", {
            "expected_version_id": version_id,
        }, format="json").status_code, 204)
        self.assertEqual(self.publish(old_preview).status_code, 409)

        operator = APIClient()
        operator.force_authenticate(get_user_model().objects.create_superuser("s4-operator"))
        self.assertEqual(operator.post(f"/api/admin/v1/routes/{route_id}/withdraw/", {
            "expected_version_id": version_id, "reason": "需复核",
        }, format="json").status_code, 204)
        self.assertEqual(self.preview(route_id=route_id, expected_version_id=version_id, gpx=gpx).status_code, 403)
        self.assertEqual(self.anonymous.get(BASE + f"routes/{route_id}/").status_code, 404)

    def test_reject_gpx_dtd_and_changed_activity_or_destination(self):
        self.assertEqual(self.preview(
            gpx='<!DOCTYPE gpx [<!ENTITY x "marker">]><gpx>&x;</gpx>',
        ).status_code, 422)
        activity, _, _, _ = self.activity_fixture()
        preview = self.data(self.preview(activity_id=str(activity.uuid), source_revision=1), 201)
        activity.sync_revision = 2
        activity.save(update_fields=["sync_revision"])
        self.assertEqual(self.publish(preview).status_code, 409)
        preview = self.data(self.preview(), 201)
        self.destination.revision += 1
        self.destination.save(update_fields=["revision"])
        self.assertEqual(self.publish(preview).status_code, 409)
        self.assertEqual(Route.objects.count(), 0)
