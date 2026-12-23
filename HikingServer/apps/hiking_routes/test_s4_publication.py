import gzip
import hashlib
import json
from io import BytesIO
from types import SimpleNamespace
from unittest.mock import patch
from uuid import uuid4

from django.contrib.auth import get_user_model
from django.test import override_settings
from django.utils import timezone
from PIL import Image
from rest_framework.test import APIClient, APITestCase

from common.exceptions import APIError
from file_manager.models import ManagedFile
from hiking_records.models import (
    HikingActivity,
    HikingActivityRevision,
    HikingRevisionFile,
    HikingUploadSession,
)
from hiking_records.photo_assets import render_photo, schedule_photo

from .models import Destination, Route, RoutePublicationJob, UserRoutePreview
from .publication_jobs import job_data, process_job

BASE = "/api/v1/hiking/"


class ObjectStorage:
    def __init__(self):
        self.objects = {}
        self.fail_path = None

    def get_object_acl(self, key):
        if key not in self.objects:
            raise AssertionError("unexpected ACL probe on absent key")
        return SimpleNamespace(acl="private")

    def get_object(self, key, headers=None):
        stream = BytesIO(self.objects[key])
        stream.content_length = len(self.objects[key])
        stream.content_type = "application/gpx+xml"
        stream.etag = "opaque"
        return stream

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
        for target in ("hiking_routes.publication_files.bucket_for_upload", "hiking_records.storage.bucket_for_upload",
                       "hiking_routes.publication_files.worker_bucket", "hiking_records.storage.worker_bucket"):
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
        response = (client or self.client).post(BASE + "route-previews/", {
            "destination_id": str(self.destination.uuid), "title": "验证路线",
            "difficulty": "moderate", "route_type": "point_to_point", **source,
        }, format="json", HTTP_IDEMPOTENCY_KEY=str(uuid4()))
        return self.await_operation(client or self.client, response, "route-previews")

    def await_operation(self, client, response, route):
        from .models import RouteFileOperation
        from .tasks import execute_file_operation
        if response.status_code != 202 or "operation_id" not in response.json()["data"]:
            return response
        uid = response.json()["data"]["operation_id"]
        execute_file_operation(RouteFileOperation.objects.get(uuid=uid).pk)
        return client.get(BASE + f"{route}/operations/{uid}/")

    def publish(self, preview, client=None, key=None):
        response = (client or self.client).post(
            BASE + "route-publications/", {"preview_id": preview["preview_id"]},
            format="json", HTTP_IDEMPOTENCY_KEY=key or str(uuid4()),
        )
        return self.await_operation(client or self.client, response, "route-publications")

    def test_private_gpx_geometry_publish_and_replay(self):
        xml = ('<gpx><wpt lat="27" lon="114"><name>私人</name></wpt><trk><trkseg>'
               '<trkpt lat="27" lon="114"/><trkpt lat="27" lon="114.02"/></trkseg></trk></gpx>')
        preview = self.data(self.preview(gpx=xml, include_gpx_waypoints=False, trim_start_m=100, trim_end_m=100), 200)
        self.assertEqual(preview["waypoints"], [])
        self.assertNotIn("私人", str(preview))
        self.assertFalse([key for key in self.storage.objects if not key.endswith("/source.gpx")])
        self.assertFalse(Route.objects.exists())
        self.assertEqual(self.publish(preview, self.other).status_code, 404)
        key = str(uuid4())
        route = self.data(self.publish(preview, key=key), 200)
        self.assertEqual(self.data(self.publish(preview, key=key), 200)["id"], route["id"])
        self.assertEqual(Route.objects.count(), 1)
        self.assertEqual(route["distance_m"], preview["distance_m"])
        self.assertTrue(1700 < route["distance_m"] < 1850)
        self.assert_manifest(route)

    def test_inline_source_is_exclusive_and_limited(self):
        for options in ({"gpx_token": "abc"}, {"include_gpx_waypoints": True},
                        {"activity_id": str(uuid4()), "source_revision": 1}):
            self.assertEqual(self.preview(inline_gpx="<gpx/>", **options).status_code, 400)
        self.assertEqual(self.preview(inline_gpx="x" * 1048577).status_code, 400)
        self.assertEqual(self.preview(inline_gpx="<gpx/>").status_code, 400)

    def assert_manifest(self, route):
        descriptor = self.data(self.anonymous.get(
            BASE + f"routes/{route['id']}/versions/{route['version_no']}/offline-manifest/",
        ))
        manifest_bytes = self.storage.bytes_at(descriptor)
        self.assertEqual(hashlib.sha256(manifest_bytes).hexdigest(), descriptor["sha256"])
        manifest = json.loads(manifest_bytes)
        self.assertEqual(manifest["version_id"], route["version_id"])
        self.assertEqual(manifest["total_bytes"], sum(item["size"] for item in manifest["files"]))
        response = self.anonymous.post(BASE + "route-versions/" + route["version_id"] + "/file-links/", {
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
        from hiking_records.storage import original_key
        file_uuid, client_uuid = uuid4(), uuid4()
        final_key = original_key(activity.uuid, purpose, mime, file_uuid, client_uuid)
        managed = ManagedFile.objects.create(
            user=self.author, file_uuid=file_uuid, original_name=f"source.{suffix}", object_key=final_key,
            file_size=len(contents), mime_type=mime, is_public=False,
        )
        self.storage.objects[final_key] = contents
        return HikingUploadSession.objects.create(
            owner=self.author, activity=activity, client_file_uuid=client_uuid, file_uuid=file_uuid,
            purpose=purpose, mime_type=mime, size_bytes=len(contents),
            sha256=hashlib.sha256(contents).hexdigest(), bucket="s4-test",
            final_key=final_key, file=managed, ready_at=timezone.now(),
        )

    def activity_fixture(self, *, cursor=1):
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
            activity=activity, owner=self.author, revision=1, base_revision=0, change_cursor=cursor,
            kind="upsert", track_upload=track, manifest_hash="a" * 64,
            manifest={"status": "finished", "waypoints": waypoints, "attachments": attachments},
        )
        for upload in [track, *images]:
            HikingRevisionFile.objects.create(revision=revision, upload=upload)
        return activity, waypoint_ids, attachment_ids, images

    def test_replaced_preview_cannot_publish_previous_crop(self):
        first = self.data(self.preview(), 200)
        newer = self.data(self.preview(
            gpx='<gpx><rte><rtept lon="114" lat="27"/><rtept lon="114.005" lat="27"/></rte></gpx>',
            trim_start_m=100, replaces_preview_id=first["preview_id"],
        ), 200)
        self.assertEqual(self.publish(first).status_code, 410)
        self.assertEqual(self.publish(newer).status_code, 200)
        self.assertEqual(self.data(self.client.get(BASE + "route-previews/"))["items"], [])

    def test_large_gpx_measures_before_simplifying(self):
        from .geometry import distance
        from .publication_inputs import GPXUploadInput

        limit = 50 * 1024 * 1024
        for size, valid in [(limit, True), (limit + 1, False)]:
            self.assertEqual(GPXUploadInput(data={"size_bytes": size, "sha256": "a" * 64}).is_valid(), valid)
        points = ('<trkpt lon="114" lat="27"><ele>10</ele></trkpt>'
                  '<trkpt lon="114.00001" lat="27"><ele>11</ele></trkpt>') * 8000
        gpx = "<gpx><!--" + " " * (2 * 1024 * 1024) + "--><trk><trkseg>" + points + "</trkseg></trk></gpx>"
        preview = self.data(self.preview(gpx=gpx), 200)
        self.assertLessEqual(len(preview["geometry"]["coordinates"][0]), 12000)
        self.assertEqual(preview["distance_m"], round(15999 * distance((114, 27), (114.00001, 27))))
        self.assertEqual(preview["ascent_m"], 8000)
        route = self.data(self.publish(preview), 200)
        self.assertEqual(route["distance_m"], preview["distance_m"])

    def test_route_operation_replays_without_worker_io_or_duplicate_access(self):
        from .models import RouteFileOperation
        from .tasks import execute_file_operation

        raw = b'<gpx version="1.1"><rte><rtept lon="114" lat="27"/><rtept lon="114.005" lat="27"/></rte></gpx>'
        signed = self.data(self.client.post(BASE + "route-gpx-uploads/", {
            "size_bytes": len(raw), "sha256": hashlib.sha256(raw).hexdigest(),
        }, format="json"), 201)
        object_key = signed["url"].split("https://test-oss.invalid/")[1]
        self.storage.put_object(object_key, raw, headers=signed["headers"])
        payload = dict(destination_id=str(self.destination.uuid), title="Preview", difficulty="moderate",
                       route_type="point_to_point", gpx_token=signed["token"])
        url = BASE + "route-previews/"
        headers = {"HTTP_IDEMPOTENCY_KEY": str(uuid4())}
        with patch.object(self.storage, "get_object", wraps=self.storage.get_object) as read:
            first = self.data(self.client.post(url, payload, format="json", **headers), 202)
            retry = self.data(self.client.post(url, payload, format="json", **headers), 202)
            self.assertEqual(first, retry)
            self.assertEqual(first, self.data(self.client.get(url + "operations/by-key/", **headers), 202))
            self.assertEqual(self.other.get(url + "operations/by-key/", **headers).status_code, 404)
            result_url = url + "operations/" + first["operation_id"] + "/"
            self.assertEqual(self.other.get(result_url).status_code, 404)
            self.assertEqual(self.client.post(url, {**payload, "title": "Changed"},
                                              format="json", **headers).status_code, 409)
            read.assert_not_called()
            op = RouteFileOperation.objects.get()
            with self.captureOnCommitCallbacks(execute=True):
                execute_file_operation(op.pk)
            execute_file_operation(op.pk)
            restored = self.data(self.client.get(result_url))
            self.assertEqual(restored, self.data(self.client.post(url, payload, format="json", **headers)))
            self.assertEqual(restored, self.data(self.client.get(url + "operations/by-key/", **headers)))
            read.assert_called_once_with(object_key, headers={})
            self.assertNotIn(object_key, self.storage.objects)
            self.assertEqual(UserRoutePreview.objects.count(), 1)
            op.refresh_from_db()
            self.assertEqual((op.state, op.attempts, op.request_data), ("ready", 1, {}))

    def test_terminal_preview_error_releases_key_and_explicit_publish_retry_recovers_receipt(self):
        from .models import RouteFileOperation
        from .tasks import execute_file_operation
        with patch("hiking_routes.publication.make_preview", side_effect=APIError("OSS_UNAVAILABLE", status_code=503)):
            pending = self.data(self.preview(), 202)
            op = RouteFileOperation.objects.get(uuid=pending["operation_id"])
            RouteFileOperation.objects.filter(pk=op.pk).update(attempts=4, next_at=timezone.now())
            execute_file_operation(op.pk)
            failed = self.client.get(BASE + f"route-previews/operations/{op.uuid}/")
            self.assertEqual((failed.status_code, failed.json()["msg"]), (409, "ROUTE_OPERATION_RETRY_REQUIRED"))
            op.refresh_from_db()
            self.assertEqual(op.request_data, {})
        preview = self.data(self.preview())
        key = str(uuid4())
        self.storage.fail_path = "offline/manifest.json"
        pending = self.data(self.publish(preview, key=key), 202)
        op = RouteFileOperation.objects.get(uuid=pending["operation_id"])
        RouteFileOperation.objects.filter(pk=op.pk).update(attempts=4, next_at=timezone.now())
        execute_file_operation(op.pk)
        failed = self.client.get(BASE + f"route-publications/operations/{op.uuid}/")
        self.assertEqual(failed.status_code, 503)
        self.storage.fail_path = None
        first = self.data(self.publish(preview, key=key))
        retry = self.data(self.publish(preview, key=key))
        self.assertEqual(first["version_id"], retry["version_id"])
        self.assertEqual(Route.objects.count(), 1)
        self.assertEqual(RouteFileOperation.objects.filter(kind="publish").count(), 1)

    def test_owner_preview_without_assets_signs_only_fixed_oss_thumbnail(self):
        activity, _, _, _ = self.activity_fixture()
        with patch.object(self.storage, "sign_url", wraps=self.storage.sign_url) as sign:
            result = self.data(self.preview(activity_id=str(activity.uuid), source_revision=1))
            self.assertTrue(result["photos"])
            self.assertEqual(len(result["photos"]), sign.call_count)
            for photo, call in zip(result["photos"], sign.call_args_list, strict=True):
                self.assertIn("thumbnail_url", photo)
                self.assertNotIn("thumbnail_sha256", photo)
                self.assertNotIn("thumbnail_size", photo)
                self.assertEqual(call.kwargs["params"], {
                    "response-cache-control": "private, no-store",
                    "x-oss-process": "image/auto-orient,1/resize,l_450/quality,Q_78/format,jpg",
                })
            sign.reset_mock()
            self.assertEqual(self.other.get(BASE + "route-previews/" + result["preview_id"] + "/").status_code, 404)
            sign.assert_not_called()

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

    def prepare_images(self, images):
        for image in images:
            schedule_photo(image)
            render_photo(image.photo_asset.pk)

    def finish_job(self, task):
        job = RoutePublicationJob.objects.get(uuid=task["job_id"])
        process_job(job.pk)
        job.refresh_from_db()
        self.assertEqual(job.state, "published", job.error_code)
        result = job_data(job)["result"]
        self.assertEqual(set(result), {"route_id", "version_id", "version_no", "published_at"})
        route = self.data(self.anonymous.get(BASE + f"route-versions/{result['version_id']}/"))
        self.assertEqual(route["id"], result["route_id"])
        return route

    def test_preview_and_publish_reject_obsolete_selection_controls(self):
        activity, _, _, _ = self.activity_fixture()
        source = {"activity_id": str(activity.uuid), "source_revision": 1}
        preview = self.data(self.preview(**source), 200)
        for field in ("waypoint_ids", "attachment_ids"):
            self.assertEqual(self.preview(**source, **{field: []}).status_code, 400)
            result = self.client.post(
                BASE + "route-publications/", {"preview_id": preview["preview_id"], field: []},
                format="json", HTTP_IDEMPOTENCY_KEY=str(uuid4()),
            )
            self.assertEqual(result.status_code, 400)
        self.assertFalse(RoutePublicationJob.objects.exists())
        self.assertFalse(Route.objects.exists())

    def test_publish_own_frozen_activity_with_sanitized_media(self):
        activity, waypoints, attachments, images = self.activity_fixture()
        source = {
            "activity_id": str(activity.uuid), "source_revision": 1, "trim_start_m": 90,
        }
        self.assertEqual(self.preview(self.other, **source).status_code, 404)
        self.assertEqual(self.preview(**{**source, "attachment_ids": [str(uuid4())]}).status_code, 400)
        self.prepare_images(images)
        preview = self.data(self.preview(**source), 200)
        self.assertEqual([item["id"] for item in preview["waypoints"]], [waypoints[1]])
        self.assertEqual([item["id"] for item in preview["photos"]], [attachments[1]])
        self.assertTrue(preview["photos"][0]["thumbnail_url"].endswith("/thumb.jpg"))
        self.assertNotIn(str(images[1].file_uuid), preview["photos"][0]["thumbnail_url"])
        restored = self.data(self.client.get(BASE + "route-previews/" + preview["preview_id"] + "/"))
        self.assertEqual(preview["scope_hash"], restored["scope_hash"])
        original_point = 114
        self.assertGreater(preview["geometry"]["coordinates"][0][0][0], original_point)
        self.assertEqual(len(preview["geometry"]["coordinates"]), 2)
        self.assertEqual(self.publish(preview, self.other).status_code, 404)
        key = str(uuid4())
        route = self.finish_job(self.data(self.publish(preview, key=key), 202))
        self.assertEqual([[sample["altitude_m"] for sample in run] for run in route["elevation_profile"]],
                         [[201, 202], [210, 211, 212]])
        UserRoutePreview.objects.filter(uuid=preview["preview_id"]).update(expires_at=timezone.now())
        self.assertEqual(self.data(self.publish(preview, key=key), 200)["result"]["version_id"], route["version_id"])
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
        self.assertEqual(self.anonymous.post(BASE + "route-versions/" + route["version_id"] + "/file-links/", {
            "file_ids": [str(images[1].file_uuid)],
        }, format="json").status_code, 404)
        self.assertEqual(self.anonymous.post(BASE + "file-links/", {
            "activity_id": str(activity.uuid), "server_revision": 1, "file_ids": [str(images[1].file_uuid)],
        }, format="json").status_code, 401)
        self.assertEqual(self.other.post(BASE + "file-links/", {
            "activity_id": str(activity.uuid), "server_revision": 1, "file_ids": [str(images[1].file_uuid)],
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
        untouched = self.data(self.preview(gpx=gpx), 200)
        self.assertEqual([p["name"] for p in untouched["waypoints"]], ["起点敏感点", "武功山岔路", "航点 3"])
        disabled = self.data(self.preview(gpx=gpx, include_gpx_waypoints=False), 200)
        self.assertEqual(disabled["waypoints"], [])
        crowded = gpx.replace("<trk>", '<wpt lon="114.004" lat="27"/>' * 98 + "<trk>")
        overflow = self.preview(gpx=crowded)
        self.assertEqual((overflow.status_code, overflow.json()["msg"]), (422, "GPX_TOO_MANY_WAYPOINTS"))
        self.assertEqual(self.data(self.preview(gpx=crowded, include_gpx_waypoints=False), 200)["waypoints"], [])
        cropped = self.data(self.preview(gpx=gpx, trim_start_m=85), 200)
        self.assertEqual([p["name"] for p in cropped["waypoints"]], ["武功山岔路", "航点 3"])
        self.assertTrue(any("起点敏感点" in warning for warning in cropped["warnings"]))
        route = self.data(self.publish(cropped), 200)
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
        preview = self.data(self.preview(gpx=gpx, trim_start_m=45, trim_end_m=45), 200)
        profile = preview["elevation_profile"]
        self.assertEqual([[sample["altitude_m"] for sample in run] for run in profile],
                         [[101, 102], [104, 105], [201, 202]])
        distances = [sample["distance_m"] for run in profile for sample in run]
        self.assertEqual(sorted(distances), distances)
        self.assertGreater(distances[0], 0)
        self.assertLess(distances[-1], preview["distance_m"])
        route = self.data(self.publish(preview), 200)
        detail = self.data(self.anonymous.get(BASE + f"routes/{route['id']}/versions/1/"))
        manifest, files = self.assert_manifest(route)
        for payload in (route, detail, manifest["route"]):
            self.assertEqual(payload["elevation_profile"], profile)
        self.assertNotIn("elevation_profile", self.data(self.anonymous.get(BASE + "routes/"))["items"][0])
        track = json.loads(files["track.geojson"])
        self.assertTrue(all(len(point) == 2 for feature in track["features"]
                            for point in feature["geometry"]["coordinates"]))

    def test_version_is_pinned_and_withdrawal_revokes_new_download_links(self):
        old = self.data(self.publish(self.data(self.preview(), 200)), 200)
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
        ), 200)
        self.storage.fail_path = "offline/manifest.json"
        from .models import RouteFileOperation
        retry_key = str(uuid4())
        pending = self.data(self.publish(preview, key=retry_key), 202)
        retry = RouteFileOperation.objects.get(uuid=pending["operation_id"])
        self.assertEqual(retry.attempts, 1)
        self.assertEqual(self.data(self.anonymous.get(BASE + f"routes/{route_id}/"))["version_id"], old["version_id"])
        self.storage.fail_path = None
        RouteFileOperation.objects.filter(pk=retry.pk).update(next_at=timezone.now())
        new = self.data(self.publish(preview, key=retry_key), 200)
        self.assertEqual(new["version_no"], 2)
        self.assertEqual(self.data(self.anonymous.get(BASE + f"routes/{route_id}/versions/1/"))["version_id"], old["version_id"])
        self.assertEqual(self.data(self.anonymous.get(BASE + f"routes/{route_id}/versions/2/"))["version_id"], new["version_id"])
        self.assertEqual(self.assert_manifest(old)[0], old_manifest)
        self.assertNotEqual(self.assert_manifest(new)[0], old_manifest)
        self.assertEqual(self.anonymous.post(BASE + "route-versions/" + new["version_id"] + "/file-links/", {
            "file_ids": [old_manifest["files"][0]["file_id"]],
        }, format="json").status_code, 404)
        self.assertEqual(self.other.post(BASE + f"routes/{route_id}/withdraw/", {}, format="json").status_code, 404)
        self.assertEqual(self.client.post(BASE + f"routes/{route_id}/withdraw/", {
            "expected_version_id": new["version_id"], "reason": "校验撤回",
        }, format="json").status_code, 204)
        self.assertEqual(Route.objects.get(uuid=route_id).withdrawal_reason, "校验撤回")
        self.assertEqual(self.anonymous.get(BASE + f"routes/{route_id}/versions/1/offline-manifest/").status_code, 404)
        self.assertEqual(self.anonymous.post(BASE + "route-versions/" + old["version_id"] + "/file-links/", {
            "file_ids": [old_manifest["files"][0]["file_id"]],
        }, format="json").status_code, 404)
        self.assertEqual(self.data(self.other.get(BASE + "me/favorites/"))["items"], [
            {"route_id": route_id, "available": False, "route": None},
        ])
        self.assertEqual(self.other.delete(favorite).status_code, 204)

    def test_old_preview_cannot_republish_withdrawn_route(self):
        gpx = '<gpx><rte><rtept lon="114" lat="27"/><rtept lon="114.005" lat="27"/></rte></gpx>'
        route = self.data(self.publish(self.data(self.preview(gpx=gpx), 200)), 200)
        route_id, version_id = route["id"], route["version_id"]
        old_preview = self.data(self.preview(route_id=route_id, expected_version_id=version_id, gpx=gpx), 200)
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
        preview = self.data(self.preview(activity_id=str(activity.uuid), source_revision=1), 200)
        activity.sync_revision = 2
        activity.save(update_fields=["sync_revision"])
        self.assertEqual(self.publish(preview).status_code, 409)
        preview = self.data(self.preview(), 200)
        self.destination.revision += 1
        self.destination.save(update_fields=["revision"])
        self.assertEqual(self.publish(preview).status_code, 409)
        self.assertEqual(Route.objects.count(), 0)

    def snapshot_request(self, *, invalid=False):
        from hiking_records.models import PendingActivitySnapshot

        from .snapshot_publication import confirmation_hash
        activity, _, _, images = self.activity_fixture()
        revision = activity.revisions.get()
        revision.snapshot_uuid = uuid4()
        revision.save(update_fields=["snapshot_uuid"])
        manifest = {
            "track": {"sha256": revision.track_upload.sha256}, "revision": {"status": "finished"},
            "waypoints": revision.manifest["waypoints"],
            "attachments": [{**item, "sha256": upload.sha256} for item, upload in
                            zip(revision.manifest["attachments"], images, strict=True)],
        }
        snap = PendingActivitySnapshot.objects.create(
            owner=self.author, activity=activity, snapshot_uuid=revision.snapshot_uuid, base_revision=0,
            ready_count=1, total_count=2, manifest=manifest, next_at=timezone.now(), request_hash="a"*64,
        )
        body = {"activity_id": str(activity.uuid), "snapshot_id": str(snap.snapshot_uuid),
                "destination_id": str(self.destination.uuid), "title": "测试全量发布", "description": "",
                "scope_schema": 1, "route_type": "loop", "difficulty": "moderate", "coverage": "complete",
                "trim_start_m": 0, "trim_end_m": 0}
        payload = {
            "waypoints": [{**item, "id": item["waypoint_id"]} for item in manifest["waypoints"]],
            "photos": [{**item, "id": item["attachment_id"]} for item in manifest["attachments"]],
        }
        body["scope_hash"] = "f"*64 if invalid else confirmation_hash(body, manifest, payload)
        activity.sync_revision = 0
        activity.save(update_fields=["sync_revision"])
        return snap, revision, images, body

    def test_snapshot_accept_before_complete_and_automatic_publish(self):
        from .publication_jobs import invalidate_activity, wake_activity
        snap, revision, images, body = self.snapshot_request()
        key = str(uuid4())
        url = BASE + "route-publications/"

        def submit(data):
            return self.client.post(url, data, format="json", HTTP_IDEMPOTENCY_KEY=key)

        job = self.data(submit(body), 202)
        self.assertEqual(job["state"], "waiting_source")
        self.assertEqual(job["progress"]["uploaded"], 1)
        self.assertEqual(self.data(submit(body), 202)["job_id"], job["job_id"])
        self.assertEqual(submit({**body, "title": "changed"}).status_code, 409)
        self.assertEqual(self.other.post(url, body, format="json", HTTP_IDEMPOTENCY_KEY=key).status_code, 404)
        task = RoutePublicationJob.objects.get(uuid=job["job_id"])
        process_job(task.pk)
        self.assertFalse(Route.objects.exists())
        self.assertEqual(self.data(self.client.get(url, {"active": "1"}))["items"][0]["preview_id"],
                         str(snap.snapshot_uuid))
        self.prepare_images(images)
        snap.activity.sync_revision = 1
        snap.activity.save(update_fields=["sync_revision"])
        invalidate_activity(snap.activity_id, snapshot_id=snap.snapshot_uuid)
        snap.revision, snap.state, snap.ready_count = revision, "ready", 2
        snap.save()
        wake_activity(snap.activity_id)
        self.finish_job(job)
        result = self.data(submit(body))
        self.assertEqual(result["preview_id"], str(snap.snapshot_uuid))
        self.assertEqual(result["state"], "published")
        self.assertEqual(Route.objects.count(), 1)
        self.assertEqual(result["progress"]["ready_public_photos"], 2)

    def test_snapshot_scope_change_never_publishes(self):
        snap, revision, _, body = self.snapshot_request(invalid=True)
        url = BASE + "route-publications/"
        task = self.data(self.client.post(url, body, format="json", HTTP_IDEMPOTENCY_KEY=str(uuid4())), 202)
        snap.activity.sync_revision = 1
        snap.activity.save(update_fields=["sync_revision"])
        snap.state, snap.revision = "ready", revision
        snap.save()
        job = RoutePublicationJob.objects.get(uuid=task["job_id"])
        process_job(job.pk)
        job.refresh_from_db()
        self.assertEqual(job.state, "needs_review")
        self.assertEqual(job.error_code, "SCOPE_CHANGED")
        self.assertFalse(Route.objects.exists())

    def test_wait_for_every_photo_replay_and_read_only_status(self):
        activity, _, _, images = self.activity_fixture()
        self.prepare_images(images[:1])
        preview = self.data(self.preview(activity_id=str(activity.uuid), source_revision=1), 200)
        key = str(uuid4())
        task = self.data(self.publish(preview, key=key), 202)
        self.assertEqual(task["progress"]["ready_public_photos"], 1)
        job = RoutePublicationJob.objects.get(uuid=task["job_id"])
        process_job(job.pk)
        job.refresh_from_db()
        self.assertEqual(job.state, "waiting_media")
        self.assertFalse(Route.objects.exists())
        self.assertEqual(self.data(self.publish(preview, key=key), 202)["job_id"], task["job_id"])
        another = self.data(self.preview(activity_id=str(activity.uuid), source_revision=1), 200)
        self.assertEqual(self.data(self.publish(another), 202)["job_id"], task["job_id"])
        self.assertEqual(self.publish(another, key=key).status_code, 409)
        url = BASE + "route-publications/"
        detail = url + task["job_id"] + "/"
        self.assertEqual(self.other.get(detail).status_code, 404)
        self.assertEqual(self.other.post(detail + "cancel/").status_code, 404)
        self.assertEqual(self.other.get(url + "by-key/", HTTP_IDEMPOTENCY_KEY=key).status_code, 404)
        self.assertEqual(self.data(self.client.get(url, {"activity_id": str(activity.uuid), "active": 1}))["items"][0]["title"], "验证路线")
        with patch("hiking_routes.tasks.execute_publication.delay") as dispatch:
            for _ in range(3):
                self.assertEqual(self.data(self.client.get(detail))["seq"], job.seq)
            dispatch.assert_not_called()
        self.prepare_images(images[1:])
        UserRoutePreview.objects.filter(pk=job.preview_id).update(expires_at=timezone.now())
        with patch("hiking_records.storage.read_original") as read, \
                patch("hiking_records.photo_assets.image_derivatives") as resize, \
                patch.object(self.storage, "put_object", wraps=self.storage.put_object) as put:
            route = self.finish_job(task)
            read.assert_not_called()
            resize.assert_not_called()
            self.assertFalse(any(call.args[0].endswith(".jpg") for call in put.call_args_list))
        status = self.data(self.client.get(url + "by-key/", HTTP_IDEMPOTENCY_KEY=key))
        self.assertEqual(status["state"], "published")
        self.assertEqual(status["result"]["route_id"], route["id"])
        self.assertEqual(status["progress"]["ready_public_photos"], 2)
        self.assertEqual(self.client.post(detail + "cancel/").status_code, 409)
        self.assertEqual(self.data(self.client.get(url, {"active": 1}))["items"], [])
        self.assertEqual(self.data(self.publish(preview, key=key))["result"]["version_id"], route["version_id"])
        self.assertEqual(Route.objects.count(), 1)
        self.assertEqual(RoutePublicationJob.objects.count(), 1)

    def test_cancel_before_accept_and_after_claim(self):
        activity, _, _, images = self.activity_fixture()
        self.prepare_images(images)
        preview = self.data(self.preview(activity_id=str(activity.uuid), source_revision=1), 200)
        url = BASE + "route-publications/"
        key = str(uuid4())
        self.assertEqual(self.client.post(url + "cancel-by-key/", HTTP_IDEMPOTENCY_KEY=key).status_code, 204)
        self.assertEqual(self.publish(preview, key=key).status_code, 409)
        self.assertFalse(RoutePublicationJob.objects.exists())
        task = self.data(self.publish(preview), 202)
        job = RoutePublicationJob.objects.get()
        cancel_url = url + task["job_id"] + "/cancel/"
        from . import publication
        prepare = publication._prepare_assets

        def interrupt(*args):
            package = prepare(*args)
            self.assertEqual(self.data(self.client.post(cancel_url))["state"], "cancelled")
            return package
        with patch.object(publication, "_prepare_assets", side_effect=interrupt):
            process_job(job.pk)
        self.assertEqual(self.data(self.client.post(cancel_url))["state"], "cancelled")
        job.refresh_from_db()
        self.assertEqual(job.state, "cancelled")
        self.assertFalse(Route.objects.exists())
        self.assertEqual(HikingUploadSession.objects.count(), 3)

    def test_interrupted_variant_and_package_recovery(self):
        activity, _, _, images = self.activity_fixture()
        self.storage.fail_path = "thumb.jpg"
        self.prepare_images(images[:1])
        asset = images[0].photo_asset
        asset.refresh_from_db()
        self.assertEqual(asset.state, "retry_wait")
        self.assertTrue(asset.display)
        self.assertIsNone(asset.thumbnail)
        self.storage.fail_path = None
        asset.next_at = timezone.now()
        asset.save(update_fields=["next_at"])
        with patch.object(self.storage, "put_object", wraps=self.storage.put_object) as put:
            render_photo(asset.pk)
            render_photo(asset.pk)
            self.assertEqual(put.call_count, 1)
            self.assertTrue(put.call_args.args[0].endswith("thumb.jpg"))
        self.prepare_images(images[1:])
        preview = self.data(self.preview(activity_id=str(activity.uuid), source_revision=1), 200)
        task = self.data(self.publish(preview), 202)
        job = RoutePublicationJob.objects.get()
        self.storage.fail_path = "offline/manifest.json"
        process_job(job.pk)
        job.refresh_from_db()
        self.assertEqual(job.state, "retry_wait")
        self.assertFalse(Route.objects.exists())
        self.storage.fail_path = None
        RoutePublicationJob.objects.update(next_at=timezone.now())
        route = self.finish_job(task)
        self.assertEqual(route["version_no"], 1)
        self.assertEqual(Route.objects.count(), 1)

    def test_full_snapshot_and_unlocated_photo_crop(self):
        activity, _, _, images = self.activity_fixture()
        revision = activity.revisions.get()
        manifest = revision.manifest
        for _ in range(99):
            manifest["waypoints"].append({**manifest["waypoints"][0], "waypoint_id": str(uuid4())})
        for _ in range(11):
            image = self.upload(activity, self.storage.objects[images[0].final_key],
                                HikingUploadSession.Purpose.PHOTO, "image/jpeg", "jpg")
            images.append(image)
            HikingRevisionFile.objects.create(revision=revision, upload=image)
            manifest["attachments"].append({
                "attachment_id": str(uuid4()), "file_id": str(image.file_uuid), "role": "activity_photo",
            })
        revision.save(update_fields=["manifest"])
        source = {"activity_id": str(activity.uuid), "source_revision": 1}
        self.assertEqual(self.preview(**source, trim_start_m=10).json()["msg"], "ROUTE_PHOTO_POSITION_REQUIRED")
        preview = self.data(self.preview(**source), 200)
        self.assertEqual(len(preview["waypoints"]), 101)
        self.assertEqual(len(preview["photos"]), 13)
        self.prepare_images(images)
        route = self.finish_job(self.data(self.publish(preview), 202))
        self.assertEqual(len(route["photos"]), 11)
        self.assertEqual(sum(len(item["photos"]) for item in route["waypoints"]), 2)
        self.assertEqual(len(self.assert_manifest(route)[0]["files"]), 28)

    def test_reuse_across_version_and_source_change(self):
        activity, _, _, images = self.activity_fixture()
        self.prepare_images(images)
        source = {"activity_id": str(activity.uuid), "source_revision": 1}
        old = self.finish_job(self.data(self.publish(self.data(self.preview(**source), 200)), 202))
        preview = self.data(self.preview(**source, route_id=old["id"], expected_version_id=old["version_id"]), 200)
        task = self.data(self.publish(preview), 202)
        new = self.finish_job(task)
        self.assertEqual(new["version_no"], 2)
        versions = Route.objects.get().versions.order_by("version_no")
        keys = [set(v.offline_files.filter(role="photo").values_list("final_key", flat=True)) for v in versions]
        self.assertEqual(keys[0], keys[1])
        self.assertEqual(len(keys[1]), 2)
        preview = self.data(self.preview(**source, route_id=old["id"], expected_version_id=new["version_id"]), 200)
        task = self.data(self.publish(preview), 202)
        job = RoutePublicationJob.objects.get(uuid=task["job_id"])
        HikingActivity.objects.filter(pk=activity.pk).update(sync_revision=2)
        process_job(job.pk)
        job.refresh_from_db()
        self.assertEqual(job.state, "needs_review")
        self.assertEqual(Route.objects.get().published_version.version_no, 2)

    def test_t069_read_only_inventory_excludes_recovered_and_pending(self):
        from datetime import timedelta
        from .management.commands.audit_route_inventory import inspect_inventory
        from .models import RouteVersionFile
        older = self.data(self.publish(self.data(self.preview(), 200)), 200)
        self.data(self.publish(self.data(self.preview(
            route_id=older["id"], expected_version_id=older["version_id"],
            gpx='<gpx><trk><trkseg><trkpt lon="114.1" lat="27"/><trkpt lon="114.2" lat="27"/></trkseg></trk></gpx>',
        ), 200)), 200)
        track = RouteVersionFile.objects.get(version__uuid=older["version_id"], role="track")
        _, _, _, images = self.activity_fixture()
        image = images[0]
        image.file = None
        image.ready_at = None
        image.save()
        recovered, orphan = (track.final_key.replace(track.sha256, char * 64) for char in ("a", "b"))
        objects = [{"bucket":track.bucket,"key":key,"version":"v1"} for key in (
            track.final_key,image.final_key,"unknown/stage",recovered,orphan)]
        now = timezone.now()
        with patch.object(self.storage,"delete_object") as delete:
            first=inspect_inventory(objects, now=now)
            self.assertEqual([r["result"] for r in first["rows"]], ["protected"] * 3 + ["grace"] * 2)
            ManagedFile.objects.create(user=self.author,object_key=recovered,original_name="track.geojson")
            second=inspect_inventory(objects,first,now=now+timedelta(days=8))
            self.assertEqual([r["result"] for r in second["rows"]], ["protected"] * 4 + ["review_only"])
            self.assertNotIn(orphan,json.dumps(second))
            delete.assert_not_called()

    def test_deleted_activity_keeps_published_files_and_removes_only_unreferenced_variants(self):
        from datetime import timedelta

        from hiking_records.photo_assets import collect_unreferenced_photos
        activity, _, _, images = self.activity_fixture()
        self.prepare_images(images)
        preview = self.data(self.preview(activity_id=str(activity.uuid), source_revision=1, trim_start_m=90), 200)
        route = self.finish_job(self.data(self.publish(preview), 202))
        activity.deleted_at = timezone.now()
        activity.save(update_fields=["deleted_at"])
        collect_unreferenced_photos()
        for image in images:
            image.photo_asset.refresh_from_db()
            self.assertEqual(image.photo_asset.state, "ready")
        activity.deleted_at -= timedelta(days=8)
        activity.save(update_fields=["deleted_at"])
        collect_unreferenced_photos()
        for image, state in zip(images, ("retired", "ready")):
            image.photo_asset.refresh_from_db()
            self.assertEqual(image.photo_asset.state, state)
            self.assertIn(image.final_key, self.storage.objects)
        self.assertEqual(len(self.assert_manifest(route)[0]["files"]), 4)

    def test_worker_lease_and_broker_recovery(self):
        from .tasks import recover_publications
        activity, _, _, images = self.activity_fixture()
        self.prepare_images(images)
        preview = self.data(self.preview(activity_id=str(activity.uuid), source_revision=1), 200)
        task = self.data(self.publish(preview), 202)
        job = RoutePublicationJob.objects.get()
        from datetime import timedelta
        RoutePublicationJob.objects.update(state="building", next_at=timezone.now() + timedelta(minutes=2), token=uuid4())
        process_job(job.pk)
        self.assertFalse(Route.objects.exists())
        with patch("hiking_routes.tasks.execute_publication.delay") as enqueue:
            recover_publications()
            enqueue.assert_not_called()
            RoutePublicationJob.objects.update(next_at=timezone.now())
            recover_publications()
            enqueue.assert_called_once_with(job.pk)
        self.finish_job(task)
        process_job(job.pk)
        self.assertEqual(Route.objects.count(), 1)

    def test_snapshot_preview_resolves_owned_ready_revision_and_returns_publishable_hash(self):
        snap, revision, images, body = self.snapshot_request()
        params = {k: v for k, v in body.items() if k not in ("scope_schema", "scope_hash")}
        self.assertEqual(self.preview(self.other, **params).status_code, 404)
        self.assertEqual(self.preview(**params).status_code, 409)
        self.assertEqual(self.preview(**params, source_revision=1).status_code, 400)
        snap.state, snap.revision, snap.ready_count = "ready", revision, 2
        snap.save(update_fields=["state", "revision", "ready_count"])
        HikingActivity.objects.filter(pk=snap.activity_id).update(sync_revision=revision.revision)
        self.prepare_images(images)
        preview = self.data(self.preview(**params), 200)
        self.assertEqual(preview["snapshot_id"], body["snapshot_id"])
        self.assertEqual(preview["destination_revision"], self.destination.revision)
        self.assertEqual(preview["source_revision"], revision.revision)
        self.assertEqual(preview["public_photos"], 2)
        self.assertEqual(preview["hidden_photos"], 0)
        self.assertEqual(preview["scope_schema"], 1)
        stored = self.data(self.client.get(BASE + "route-previews/" + preview["preview_id"] + "/"))
        self.assertEqual(stored["scope_hash"], preview["scope_hash"])
        body.update(scope_hash=preview["scope_hash"], destination_revision=preview["destination_revision"])
        reply = self.client.post(BASE + "route-publications/", body, format="json", HTTP_IDEMPOTENCY_KEY="snapshot")
        route = self.finish_job(self.data(reply, 202))
        self.assertEqual(len(route["waypoints"]), 2)

    def test_sender_preview_identity_is_only_a_published_rendered_pair(self):
        from .models import RouteVersionFile

        activity, _, _, images = self.activity_fixture()
        self.prepare_images(images)
        preview = self.data(self.preview(activity_id=str(activity.uuid), source_revision=1), 200)
        route = self.finish_job(self.data(self.publish(preview), 202))
        path = BASE + "route-versions/" + route["version_id"] + "/"
        records = RouteVersionFile.objects.filter(version__uuid=route["version_id"])
        with patch.object(self.storage, "sign_url") as sign:
            response = self.anonymous.get(path)
            detail = self.data(response)
            photos = detail["photos"] + [photo for point in detail["waypoints"] for photo in point["photos"]]
            self.assertTrue(photos)
            for photo in photos:
                display = records.get(uuid=photo["file_id"])
                thumb = records.get(uuid=photo["thumbnail_file_id"])
                self.assertEqual((photo["display_sha256"], photo["display_size"]), (display.sha256, display.size))
                self.assertEqual((photo["thumbnail_sha256"], photo["thumbnail_size"]), (thumb.sha256, thumb.size))
                self.assertIn(thumb.sha256, [p["thumbnail_sha256"] for p in preview["photos"]])
                self.assertNotIn(images[0].sha256, str(photo))
            tag = response["ETag"]
            self.assertEqual(self.anonymous.get(path, HTTP_IF_NONE_MATCH=tag).status_code, 304)
            records.filter(role="thumbnail").update(final_key=images[0].final_key)
            invalid = self.anonymous.get(path, HTTP_IF_NONE_MATCH=tag)
            self.assertEqual(invalid.status_code, 200)
            self.assertNotIn(b"thumbnail_sha256", invalid.content)
            self.assertNotIn(b"display_sha256", invalid.content)
            sign.assert_not_called()

    def test_hk31_batch_never_signs_private_source_or_rebound_id(self):
        from .models import RouteVersionFile

        first = self.data(self.publish(self.data(self.preview(), 200)), 200)
        url = BASE + "route-versions/" + first["version_id"] + "/file-links/"
        records = RouteVersionFile.objects.filter(version__uuid=first["version_id"])
        track, points = records.get(role="track"), records.get(role="waypoints")
        valid = points.final_key
        for replaced in ("source", "identity"):
            if replaced == "source":
                points.final_key = "hiking/test/private/activities/example/track.json.gz"
            else:
                points.final_key = valid
                points.uuid = uuid4()
            points.save(update_fields=["final_key", "uuid"])
            with patch.object(self.storage, "sign_url") as sign:
                reply = self.anonymous.post(url, {"file_ids": [str(track.uuid), str(points.uuid)]}, format="json")
                self.assertEqual(reply.status_code, 404)
                self.assertEqual(reply["Cache-Control"], "private, no-store")
                self.assertNotIn(b"https://", reply.content)
                self.assertNotIn(b"private/activities/", reply.content)
                sign.assert_not_called()

    def test_version_links_accept_only_unique_files_from_visible_version(self):
        first = self.data(self.publish(self.data(self.preview(), 200)), 200)
        second = self.data(self.publish(self.data(self.preview(), 200)), 200)
        def ids(route):
            return [item["file_id"] for item in self.assert_manifest(route)[0]["files"]]
        files, other = ids(first), ids(second)
        url = BASE + "route-versions/" + first["version_id"] + "/file-links/"
        def send(batch, **extra):
            return self.anonymous.post(url, {"file_ids": batch, **extra}, format="json")
        reply = send(files[::-1])
        links = self.data(reply)["files"]
        self.assertEqual([item["file_id"] for item in links], files[::-1])
        self.assertEqual(reply["Cache-Control"], "private, no-store")
        self.assertTrue(all({"file_id", "url", "expires_at", "size", "sha256"} <= item.keys() for item in links))
        self.assertEqual(send([files[0], other[0]]).status_code, 404)
        self.assertEqual(send([], route_id=first["id"]).status_code, 400)
        self.assertEqual(send(files, activity_id=str(uuid4())).status_code, 400)
        self.assertEqual(send([files[0], files[0]]).status_code, 400)
        self.assertEqual(send([str(uuid4()) for _ in range(51)]).status_code, 400)
        self.assertEqual(send([str(uuid4()) for _ in range(50)]).status_code, 404)
        self.assertEqual(self.client.post(BASE + f"routes/{first['id']}/withdraw/", {}, format="json").status_code, 204)
        self.assertEqual(send(files).status_code, 404)

    def test_crop_five_markers_eight_photos_including_located_review_and_album(self):
        activity, points, attachments, images = self.activity_fixture()
        revision = activity.revisions.get()
        manifest = revision.manifest
        for i in range(3):
            manifest["waypoints"].append(dict(manifest["waypoints"][1], waypoint_id=str(uuid4()),
                                                lon=114.0102 + i * .0005, name=f"景点{i}"))
        # Two photos on the first point, one on the second, five independent photos.
        for i, offset in enumerate([None, 15000, 120000, 91000, 140000, 90000], start=2):
            image = self.upload(activity, self.storage.objects[images[0].final_key],
                                HikingUploadSession.Purpose.PHOTO, "image/jpeg", "jpg")
            HikingRevisionFile.objects.create(revision=revision, upload=image)
            images.append(image)
            attachments.append(str(uuid4()))
            item = {"attachment_id": attachments[i], "file_id": str(image.file_uuid)}
            if offset is None:
                item.update(role="waypoint_photo", waypoint_id=points[0])
            else:
                item.update(role="review_photo" if i == 4 else "activity_photo",
                            segment_id="0", offset_mm=offset)
            manifest["attachments"].append(item)
        manifest["review"] = {"notes": "PRIVATE_REVIEW", "photo_attachment_ids": [attachments[4]]}
        revision.save(update_fields=["manifest"])
        source = {"activity_id": str(activity.uuid), "source_revision": 1}
        preview = self.data(self.preview(**source, trim_start_m=90), 200)
        self.assertEqual((preview["public_waypoints"], preview["public_photos"]), (4, 5))
        self.assertEqual((preview["hidden_waypoints"], preview["hidden_photos"]), (1, 3))
        self.assertEqual([item["id"] for item in preview["photos"]],
                         [attachments[i] for i in (7, 5, 4, 6, 1)])
        self.assertAlmostEqual(preview["waypoints"][0]["distance_from_start_m"], 69, delta=2)
        # Hidden variants need not exist and can never be bound into this version.
        self.prepare_images([images[i] for i in (1, 4, 5, 6, 7)])
        route = self.finish_job(self.data(self.publish(preview), 202))
        offline, files = self.assert_manifest(route)
        self.assertEqual(len(offline["files"]), 12)
        self.assertEqual(len(route["photos"]), 4)
        self.assertEqual(len(route["waypoints"]), 4)
        self.assertEqual(len(route["waypoints"][0]["photos"]), 1)
        public = json.loads(files["waypoints.json"])
        self.assertEqual(public["photos"], route["photos"])
        self.assertEqual(public["waypoints"], route["waypoints"])
        for private in ("PRIVATE_REVIEW", "offset_mm", "裁去起点", *attachments):
            self.assertNotIn(private, json.dumps([offline, public, route], ensure_ascii=False))

    def test_status_without_storage_and_throttled_retry(self):
        activity, _, _, images = self.activity_fixture()
        self.prepare_images(images)
        preview = self.data(self.preview(activity_id=str(activity.uuid), source_revision=1), 200)
        key = str(uuid4())
        tasks = [self.data(self.publish(preview, key=key), 202) for _ in range(10)]
        self.assertEqual(len({task["job_id"] for task in tasks}), 1)
        job = RoutePublicationJob.objects.get()
        with patch("hiking_routes.publication._prepare_assets", side_effect=APIError("THROTTLED", status_code=429)):
            process_job(job.pk)
        job.refresh_from_db()
        self.assertEqual(job.state, "retry_wait")
        self.assertGreater(job.next_at, timezone.now())
        RoutePublicationJob.objects.update(next_at=timezone.now())
        self.finish_job(tasks[0])
        url = BASE + "route-publications/by-key/"
        with patch("hiking_routes.geo_store.load", side_effect=AssertionError("geometry read")), \
                patch.object(self.storage, "get_object") as read, patch.object(self.storage, "put_object") as write:
            receipts = [self.data(self.client.get(url, HTTP_IDEMPOTENCY_KEY=key)) for _ in range(20)]
            read.assert_not_called()
            write.assert_not_called()
        self.assertEqual({row["seq"] for row in receipts}, {receipts[0]["seq"]})
        self.assertIsNone(receipts[0]["retry_after_s"])
        self.assertEqual(Route.objects.count(), 1)

    def test_overdue_publication_only_reports_delay_after_upload(self):
        from datetime import timedelta
        _, _, _, body = self.snapshot_request()
        self.data(self.client.post(BASE + "route-publications/", body, format="json",
                                   HTTP_IDEMPOTENCY_KEY=str(uuid4())), 202)
        job = RoutePublicationJob.objects.get()
        job.progress = {"uploaded": 1, "total": 1}
        self.assertFalse(job_data(job)["processing_delayed"])
        job.next_at = timezone.now() - timedelta(minutes=3)
        self.assertTrue(job_data(job)["processing_delayed"])
        job.progress["uploaded"] = 0
        self.assertFalse(job_data(job)["processing_delayed"])

    def test_corrupted_pending_file_waits_for_same_hash_repair(self):
        from .publication_jobs import wake_activity
        snapshot, revision, images, body = self.snapshot_request()
        task = self.data(self.client.post(BASE + "route-publications/", body, format="json",
                                          HTTP_IDEMPOTENCY_KEY=str(uuid4())), 202)
        snapshot.state, snapshot.error_code = "blocked", "FILE_VERIFICATION_FAILED"
        snapshot.save()
        job = RoutePublicationJob.objects.get()
        process_job(job.pk)
        job.refresh_from_db()
        self.assertEqual(job.state, "waiting_source")
        self.assertEqual(job.error_code, "FILE_VERIFICATION_FAILED")
        self.assertFalse(Route.objects.exists())
        self.prepare_images(images)
        snapshot.activity.sync_revision = 1
        snapshot.activity.save(update_fields=["sync_revision"])
        snapshot.state, snapshot.revision, snapshot.error_code = "ready", revision, ""
        snapshot.save()
        wake_activity(snapshot.activity_id)
        self.finish_job(task)
        self.assertEqual(Route.objects.count(), 1)

    def test_destination_change_interrupts_wait_without_waiting_for_phone(self):
        snapshot, _, _, body = self.snapshot_request()
        self.data(self.client.post(BASE + "route-publications/", body, format="json",
                                   HTTP_IDEMPOTENCY_KEY=str(uuid4())), 202)
        self.destination.revision += 1
        self.destination.save(update_fields=["revision"])
        job = RoutePublicationJob.objects.get(snapshot=snapshot)
        process_job(job.pk)
        job.refresh_from_db()
        response = job_data(job)
        self.assertEqual(response["state"], "needs_review")
        self.assertTrue(response["error"]["requires_action"])
        self.assertEqual(response["error"]["diff"], ["destination"])
        self.assertTrue(response["error"]["request_id"].endswith(f"-{job.seq}"))
        self.assertFalse(Route.objects.exists())

    def test_active_queue_cursor_survives_previous_page_cancellation(self):
        url = BASE + "route-publications/"
        ids = []
        for _ in range(3):
            activity, _, _, _ = self.activity_fixture(cursor=len(ids) + 1)
            preview = self.data(self.preview(activity_id=str(activity.uuid), source_revision=1), 200)
            ids.append(self.data(self.publish(preview), 202)["job_id"])
        params = {"limit": 1, "active": 1}
        page = self.data(self.client.get(url, params))
        self.assertEqual(page["items"][0]["job_id"], ids[-1])
        self.data(self.client.post(url + ids[-1] + "/cancel/"))
        params["cursor"] = page["next_cursor"]
        self.assertEqual(self.other.get(url, params).status_code, 400)
        self.assertEqual(self.data(self.client.get(url, params))["items"][0]["job_id"], ids[1])

    def test_empty_album_publishes_without_waiting_for_media(self):
        activity, _, _, images = self.activity_fixture()
        revision = activity.revisions.get()
        revision.manifest.update(waypoints=[], attachments=[])
        revision.save(update_fields=["manifest"])
        revision.revision_files.filter(upload__in=images).delete()
        preview = self.data(self.preview(activity_id=str(activity.uuid), source_revision=1), 200)
        job = self.data(self.publish(preview), 202)
        self.assertEqual(job["progress"]["total"], 0)
        route = self.finish_job(job)
        self.assertEqual((route["photos"], route["waypoints"]), ([], []))
        self.assertEqual(len(self.assert_manifest(route)[0]["files"]), 2)

    def test_thousand_identified_photos_and_markers_publish_in_one_version(self):
        activity, _, _, images = self.activity_fixture()
        revision = activity.revisions.get()
        items = revision.manifest
        for i in range(2, 1000):
            image = self.upload(activity, self.storage.objects[images[0].final_key],
                                HikingUploadSession.Purpose.PHOTO, "image/jpeg", "jpg")
            images.append(image)
            marker = str(uuid4())
            items["waypoints"].append(dict(items["waypoints"][1], waypoint_id=marker, name=f"地点{i}"))
            items["attachments"].append({"attachment_id": str(uuid4()), "file_id": str(image.file_uuid),
                                         "waypoint_id": marker, "role": "waypoint_photo", "sort_order": i})
        revision.save(update_fields=["manifest"])
        HikingRevisionFile.objects.bulk_create(HikingRevisionFile(revision=revision, upload=i) for i in images[2:])
        self.prepare_images(images)
        preview = self.data(self.preview(activity_id=str(activity.uuid), source_revision=1), 200)
        self.assertEqual((preview["public_waypoints"], preview["public_photos"]), (1000, 1000))
        with patch("hiking_records.storage.read_original") as read, \
                patch("hiking_records.photo_assets.image_derivatives") as encode:
            route = self.finish_job(self.data(self.publish(preview), 202))
            read.assert_not_called()
            encode.assert_not_called()
        self.assertEqual(len(route["waypoints"]), 1000)
        self.assertEqual(len({point["photos"][0]["file_id"] for point in route["waypoints"]}), 1000)
        version = Route.objects.get().versions.get()
        self.assertEqual(version.offline_files.count(), 2003)
        self.assertEqual(version.offline_files.filter(role="photo").values("final_key").distinct().count(), 1000)

    def test_unlocated_confirmation_is_exact_and_never_overrides_privacy_trim(self):
        activity, _, ids, images = self.activity_fixture()
        revision = activity.revisions.get()
        attachments = revision.manifest["attachments"]
        for role in ("activity_photo", "review_photo", "activity_photo"):
            image = self.upload(activity, self.storage.objects[images[0].final_key],
                                HikingUploadSession.Purpose.PHOTO, "image/jpeg", "jpg")
            HikingRevisionFile.objects.create(revision=revision, upload=image)
            images.append(image)
            ids.append(str(uuid4()))
            attachments.append({"attachment_id": ids[-1], "file_id": str(image.file_uuid), "role": role})
        attachments[-1].update(segment_id="0", offset_mm=5000)
        revision.save(update_fields=["manifest"])
        source = {"activity_id": str(activity.uuid), "source_revision": 1}
        untouched = self.data(self.preview(**source), 200)
        self.assertEqual((untouched["public_photos"], untouched["hidden_photos"]), (5, 0))
        self.assertEqual(self.preview(**source, confirmed_unlocated_photo_ids=ids[2:4]).status_code, 422)
        source["trim_start_m"] = 90
        self.assertEqual(self.preview(**source).json()["msg"], "ROUTE_PHOTO_POSITION_REQUIRED")
        for invalid in ([ids[2]], [*ids[2:4], ids[0]], ids[2:], [ids[3], str(uuid4())]):
            with self.subTest(invalid=invalid):
                response = self.preview(**source, confirmed_unlocated_photo_ids=invalid)
                self.assertEqual(response.status_code, 422)
                self.assertEqual(response.json()["msg"], "ROUTE_PHOTO_CONFIRMATION_MISMATCH")
        self.assertEqual(self.preview(**source, confirmed_unlocated_photo_ids=[ids[2], ids[2]]).status_code, 400)
        preview = self.data(self.preview(**source, confirmed_unlocated_photo_ids=ids[2:4]), 200)
        self.assertEqual({p["id"] for p in preview["photos"]}, set(ids[1:4]))
        self.assertEqual((preview["hidden_waypoints"], preview["hidden_photos"]), (1, 2))
        self.prepare_images(images[1:4])
        route = self.finish_job(self.data(self.publish(preview), 202))
        offline, files = self.assert_manifest(route)
        self.assertEqual(len(route["photos"]), 2)
        self.assertEqual(len(route["waypoints"]), 1)
        self.assertEqual(len(offline["files"]), 8)
        public = json.dumps([route, offline, json.loads(files["waypoints.json"])])
        for secret in ["confirmed_unlocated_photo_ids", *ids]:
            self.assertNotIn(secret, public)

    def test_pending_unlocated_consent_checked_before_acceptance_and_bound_to_scope(self):
        from .snapshot_publication import confirmation_hash
        snapshot, revision, images, body = self.snapshot_request()
        for manifest in (snapshot.manifest, revision.manifest):
            for item in manifest["attachments"]:
                item.update(role="activity_photo", waypoint_id=None)
        snapshot.save()
        revision.save()
        ids = [item["attachment_id"] for item in snapshot.manifest["attachments"]]
        body.update(trim_start_m=90)
        payload = {
            "waypoints": [dict(revision.manifest["waypoints"][1], id=revision.manifest["waypoints"][1]["waypoint_id"])],
            "photos": [{"id": uid} for uid in ids],
        }
        key = str(uuid4())
        def submit(data):
            return self.client.post(BASE + "route-publications/", data, format="json", HTTP_IDEMPOTENCY_KEY=key)
        self.assertEqual(submit(body).json()["msg"], "ROUTE_PHOTO_POSITION_REQUIRED")
        self.assertEqual(submit({**body, "confirmed_unlocated_photo_ids": ids[:1]}).status_code, 422)
        self.assertFalse(RoutePublicationJob.objects.exists())
        without = confirmation_hash(body, snapshot.manifest, payload)
        body["confirmed_unlocated_photo_ids"] = [uid.upper() for uid in ids[::-1]]
        body["scope_hash"] = confirmation_hash(body, snapshot.manifest, payload)
        self.assertNotEqual(body["scope_hash"], without)
        task = self.data(submit(body), 202)
        body["confirmed_unlocated_photo_ids"] = ids
        self.assertEqual(self.data(submit(body), 202)["job_id"], task["job_id"])
        self.assertEqual(submit({**body, "confirmed_unlocated_photo_ids": []}).status_code, 409)
        self.assertFalse(Route.objects.exists())
        snapshot.activity.sync_revision = 1
        snapshot.activity.save(update_fields=["sync_revision"])
        snapshot.revision, snapshot.state, snapshot.ready_count = revision, "ready", 2
        snapshot.save()
        self.prepare_images(images)
        route = self.finish_job(task)
        self.assertEqual((len(route["waypoints"]), len(route["photos"])), (1, 2))
        self.assertEqual(RoutePublicationJob.objects.count(), 1)
