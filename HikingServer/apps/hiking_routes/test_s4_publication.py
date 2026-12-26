"""Exercise the actual mobile wire contract without reading or creating OSS objects."""
from unittest.mock import Mock, patch
from uuid import uuid4

from django.contrib.auth import get_user_model
from django.test import override_settings
from rest_framework.test import APIClient, APITestCase

from common.exceptions import APIError
from hiking_records.models import HikingActivity

from .geo_store import route_reference
from .models import Destination, Route, RouteVersion, RouteVersionFile
from .publication_files import sign_file
from .services import reassign

BASE = "/api/v1/hiking/"
GRANT = BASE + "route-file-uploads/"
PUBLISH = BASE + "route-publications/"


def uid():
    return str(uuid4())


@override_settings(ALIYUN_OSS_BUCKET="s4-test", HIKING_OSS_ENV="test")
class UserRoutePublicationTests(APITestCase):
    def setUp(self):
        self.author = get_user_model().objects.create_user("s4-author")
        self.client.force_authenticate(self.author)
        self.other = APIClient()
        self.other.force_authenticate(get_user_model().objects.create_user("s4-other"))
        self.destination = Destination.objects.create(
            name="武功山北线", region_code="CN-JX-PX", status=Destination.Status.PUBLISHED, revision=1,
        )
        self.bucket = Mock(spec=["sign_url"])
        self.bucket.sign_url.return_value = "https://s4-test.invalid/signed"
        for target in ("hiking_routes.publication_files.bucket_for_upload", "hiking_records.storage.bucket_for_upload"):
            patcher = patch(target, return_value=self.bucket)
            patcher.start()
            self.addCleanup(patcher.stop)
        self.key = uid()
        self.activity = HikingActivity.objects.create(
            owner=self.author, uuid=uuid4(), status="finished", sync_revision=1,
        )

    def data(self, response, status=200):
        self.assertEqual(response.status_code, status, response.content[:260])
        return response.json()["data"]

    def grant(self, files, route_id=None, version_id=None):
        inputs = {"route_id": route_id or uid(), "version_id": version_id or uid(), "files": files}
        return self.data(self.client.post(GRANT, inputs, format="json"), 201)["items"]

    def package(self, previous=None, photos=0):
        rid = previous["route_id"] if previous else uid()
        version = uid()
        paths = ["track.geojson", "waypoints.json", "offline/manifest.json"]
        refs = []
        for i in range(1, photos+1):
            paths += [f"photos/{i}/display.jpg", f"photos/{i}/thumb.jpg"]
        parts = [dict(path=path, size=123, file_id=uid(), sha256="f"*64,
                      content_md5="AAAAAAAAAAAAAAAAAAAAAA==") for path in paths]
        for i in range(photos):
            refs.append({"file_id": parts[3+2*i]["file_id"], "thumbnail_file_id": parts[4+2*i]["file_id"],
                         "sort_order": i+1})
        tokens = []
        for i in range(0, len(parts), 50):
            tokens.extend(item["token"] for item in self.grant(parts[i:i+50], rid, version))
        data = dict(route_id=rid, version_id=version, version_no=1, destination_id=str(self.destination.uuid),
                    title="山路", difficulty="easy", distance_m=4321, segments=[[[112, 25], [112.2, 25.3]]],
                    files=tokens, trim_start_m=100, trim_end_m=50, ascent_m=123,
                    elevation_profile=[[dict(distance_m=10, altitude_m=123)]],
                    waypoints=[dict(id=uid(), name="溪流", lon=112, lat=25, photos=refs[:1])], photos=refs[1:])
        if previous:
            data.update(version_no=previous["version_no"]+1, expected_version_id=previous["version_id"])
        return data

    def post(self, data, key=None, status=200, client=None):
        response = (client or self.client).post(PUBLISH, data, format="json", HTTP_IDEMPOTENCY_KEY=key or self.key)
        return self.data(response, status)

    def test_publish_is_one_transaction_and_never_loads_oss_or_queues(self):
        packet = self.package(photos=2)
        self.assertEqual(self.bucket.sign_url.call_count, 7)
        for call in self.bucket.sign_url.call_args_list:
            self.assertEqual(call.args[0], "PUT")
            headers = call.kwargs["headers"]
            self.assertEqual(headers["Content-Length"], "123")
            self.assertEqual(headers["x-oss-object-acl"], "private")
            self.assertEqual(headers["x-oss-forbid-overwrite"], "true")
            self.assertEqual(headers["Content-MD5"], "AAAAAAAAAAAAAAAAAAAAAA==")
        self.bucket.reset_mock()
        with patch("hiking_routes.geo_store.store", side_effect=AssertionError("remote write")), \
                patch("hiking_routes.geo_store.load", side_effect=AssertionError("remote read")):
            result = self.post(packet)
            self.assertEqual(result["geometry"]["coordinates"], packet["segments"])
            self.assertEqual(result["distance_m"], 4321)
            self.assertEqual(result["elevation_profile"], packet["elevation_profile"])
            self.assertEqual(result, self.post(packet))
            recovered = self.data(self.client.get(PUBLISH+"by-key/", HTTP_IDEMPOTENCY_KEY=self.key))
            self.assertEqual(recovered, result)
            self.assertEqual(RouteVersion.objects.count(), 1)
            self.assertEqual(RouteVersionFile.objects.count(), 7)
            public = self.data(APIClient().get(BASE+"route-versions/"+result["version_id"]+"/"))
            self.assertEqual(public["waypoints"][0]["photos"][0]["thumbnail_size"], 123)
            self.assertEqual(public["photos"][0]["display_sha256"], "f"*64)
            self.assertNotIn("trim", public)
            self.assertNotIn("source_activity_id", public)
            self.assertNotIn("files", public)
        self.bucket.sign_url.assert_not_called()

    def test_mobile_track_grants_use_original_upload_across_reassignments(self):
        packet = self.package()
        self.bucket.reset_mock()
        with patch("hiking_routes.geo_store.store", side_effect=AssertionError("remote write")), \
                patch("hiking_routes.geo_store.load", side_effect=AssertionError("remote read")):
            published = self.post(packet)
            track = RouteVersionFile.objects.get(role="track")
            expected = {"size": track.size, "sha256": track.sha256}
            preview = {"type": "MultiLineString", "coordinates": packet["segments"]}
            self.assertTrue(RouteVersion.objects.filter(geometry__valid_route=True).exists())
            moved = published
            for name in ("山口", "山脚"):
                place = Destination.objects.create(
                    name=name, region_code="CN-JX-PX", status=Destination.Status.PUBLISHED, revision=1,
                )
                current = Route.objects.get().published_version
                moved = reassign(current.route.uuid, self.author, {
                    "destination_id": place.uuid, "version_id": current.uuid, "reason": name,
                })
            self.assertNotEqual(moved["version_id"], published["version_id"])
            self.assertEqual(RouteVersionFile.objects.filter(role="track").count(), 1)
            detail = self.data(APIClient().get(BASE + "route-versions/" + moved["version_id"] + "/"))
            summary, = self.data(APIClient().get(BASE + "spatial-catalog/", {
                "routes": published["route_id"],
            }))["items"]
            for data in (published, moved, detail, summary):
                self.assertEqual(data["geometry_object"], expected)
                self.assertEqual(data["geometry"], preview)
                self.assertNotIn(track.final_key, str(data))
            self.bucket.sign_url.assert_not_called()
            versions = [published["version_id"], moved["version_id"]]
            links = self.data(APIClient().post(BASE + "geometry-links/", {
                "version_ids": versions,
            }, format="json"))["items"]
            self.assertEqual([item["version_id"] for item in links], versions)
            for item in links:
                self.assertEqual({key: item[key] for key in expected}, expected)
            self.assertEqual([call.args[:2] for call in self.bucket.sign_url.call_args_list],
                             [("GET", track.final_key)] * 2)

    def test_mobile_reference_cannot_point_at_another_version_or_object(self):
        self.post(self.package())
        version = RouteVersion.objects.get()
        track = version.geometry.track
        for key in (track["key"].replace(str(version.uuid), uid()),
                    track["key"].replace("track.geojson", "waypoints.json")):
            version.geometry.track = {**track, "key": key}
            with self.assertRaises(APIError):
                route_reference(version)

    def test_owner_and_revision_are_checked(self):
        data = self.package()
        data.update(activity_id=str(self.activity.uuid), source_revision=2)
        self.post(data, status=409)
        data["source_revision"] = 1
        self.post(data, client=self.other, status=403)
        self.activity.owner = get_user_model().objects.get(username="s4-other")
        self.activity.save()
        self.post(data, status=404)
        self.assertFalse(Route.objects.exists())

    def test_explicit_activity_and_trim_are_owner_only(self):
        data = self.package()
        data.update(activity_id=str(self.activity.uuid), source_revision=1)
        self.post(data)
        url = BASE+"me/routes/?activity_id="+data["activity_id"]
        item, = self.data(self.client.get(url))["items"]
        self.assertEqual(item["source_activity_id"], data["activity_id"])
        self.assertEqual(item["trim"], [100,50])
        self.assertFalse(self.data(self.other.get(url))["items"])

    def test_unmatched_activity_requires_synced_source(self):
        packet = self.package()
        del packet["destination_id"]
        self.post(packet, status=400)
        packet.update(activity_id=str(self.activity.uuid), source_revision=1)
        self.assertIsNone(self.post(packet)["destination_id"])

    def test_visibility_reuses_snapshot_and_enforces_ownership(self):
        packet = dict(self.package(), activity_id=str(self.activity.uuid), source_revision=1)
        item = self.post(packet)
        url = BASE + "routes/" + item["route_id"] + "/visibility/"
        data = dict(expected_version_id=item["version_id"], activity_id=packet["activity_id"], visibility="private")
        self.assertEqual(self.other.post(url, data, format="json").status_code, 404)
        self.assertEqual(self.client.post(url, dict(data, expected_version_id=uid()), format="json").status_code, 409)
        for state in ("private", "private", "public", "public"):
            data["visibility"] = state
            self.assertEqual(self.client.post(url, data, format="json").status_code, 204)
            self.assertEqual(Route.objects.get().status, "published" if state == "public" else "withdrawn")
        self.assertEqual(RouteVersion.objects.count(), 1)
        Route.objects.update(withdrawal_requires_operator=True, status="withdrawn")
        self.assertEqual(self.client.post(url, data, format="json").status_code, 403)

    def test_private_receipt_does_not_withdraw_another_owner_or_later_version(self):
        url = PUBLISH + "private-by-key/"
        first = self.post(self.package())
        self.assertEqual(self.other.post(url, HTTP_IDEMPOTENCY_KEY=self.key).status_code, 204)
        self.assertEqual(Route.objects.get().status, "published")
        second = self.post(self.package(first), key=uid())
        self.assertEqual(self.client.post(url, HTTP_IDEMPOTENCY_KEY=self.key).status_code, 409)
        self.assertEqual(str(Route.objects.get().published_version.uuid), second["version_id"])
        self.assertEqual(Route.objects.get().status, "published")

    def test_private_before_and_after_publication(self):
        url = PUBLISH + "private-by-key/"
        packet = self.package()
        self.assertEqual(self.client.post(url, HTTP_IDEMPOTENCY_KEY=self.key).status_code, 204)
        self.post(packet, status=409)
        self.key = uid()
        self.post(packet)
        for _ in range(2):
            self.assertEqual(self.client.post(url, HTTP_IDEMPOTENCY_KEY=self.key).status_code, 204)
        self.assertEqual(Route.objects.get().status, "withdrawn")
        self.assertEqual(self.client.get(BASE+"routes/"+str(Route.objects.get().uuid)+"/versions/1/offline-manifest/").status_code, 404)

    def test_cancel_and_publish_are_mutually_exclusive(self):
        cancel = PUBLISH+"cancel-by-key/"
        packet = self.package()
        for _ in range(2):
            self.assertEqual(self.client.post(cancel, HTTP_IDEMPOTENCY_KEY=self.key).status_code, 204)
        self.post(packet, status=409)
        self.assertFalse(Route.objects.exists())
        self.key = uid()
        self.post(packet)
        self.assertEqual(self.client.post(cancel, HTTP_IDEMPOTENCY_KEY=self.key).status_code, 409)
        self.post({**packet, "title":"另一标题"}, status=409)
        self.assertEqual(self.other.get(PUBLISH+"by-key/", HTTP_IDEMPOTENCY_KEY=self.key).status_code, 404)

    def test_owner_version_and_token_binding(self):
        data = self.package()
        self.post(dict(data, route_id=uid()), status=403)
        self.post(dict(data, version_id=uid()), status=403)
        self.post(dict(data, files=data["files"]+data["files"]), status=422)
        self.post(dict(data, files=data["files"][:-1]+["not-a-grant"]), status=422)
        with patch("django.core.signing.time.time", return_value=3_000_000_000):
            self.post(data, status=422)
        self.assertFalse(Route.objects.exists())

    def test_only_complete_anonymous_public_payload_is_accepted(self):
        data = self.package(photos=1)
        self.post(dict(data, files=data["files"][:-1]), status=422)
        self.post(dict(data, segments=[[[181,2],[0,0]]]), status=422)
        self.post(dict(data, waypoints=[]), status=422)
        self.post(dict(data, gpx_token="old"), status=400)
        self.post(dict(data, files=data["files"], preview_id=uid()), status=400)
        self.assertEqual(self.client.post(BASE+"route-previews/").status_code, 404)
        self.assertEqual(self.client.post(BASE+"route-gpx-uploads/").status_code, 404)
        self.assertFalse(Route.objects.exists())

    def test_invalid_file_paths_never_grant_private_object_urls(self):
        for path in ("../track.geojson", "track.gpx", "photos/0/display.jpg", "private", "photos/2/raw.jpg"):
            with self.subTest(path=path):
                part = dict(path=path, size=1, file_id=uid(), sha256="a"*64, content_md5="AAAAAAAAAAAAAAAAAAAAAA==")
                response = self.client.post(GRANT, {"route_id":uid(), "version_id":uid(), "files":[part]}, format="json")
                self.assertEqual(response.status_code, 422)
        self.bucket.sign_url.assert_not_called()

    def test_publish_new_version_and_withdraw(self):
        first = self.post(self.package())
        packet = self.package(first)
        self.post(dict(packet, expected_version_id=uid()), key=uid(), status=409)
        second = self.post(packet, key=uid())
        self.assertEqual(second["version_no"], 2)
        rid = second["route_id"]
        manifest = BASE+"routes/"+rid+"/versions/1/offline-manifest/"
        item = self.data(self.client.get(manifest))
        self.assertEqual(item["version_id"], first["version_id"])
        asset = RouteVersionFile.objects.get(uuid=item["manifest_file_id"])
        link = BASE+"route-versions/"+first["version_id"]+"/file-links/"
        query = {"file_ids":[str(asset.uuid)]}
        self.data(self.client.post(link, query, format="json"))
        other = BASE+"route-versions/"+second["version_id"]+"/file-links/"
        self.assertEqual(self.client.post(other, query, format="json").status_code, 404)
        asset.final_key = "hiking/test/private/secret"
        with self.assertRaises(APIError):
            sign_file(asset, asset.version)
        reply = self.client.post(BASE+"routes/"+rid+"/withdraw/",
                                 {"expected_version_id":second["version_id"]}, format="json")
        self.assertEqual(reply.status_code, 204)
        self.assertEqual(self.client.get(manifest).status_code, 404)
        self.assertEqual(self.client.post(link, query, format="json").status_code, 404)

    def test_1000_photos_are_references_only(self):
        data = self.package(photos=1000)
        self.post(data)
        self.assertEqual(RouteVersionFile.objects.count(), 2003)
