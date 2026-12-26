from datetime import timedelta
from unittest.mock import patch

from django.db.models import F, Func, Value
from django.test import TestCase
from django.utils.timezone import now

from hiking_routes.geo_store import PublicTrace
from hiking_routes.models import Route, RouteVersion

from .discovery import marker_key
from .models import Block
from hiking_plans.models import Plan
from .sharing import CACHE
from .test_chat import Base, uid

ROOT = "plan-live/"
NEAR = ROOT + "nearby/?lat=27.45&lon=114.14"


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
        self.login(self.b)
        self.assertEqual(self.call(NEAR)["items"], [])
        self.call(ROOT + "join/", self.join, status=404)
        self.login(self.a)
        self.assertTrue(self.call(self.detail, self.show)["map_visible"])
        self.assertFalse(self.call(NEAR)["items"])
        self.login(self.b)
        item = self.call(NEAR)["items"][0]
        self.assertEqual(
            set(item),
            set("plan_id title leader_name count max_people lon lat sampled_at expires_at pending location_source".split()),
        )
        self.assertNotEqual(item["lat"], 27.452)
        self.assertNotEqual(item["lon"], 114.142)
        self.assertEqual(item, self.call(NEAR)["items"][0])
        self.assertFalse(self.call(ROOT + "nearby/?lat=28.1&lon=114.14")["items"])
        self.call(ROOT + "join/", dict(plan_id=self.pid, action="apply"), status=400)
        self.call(ROOT + "join/", dict(code=self.team["code"], action="apply", via_map=True), status=400)
        self.assertEqual(self.call(ROOT + "join/", self.join)["status"], "pending")
        self.assertTrue(self.call(NEAR)["items"][0]["pending"])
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
        self.assertFalse(self.call(NEAR)["items"])

    def test_leader_disconnect_falls_back_then_restores_leader(self):
        self.login(self.b)
        self.call(ROOT + "join/", dict(code=self.team["code"], action="apply"))
        self.login(self.a)
        req = self.call(self.detail)["requests"][0]
        self.call(self.detail, dict(action="approve", target_id=req["id"]))
        leader_url = self.share()
        self.call(self.detail, self.show)
        consent = Plan.objects.get().map_consent
        leader_sid = leader_url.split("/")[-2]
        CACHE.delete_many(["im:lease:" + leader_sid, "im:point:" + leader_sid])
        self.login(self.c)
        for age in (119, 121, 1799):
            with patch("map_chat.discovery.now", return_value=now() + timedelta(seconds=age)):
                marker = self.call(NEAR)["items"][0]
                self.assertEqual(marker["location_source"], "leader")
        with patch("map_chat.discovery.now", return_value=now() + timedelta(seconds=1801)):
            self.assertFalse(self.call(NEAR)["items"])
        self.assertEqual(self.call(ROOT + "join/", self.join)["status"], "pending")
        self.login(self.b)
        member_url = self.share()
        leader_key = marker_key(consent, self.a.pk)
        CACHE.delete(leader_key)
        self.login(self.c)
        self.assertEqual(self.call(NEAR)["items"][0]["location_source"], "member")
        member_sid = member_url.split("/")[-2]
        CACHE.delete_many(["im:lease:" + member_sid, "im:point:" + member_sid])
        self.assertEqual(self.call(NEAR)["items"][0]["location_source"], "member")
        with patch("map_chat.discovery.now", return_value=now() + timedelta(minutes=30, seconds=1)):
            self.assertFalse(self.call(NEAR)["items"])
        self.login(self.a)
        restored = self.share()
        self.login(self.c)
        self.assertEqual(self.call(NEAR)["items"][0]["location_source"], "leader")
        self.login(self.a)
        self.call(restored, method="delete")
        self.assertIsNone(Plan.objects.get().map_consent)
        self.login(self.c)
        self.assertFalse(self.call(NEAR)["items"])

    def test_stop_after_live_lease_expires_hides_cached_marker(self):
        url = self.share()
        self.call(self.detail, self.show)
        sid = url.split("/")[-2]
        CACHE.delete_many(["im:owner:team:" + str(self.a.pk), "im:lease:" + sid, "im:point:" + sid])
        self.login(self.b)
        self.assertTrue(self.call(NEAR)["items"])
        self.login(self.a)
        self.call(url, method="delete")
        self.login(self.b)
        self.assertFalse(self.call(NEAR)["items"])

    def test_blocked_or_invalid_search_and_takeover(self):
        self.share()
        self.call(self.detail, self.show)
        self.login(self.b)
        for query in ["lat=nan&lon=1", "lat=91&lon=1", "lat=31", "lat=1&lon=181", "lat=1&lat=2&lon=1"]:
            self.call(ROOT + "nearby/?" + query, status=400)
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

    def test_missing_validity_flag_rejects_team_route_without_fetch(self):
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
        with patch("hiking_routes.geo_store.load", side_effect=AssertionError("read full geometry")):
            self.call(self.detail, dict(action="publish", route_revision=0, route_version_id=str(version.uuid)), status=409)
        self.assertEqual(self.call(self.detail)["route_revision"], 0)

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
        self.login(self.b)
        self.assertEqual(self.call(NEAR)["items"][0]["route_title"], "分段")
        route.status = "hidden"
        route.save()
        self.assertNotIn("route_title", self.call(NEAR)["items"][0])
        self.login(self.a)
        self.assertNotIn("route_version_id", self.call(self.detail))
        self.call(self.detail, dict(body, route_revision=1), status=409)
