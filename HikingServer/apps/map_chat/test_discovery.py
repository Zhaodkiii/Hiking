from datetime import timedelta
from unittest.mock import patch

from django.db.models import F, Func, Value
from django.test import TestCase
from django.utils.timezone import now

from hiking_routes.geo_store import PublicTrace
from hiking_routes.models import DestinationBoundary, Route, RouteVersion

from .core import name
from .models import Block
from hiking_plans.models import Plan
from .sharing import CACHE
from .test_chat import Base, uid

ROOT = "plan-live/"
NEAR = "avatar-shares/nearby/?lat=27.45&lon=114.14"


class DiscoveryTests(Base, TestCase):
    def setUp(self):
        super().setUp()
        self.team = self.live_plan(title="日出队")
        self.pid = self.team["plan_id"]
        self.detail = ROOT + self.pid + "/"
        self.join = dict(plan_id=self.pid, via_map=True, action="apply")
        self.show = dict(action="map_visibility", map_visible=True)

    def share(self):
        path = "teams/" + self.pid + "/live/"
        rev = self.call(self.detail)["member_revision"]
        lease = self.call(
            path,
            dict(
                takeover=True,
                policy_version=1,
                client_session_id=uid(),
                member_revision=rev,
                itinerary_revision=1,
            ),
        )
        url = path + lease["session_id"] + "/"
        self.call(
            url,
            dict(
                generation=lease["generation"],
                seq="1",
                sampled_at=now().isoformat(),
                member_revision=rev,
                point=dict(lon=114.142, lat=27.452),
                accuracy_m=8,
            ),
            method="put",
        )
        return url

    def publish(self):
        if not self.dest.active_boundary_id:
            self.dest.active_boundary = DestinationBoundary.objects.create(
                destination=self.dest, revision=1, quality="verified", reason="test",
                geometry={"type": "Polygon", "coordinates": [
                    [[114, 27], [115, 27], [115, 28], [114, 28], [114, 27]]]})
            self.dest.save()
        path = self.r + "avatar-shares/"
        lease = self.call(path, dict(takeover=True, policy_version=1, client_session_id=uid(), boundary_revision=1))
        url = path + lease["session_id"] + "/"
        self.call(url, dict(generation=lease["generation"], seq="1", sampled_at=now().isoformat(),
                            point=dict(lon=114.141, lat=27.451), accuracy_band="good", boundary_revision=1),
                  method="put")
        return url

    def person(self):
        items = self.call(self.r + "avatar-shares/")["items"]
        self.assertEqual(len(items), 1)
        self.assertEqual(self.call(NEAR)["items"], [dict(room_id=str(self.room.uuid), avatar=items[0])])
        return items[0]

    def add_teammate(self):
        self.login(self.b)
        self.call(ROOT + "join/", dict(code=self.team["code"], action="apply"))
        self.login(self.a)
        req = self.call(self.detail)["requests"][0]
        self.call(self.detail, dict(action="approve", target_id=req["id"]))

    def test_locations_in_both_directions_without_public_sharing(self):
        self.add_teammate()
        positions = f"teams/{self.pid}/positions/"
        first = self.share()
        self.login(self.b)
        self.assertEqual([p["session_id"] for p in self.call(positions)["items"]], [first.split("/")[-2]])
        second = self.share()
        self.login(self.a)
        self.assertIn(second.split("/")[-2], [p["session_id"] for p in self.call(positions)["items"]])
        self.call(first, method="delete")
        self.login(self.b)
        self.assertNotIn(first.split("/")[-2], [p["session_id"] for p in self.call(positions)["items"]])
        self.login(self.c)
        self.call(positions, status=403)

    @patch("hiking_records.live.bucket_for_upload")
    def test_team_live_scope_and_revocation(self, bucket):
        bucket.return_value.sign_url.return_value = "https://oss.example/file"
        self.add_teammate()
        team_url = self.share()
        sid = team_url.split("/")[-2]
        avatar = self.publish().split("/")[-2]
        activity_id = uid()
        write = f"/api/v1/hiking/activities/{activity_id}/live/"
        read = f"/api/v1/hiking/live/{sid}/"
        public = f"/api/v1/hiking/live/{avatar}/"
        def get(path):
            return self.api.get(path).json()["data"]
        blob = dict(size=14, sha="a"*64, md5="eHh4eHh4eHh4eHh4eHh4eA==")
        body = dict(team_session=sid, markers=blob, track=blob)
        stats = dict(status="recording", distance=56, seconds=100, ascent=12, altitude=20,
                     count=1, route="金顶", reference=uid(), photos=[uid()])
        self.login(self.b)
        self.assertFalse(get(read)["available"])
        self.assertEqual(self.api.post(write, body, format="json").status_code, 403)
        self.login(self.a)
        self.assertEqual(self.api.post(write, dict(body, session=sid), format="json").status_code, 403)
        def publish():
            grant = self.api.post(write, body, format="json")
            self.assertEqual(grant.status_code, 200, grant.content)
            commit = dict(body, summary=stats, receipt=grant.json()["data"]["receipt"])
            self.assertEqual(self.api.post(write, commit, format="json").status_code, 200)
            return commit
        publish()
        from hiking_records.test_activity_api import ready_photo
        photo = ready_photo(self.a, activity_id)
        stats["photos"] = [str(photo.file_uuid)]
        committed = publish()
        photo_path = read + "photos/" + str(photo.file_uuid) + "/"
        self.assertEqual(self.api.post(write, dict(committed, session=avatar), format="json").status_code, 400)
        self.login(self.b)
        info = get(read)
        with patch("hiking_records.live.sign_get", return_value="https://oss.example/preview"):
            self.assertEqual(get(photo_path)["url"], "https://oss.example/preview")
        self.assertEqual(info["summary"], dict(stats, photos=1))
        self.assertEqual(info["markers"]["sha"], blob["sha"])
        self.assertEqual(info["track"]["size"], 14)
        self.assertFalse(get(public)["available"])
        self.login(self.c)
        self.assertFalse(get(read)["available"])
        self.assertEqual(self.api.get(photo_path).status_code, 404)
        self.login(self.a)
        body["session"] = avatar
        publish()
        self.login(self.b)
        self.assertTrue(get(public)["available"] and get(read)["available"])
        self.login(self.a)
        self.api.delete(write + "?scope=team")
        self.login(self.b)
        self.assertTrue(get(public)["available"])
        self.assertFalse(get(read)["available"])
        self.login(self.a)
        publish()
        self.api.delete(write + "?scope=avatar")
        self.login(self.b)
        self.assertFalse(get(public)["available"])
        self.assertTrue(get(read)["available"])
        self.call(self.detail, dict(action="leave"))
        self.assertFalse(get(read)["available"])
        self.assertEqual(self.api.get(photo_path).status_code, 404)
        self.login(self.a)
        self.call(team_url, method="delete")
        self.assertEqual(self.api.post(write, body, format="json").status_code, 403)

    def test_team_location_is_never_a_public_person(self):
        self.share()
        self.call(self.detail, self.show)
        self.login(self.b)
        self.assertFalse(self.call(NEAR)["items"])
        self.call(self.r + "avatar-shares/", status=409)
        self.login(self.a)
        url = self.publish()
        self.login(self.b)
        person = self.person()
        self.assertEqual(person["center"], dict(lon=114.141, lat=27.451))
        self.assertEqual(person["team"]["role"], "leader")
        self.assertNotIn("room_id", person["team"])
        self.assertNotIn("member_id", person["team"])
        self.login(self.a)
        self.call(url, method="delete")
        self.login(self.b)
        self.assertFalse(self.call(NEAR)["items"])

    def test_existing_lease_recovers_after_server_upgrade_without_publishing(self):
        url = self.share()
        key = "im:lease:" + url.split("/")[-2]
        lease = CACHE.get(key)
        lease.pop("map_nonce")
        CACHE.set(key, lease, 120)
        self.call(self.detail, self.show, status=409)
        revision = self.call(self.detail)["member_revision"]

        def update(seq):
            self.call(
                url,
                dict(
                    generation=lease["reply"]["generation"],
                    seq=str(seq),
                    sampled_at=now().isoformat(),
                    member_revision=revision,
                    point=dict(lon=114.142, lat=27.452),
                    accuracy_m=8,
                ),
                method="put",
            )

        update(2)
        self.assertFalse(self.call(self.detail)["map_enabled"])
        self.assertTrue(self.call(self.detail, self.show)["map_visible"])
        update(3)
        self.assertTrue(self.call(self.detail)["map_visible"])
        self.call(url, method="delete")
        self.assertFalse(self.call(self.detail)["map_enabled"])

    def test_visibility_private_team_application_withdraw_and_approval(self):
        self.assertFalse(self.team["map_visible"])
        self.call(self.detail, self.show, status=409)
        self.share()
        self.publish()
        self.login(self.b)
        self.assertNotIn("team", self.person())
        self.call(ROOT + "join/", self.join, status=404)
        self.login(self.a)
        self.assertTrue(self.call(self.detail, self.show)["map_visible"])
        self.assertFalse(self.call(NEAR)["items"])
        self.login(self.b)
        self.assertEqual(self.person()["team"], dict(plan_id=self.pid, title="日出队", leader_name=name(self.a),
                         count=1, max_people=20, role="leader", status="available"))
        self.call(ROOT + "join/", dict(plan_id=self.pid, action="apply"), status=400)
        self.call(ROOT + "join/", dict(code=self.team["code"], action="apply", via_map=True), status=400)
        self.assertEqual(self.call(ROOT + "join/", self.join)["status"], "pending")
        self.assertEqual(self.person()["team"]["status"], "pending")
        self.assertEqual(self.call(ROOT + "join/", dict(self.join, action="withdraw"))["status"], "available")
        self.call(ROOT + "join/", self.join)
        self.call(self.detail, status=403)
        self.login(self.a)
        req = self.call(self.detail, dict(action="revoke_code"))["requests"][0]
        self.call(self.detail, dict(action="approve", target_id=req["id"]))
        self.login(self.b)
        self.assertEqual(self.call(ROOT + "join/", dict(self.join, action="status"))["status"], "member")
        self.assertEqual(self.call(self.detail)["room_id"], self.team["room_id"])
        self.call(self.detail, self.show, status=403)
        link = self.person()["team"]
        self.assertEqual(link["status"], "member")
        self.assertEqual(link["room_id"], self.team["room_id"])
        self.assertEqual(link["count"], 2)
        self.assertTrue(link["member_id"])

    def test_rejection_on_person_card_is_only_visible_to_applicant(self):
        self.share()
        self.publish()
        self.call(self.detail, self.show)
        self.login(self.b)
        self.call(ROOT + "join/", self.join)
        self.login(self.a)
        req = self.call(self.detail)["requests"][0]
        self.call(self.detail, dict(action="reject", target_id=req["id"]))
        self.login(self.b)
        self.assertEqual(self.person()["team"]["status"], "rejected")
        self.login(self.c)
        self.assertEqual(self.person()["team"]["status"], "available")

    def test_public_member_and_private_teammate(self):
        self.login(self.b)
        self.call(ROOT + "join/", dict(code=self.team["code"], action="apply"))
        self.login(self.a)
        req = self.call(self.detail)["requests"][0]
        self.call(self.detail, dict(action="approve", target_id=req["id"]))
        self.share()
        self.call(self.detail, self.show)
        self.login(self.b)
        self.publish()
        self.login(self.c)
        self.assertEqual(self.person()["team"]["role"], "member")
        self.login(self.a)
        self.call(self.detail, dict(action="map_visibility", map_visible=False))
        self.assertEqual(self.person()["team"]["status"], "member")
        self.login(self.c)
        self.assertNotIn("team", self.person())

    def test_stop_after_live_lease_expires_revokes_disclosure(self):
        url = self.share()
        self.call(self.detail, self.show)
        self.publish()
        sid = url.split("/")[-2]
        CACHE.delete_many(["im:owner:team:" + str(self.a.pk), "im:lease:" + sid, "im:point:" + sid])
        self.login(self.b)
        self.assertIn("team", self.person())
        self.login(self.a)
        self.call(url, method="delete")
        self.login(self.b)
        self.assertNotIn("team", self.person())

    def test_blocked_or_invalid_search_and_takeover(self):
        self.share()
        self.call(self.detail, self.show)
        self.publish()
        self.login(self.b)
        for query in ["lat=nan&lon=1", "lat=91&lon=1", "lat=31", "lat=1&lon=181", "lat=1&lat=2&lon=1"]:
            self.call("avatar-shares/nearby/?" + query, status=400)
        Block.objects.create(actor=self.a, target=self.b)
        self.assertFalse(self.call(NEAR)["items"])
        self.call(ROOT + "join/", self.join, status=403)
        self.login(self.a)
        self.assertIsNotNone(Plan.objects.get().map_consent)
        self.share()
        self.assertTrue(self.call(self.detail)["map_visible"])
        self.call(self.detail, self.show)
        self.call(self.detail, dict(action="end"))
        self.assertIsNone(Plan.objects.get().map_consent)

    def test_transfer_clears_map_consent(self):
        self.login(self.b)
        self.call(ROOT + "join/", dict(code=self.team["code"], action="apply"))
        self.login(self.a)
        req = self.call(self.detail)["requests"][0]
        result = self.call(self.detail, dict(action="approve", target_id=req["id"]))
        target = next(m for m in result["members"] if m["role"] == "member")
        self.share()
        self.call(self.detail, self.show)
        self.call(self.detail, dict(action="transfer", target_id=target["id"]))
        self.login(self.b)
        self.assertFalse(self.call(self.detail, dict(action="accept_transfer"))["map_visible"])
        self.assertIsNone(Plan.objects.get().map_consent)

    def test_missing_validity_flag_checked_once_then_reused(self):
        route = Route.objects.create(destination=self.dest, status="published")
        version = RouteVersion.objects.create(
            route=route, title="环线", version_no=1, coverage="complete", primary_destination=self.dest,
            distance_m=2000, geometry={"type": "MultiLineString", "coordinates": [[[110, 30], [110, 31]]]},
        )
        route.published_version = version
        route.save()
        versions = RouteVersion.objects.filter(pk=version.pk)
        self.assertTrue(versions.filter(geometry__valid_route=True).exists())
        versions.update(geometry=Func(F("geometry"), Value("$.valid_route"), function="JSON_REMOVE"))
        self.assertTrue(versions.filter(geometry__valid_route__isnull=True).exists())
        result = self.call(self.detail, dict(action="publish", route_revision=0, route_version_id=str(version.uuid)))
        self.assertEqual(result["route_revision"], 1)
        self.assertTrue(versions.filter(geometry__valid_route=True).exists())
        with patch("hiking_routes.geo_store.load", side_effect=AssertionError("read full geometry")):
            self.assertEqual(self.call(self.detail)["route_version_id"], str(version.uuid))

    def test_preview_without_registered_track_cannot_be_published(self):
        route = Route.objects.create(destination=self.dest, status="published")
        version = RouteVersion.objects.create(
            route=route, title="环线", version_no=1, coverage="complete", primary_destination=self.dest,
            distance_m=2000, geometry=PublicTrace([[[110, 30], [110, 31], [110, 30]]], track=None),
        )
        route.published_version = version
        route.save()
        self.assertTrue(RouteVersion.objects.filter(pk=version.pk, geometry__valid_route=False).exists())
        self.call(self.detail, dict(action="publish", route_revision=0, route_version_id=str(version.uuid)), status=409)

    def test_partial_route_and_hidden_or_empty_geometry(self):
        route = Route.objects.create(destination=self.dest, status="published")

        def version(number, segments):
            v = RouteVersion.objects.create(
                route=route,
                title="分段",
                version_no=number,
                coverage="partial",
                primary_destination=self.dest,
                distance_m=1200,
                geometry=dict(type="MultiLineString", coordinates=segments),
            )
            route.published_version = v
            route.save()
            return str(v.uuid)

        for i, parts in enumerate([[], [[[110, 30]]], [[[110, 30], [110, 30]]]]):
            self.call(self.detail, dict(action="publish", route_revision=0, route_version_id=version(i + 1, parts)), status=409)
        vid = version(4, [[[110, 30], [110, 31]], [[111, 30], [111, 31]]])
        self.assertEqual(self.call(self.detail, dict(action="publish", route_revision=0, route_version_id=vid))["route_version_id"], vid)
        body = dict(action="publish", route_version_id=vid, route_revision=1)
        self.assertEqual(self.call(self.detail, body)["route_title"], "分段")
        self.share()
        self.call(self.detail, self.show)
        self.publish()
        self.login(self.b)
        self.assertEqual(self.person()["team"]["route_title"], "分段")
        route.status = "hidden"
        route.save()
        self.assertNotIn("route_title", self.person()["team"])
        self.login(self.a)
        self.assertNotIn("route_version_id", self.call(self.detail))
        self.call(self.detail, dict(body, route_revision=1), status=409)
