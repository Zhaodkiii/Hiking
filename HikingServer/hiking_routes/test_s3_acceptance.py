"""Black-box S3 workflow, exercised through the public and operations API."""
from types import SimpleNamespace
from uuid import uuid4

from django.contrib.auth import get_user_model
from django.core.management import call_command
from django.test import SimpleTestCase, TestCase, override_settings
from rest_framework.test import APIClient
from shapely.geometry import Point, shape

from backoffice.models import AdminPermission, AdminRole, AdminRolePermission, AdminUserRole
from .geometry import Track, normalize_geometry
from .models import Destination, DestinationAlias, DestinationRegionGrant, Route


PUBLIC = "/api/v1/hiking/"
ADMIN = "/api/admin/v1/destinations/"


def rectangle(west, south, east, north):
    return {
        "type": "Polygon",
        "coordinates": [[
            [west, south], [east, south], [east, north], [west, north], [west, south],
        ]],
    }


class HikingS3AcceptanceTests(TestCase):
    @classmethod
    def setUpTestData(cls):
        users = get_user_model()
        cls.operator = users.objects.create_superuser("s3-operator", password="fixture-password")
        cls.reader = users.objects.create_user("s3-reader", password="fixture-password")

    def setUp(self):
        self.operator_api = APIClient()
        self.operator_api.force_authenticate(self.operator)
        self.reader_api = APIClient()
        self.reader_api.force_authenticate(self.reader)
        self.public_api = APIClient()

    def payload(self, result, expected=200):
        self.assertEqual(result.status_code, expected, result.content)
        self.assertEqual(result.json()["code"], 0, result.content)
        return result.json()["data"]

    def test_wugongshan_seed_upgrades_only_demo_and_keeps_route_references(self):
        call_command("seed_hiking_routes", "--demo")
        place = Destination.objects.get(seed_key="demo-wugongshan")
        boundary = place.active_boundary
        self.assertEqual(boundary.source_kind, "osm")
        original = boundary.geometry
        boundary.geometry = normalize_geometry(rectangle(114.10, 27.42, 114.21, 27.52))
        boundary.source_kind = "demo"
        boundary.save()
        call_command("seed_hiking_routes", "--demo")
        call_command("seed_hiking_routes", "--demo")
        place.refresh_from_db()
        self.assertEqual(place.boundaries.count(), 1)
        self.assertEqual(place.active_boundary_id, boundary.pk)
        data = self.payload(self.public_api.get(f"{PUBLIC}destinations/{place.uuid}/"))
        self.assertEqual(data["boundary_revision"], 2)
        self.assertEqual(data["quality"], "approximate")
        self.assertEqual(data["geometry"], original)
        area = shape(data["geometry"])
        for point in [(114.165662, 27.459162), (114.1987477, 27.5250677), (114.2353034, 27.5616236)]:
            self.assertTrue(area.contains(Point(*point)))
        self.assertFalse(area.covers(Point(114.4, 27.8)))

    @override_settings(HIKING_GUIDE_IMAGE_HOSTS={"upload.wikimedia.org"})
    def test_guide_publication_and_live_route_visibility(self):
        call_command("seed_hiking_routes", "--demo", "--with-guide")
        primary = Destination.objects.get(seed_key="demo-wugongshan")
        path = f"{PUBLIC}destinations/{primary.uuid}/"
        draft_url = f"{ADMIN}{primary.uuid}/draft/"

        def current():
            return self.payload(self.public_api.get(path))["guide"]

        original = current()
        self.assertEqual(len(original["photos"]), 3)
        self.assertNotIn("guide", self.payload(self.public_api.get(f"{PUBLIC}destinations/"))["items"][0])
        self.assertEqual(original["updates"][0]["date"], "2026-12-12")
        summit = Route.objects.get(seed_key="demo-summit")
        other = Route.objects.get(seed_key="demo-crossing")
        guide = {"sights": [{"name": "山峰", "route_ids": [str(summit.uuid), str(other.uuid), str(uuid4())]}],
                 "best_months": [10, 5, 5]}
        payload = {"expected_revision": primary.draft_revision, "guide": guide}
        self.assertEqual(self.reader_api.patch(draft_url, payload, format="json").status_code, 403)
        saved = self.payload(self.operator_api.patch(draft_url, payload, format="json"))
        self.assertEqual(saved["draft"]["guide"]["best_months"], [5, 10])
        self.assertEqual(current(), original)

        def publish_saved(saved):
            token = self.preview(primary.uuid, saved["draft_revision"])
            return self.publish(primary.uuid, self.publish_body(token, "更新地点导览"))

        published = publish_saved(saved)
        self.assertEqual(current()["sights"][0]["route_ids"], [str(summit.uuid)])
        # A client that edits only the summary must not clear the published guide.
        saved = self.payload(self.operator_api.patch(draft_url, {
            "expected_revision": published["draft_revision"], "summary": "调整简介",
        }, format="json"))
        published = publish_saved(saved)
        self.assertEqual(current()["best_months"], [5, 10])
        Route.objects.filter(pk=summit.pk).update(status=Route.Status.WITHDRAWN)
        self.assertEqual(current()["sights"][0]["route_ids"], [])
        saved = self.payload(self.operator_api.patch(draft_url, {
            "expected_revision": published["draft_revision"], "guide": {},
        }, format="json"))
        publish_saved(saved)
        self.assertEqual(current(), {})

    @override_settings(HIKING_GUIDE_IMAGE_HOSTS={"upload.wikimedia.org"})
    def test_invalid_guide_does_not_create_draft(self):
        call_command("seed_hiking_routes", "--demo")
        row = Destination.objects.get(seed_key="demo-wugongshan")
        for guide in [
            {"photos": ["https://upload.wikimedia.org.evil.example/image.jpg"]},
            {"photos": ["https://upload.wikimedia.org/image.jpg?signature=secret"]},
            {"photos": ["http://upload.wikimedia.org/image.jpg"]},
            {"sights": [{"name": "景观", "photo_url": "https://user@upload.wikimedia.org/private.jpg"}]},
            {"sights": [{"name": "景观", "route_ids": ["bad"]}]},
            {"services": [{"name": "停车场", "lon": 110}]},
            {"services": [{"name": "停车场", "lon": 110, "lat": "NaN"}]},
            {"best_months": [1, 13]},
            {"bestMonths": [1]},
            {"sights": [{"name": "重复"}, {"name": "重复"}]},
            {"updates": [{"title": "公告", "date": "2026-02-29"}]},
        ]:
            with self.subTest(guide=guide):
                response = self.operator_api.patch(f"{ADMIN}{row.uuid}/draft/", {
                    "expected_revision": row.draft_revision, "guide": guide,
                }, format="json")
                self.assertEqual(response.status_code, 400, response.content)
        self.assertIsNone(self.detail(row.uuid)["draft"])

    def test_admin_boundary_filter_is_optional(self):
        call_command("seed_hiking_routes", "--demo")
        blank = self.payload(self.operator_api.post(
            ADMIN, {"name": "待补范围", "region_code": "CN-JX-PX"}, format="json",
        ), 201)
        def ids(query=""):
            return {row["id"] for row in self.payload(self.operator_api.get(ADMIN + query))["items"]}

        no_boundary = ids("?has_boundary=false")
        has_boundary = ids("?has_boundary=true")
        self.assertEqual(no_boundary, {blank["id"]})
        self.assertGreaterEqual(len(has_boundary), 2)
        self.assertEqual(ids(), no_boundary | has_boundary)

    def test_management_region_picker_works_before_first_publication(self):
        url = "/api/admin/v1/hiking-regions/"
        self.assertEqual(self.reader_api.get(url).status_code, 403)
        options = self.payload(self.operator_api.get(url, {"q": "萍乡"}))["items"]
        self.assertEqual([(item["region_code"], item["name"]) for item in options], [("CN-JX-PX", "江西省 · 萍乡市")])
        self.assertEqual(self.payload(self.public_api.get(f"{PUBLIC}regions/"))["items"], [])

    def detail(self, destination_id):
        return self.payload(self.operator_api.get(f"{ADMIN}{destination_id}/"))

    def put_boundary(self, destination_id, geometry, revision):
        return self.operator_api.put(
            f"{ADMIN}{destination_id}/boundary-draft/",
            {"draft_revision": revision, "geometry": geometry, "quality": "verified", "source_kind": "manual"},
            format="json", HTTP_IDEMPOTENCY_KEY=str(uuid4()),
        )

    def preview(self, destination_id, revision):
        return self.payload(self.operator_api.post(
            f"{ADMIN}{destination_id}/preview/", {"draft_revision": revision}, format="json", HTTP_IDEMPOTENCY_KEY=str(uuid4()),
        ))

    @staticmethod
    def publish_body(preview, reason):
        return {
            "preview_id": preview["preview_id"], "draft_revision": preview["draft_revision"],
            "base_revision": preview["base_revision"], "reason": reason,
        }

    def publish(self, destination_id, body):
        return self.payload(self.operator_api.post(
            f"{ADMIN}{destination_id}/publish/", body, format="json", HTTP_IDEMPOTENCY_KEY=body["preview_id"],
        ))

    def groups(self, destination_id, group):
        return self.payload(self.operator_api.get(f"{ADMIN}{destination_id}/routes/", {"group": group}))["items"]

    def test_draft_visibility_self_intersection_publish_and_replay(self):
        self.assertEqual(self.reader_api.get(ADMIN).status_code, 403)
        self.assertIn(self.public_api.get(ADMIN).status_code, (401, 403))
        created = self.payload(self.operator_api.post(ADMIN, {
            "name": "S3 验收地点", "region_code": "CN-JX", "summary": "验收样例",
            "center_lon": 114.17, "center_lat": 27.46, "aliases": ["S3 别名"],
        }, format="json", HTTP_IDEMPOTENCY_KEY=str(uuid4())), 201)
        destination_id = created["id"]
        public_path = f"{PUBLIC}destinations/{destination_id}/"
        self.assertEqual(self.public_api.get(public_path).status_code, 404)
        self.assertEqual(self.reader_api.get(f"{ADMIN}{destination_id}/").status_code, 403)

        polygon = rectangle(114.1, 27.4, 114.2, 27.5)
        ring = polygon["coordinates"][0]
        crossed = {"type": "Polygon", "coordinates": [[ring[0], ring[2], ring[1], ring[3], ring[0]]]}
        invalid = self.put_boundary(destination_id, crossed, created["draft_revision"])
        self.assertEqual(invalid.status_code, 422, invalid.content)
        issue = invalid.json()["data"]
        self.assertTrue(issue["message"])
        self.assertEqual({edge["edge_index"] for edge in issue["edges"]}, {0, 2})
        self.assertEqual(self.detail(destination_id)["draft_revision"], created["draft_revision"])

        saved = self.put_boundary(destination_id, polygon, created["draft_revision"])
        self.assertEqual(saved.status_code, 200, saved.content)
        stale = self.put_boundary(destination_id, polygon, created["draft_revision"])
        self.assertEqual(stale.status_code, 409, stale.content)
        preview = self.preview(destination_id, self.detail(destination_id)["draft_revision"])
        args = self.publish_body(preview, "建立第一版范围")
        result = self.publish(destination_id, args)
        self.assertEqual(self.publish(destination_id, args)["revision"], result["revision"])

        public = self.payload(self.public_api.get(public_path))
        self.assertEqual(public["name"], "S3 验收地点")
        self.assertEqual(public["center_lon"], 114.17)
        self.assertIn("S3 别名", public["aliases"])
        self.assertIsNotNone(public["geometry"])
        matches = self.payload(self.public_api.get(f"{PUBLIC}destinations/", {"q": "S3 别名"}))
        self.assertEqual([item["id"] for item in matches["items"]], [destination_id])

    def test_staff_with_read_permission_cannot_publish_or_edit(self):
        staff = get_user_model().objects.create_user(
            "s3-read-only-staff", password="fixture-password", is_staff=True,
        )
        permission, _ = AdminPermission.objects.get_or_create(
            code="hiking:destinations:view",
            defaults={"name": "查看目的地", "permission_type": AdminPermission.PermissionType.API},
        )
        role = AdminRole.objects.create(name="验收只读角色", code="s3_read")
        AdminRolePermission.objects.create(role=role, permission=permission)
        AdminUserRole.objects.create(user=staff, role=role)
        api = APIClient()
        api.force_authenticate(staff)

        self.payload(api.get(ADMIN))
        result = api.post(ADMIN, {"name": "越权新增", "region_code": "CN-JX"}, format="json",
                          HTTP_IDEMPOTENCY_KEY=str(uuid4()))
        self.assertEqual(result.status_code, 403, result.content)
        permission.is_active = False
        permission.save(update_fields=["is_active"])
        self.assertEqual(api.get(ADMIN).status_code, 403)

    def test_regional_operator_sees_and_edits_only_authorized_destinations(self):
        user = get_user_model().objects.create_user("s3-local-operator", is_staff=True)
        role = AdminRole.objects.create(name="验收地区运营", code="s3_region")
        AdminUserRole.objects.create(user=user, role=role)
        for action in ("view", "edit", "publish"):
            permission, _ = AdminPermission.objects.get_or_create(
                code=f"hiking:destinations:{action}",
                defaults={"name": action, "permission_type": AdminPermission.PermissionType.API},
            )
            AdminRolePermission.objects.create(role=role, permission=permission)
        DestinationRegionGrant.objects.create(operator=user, region_code="CN-JX")

        api = APIClient()
        api.force_authenticate(user)
        region = {"region_code": "CN-JX", "name": "授权区目的地"}
        created = self.payload(api.post(ADMIN, region, format="json"), 201)
        other = {"region_code": "CN-HN", "name": "其他区未发布目的地"}
        hidden = self.payload(self.operator_api.post(ADMIN, other, format="json"), 201)
        self.assertEqual([row["id"] for row in self.payload(api.get(ADMIN))["items"]], [created["id"]])
        self.assertEqual(api.get(f"{ADMIN}{hidden['id']}/").status_code, 403)
        self.assertEqual(api.post(ADMIN, other, format="json").status_code, 403)
        attempted_move = api.patch(f"{ADMIN}{created['id']}/draft/", {
            "expected_revision": created["draft_revision"], "region_code": "CN-HN",
        }, format="json")
        self.assertEqual(attempted_move.status_code, 403, attempted_move.content)


    def test_seed_search_filters_fixed_version_and_boundary_review(self):
        call_command("seed_hiking_routes", "--demo", verbosity=0)
        matches = self.payload(self.public_api.get(f"{PUBLIC}destinations/", {"q": "武功山"}))
        self.assertEqual(len(matches["items"]), 1)
        destination_id = matches["items"][0]["id"]
        route_path = f"{PUBLIC}destinations/{destination_id}/routes/"
        routes = self.payload(self.public_api.get(route_path))["items"]
        self.assertEqual(len(routes), 3)
        by_place = self.payload(self.public_api.get(f"{PUBLIC}routes/", {"q": "武功山"}))["items"]
        self.assertEqual({route["id"] for route in by_place}, {route["id"] for route in routes})
        by_title = self.payload(self.public_api.get(f"{PUBLIC}routes/", {"q": "金顶"}))["items"]
        self.assertEqual([route["title"] for route in by_title], ["金顶往返（演示）"])
        place = Destination.objects.get(uuid=destination_id)
        for alias in ("武功别名甲", "武功别名乙"):
            DestinationAlias.objects.create(destination=place, alias=alias, normalized_alias=alias)
        by_alias = self.payload(self.public_api.get(f"{PUBLIC}routes/", {"q": "武功别名"}))["items"]
        self.assertCountEqual([route["id"] for route in by_alias], [route["id"] for route in routes])
        self.assertTrue(all(route["demo"] for route in routes))
        plan_options = self.payload(self.public_api.get(route_path, {"purpose": "planning"}))["items"]
        self.assertEqual(plan_options, [])
        self.assertEqual({route["difficulty"] for route in routes}, {"easy", "moderate", "hard"})
        call_command("seed_hiking_routes", "--demo", verbosity=0)
        self.assertEqual({r["id"] for r in self.payload(self.public_api.get(route_path))["items"]},
                         {r["id"] for r in routes})

        easy = self.payload(self.public_api.get(route_path, {"difficulty": "easy"}))["items"]
        self.assertEqual(len(easy), 1)
        version_path = f"{PUBLIC}route-versions/{easy[0]['version_id']}/"
        original = self.payload(self.public_api.get(version_path))
        self.assertEqual(original["id"], easy[0]["id"])
        self.assertTrue(original["geometry"]["coordinates"])

        active = self.detail(destination_id)
        initial_boundary = active["active_boundary_id"]
        moved = self.put_boundary(destination_id, rectangle(110, 26, 110.1, 26.1), active["draft_revision"])
        self.assertEqual(moved.status_code, 200, moved.content)
        staged = self.detail(destination_id)
        self.assertEqual(staged["active_boundary_id"], initial_boundary)
        preview = self.preview(destination_id, staged["draft_revision"])
        self.assertTrue(preview["lost"])
        self.publish(destination_id, self.publish_body(preview, "验收缩小范围"))
        self.assertEqual({row["id"] for row in self.groups(destination_id, "assigned")}, {row["id"] for row in routes})
        for row in self.groups(destination_id, "review"):
            self.assertIsNotNone(row["evidence"]["boundary_revision_id"])
        review_ids = {row["id"] for row in self.groups(destination_id, "review")}
        self.assertIn(original["id"], review_ids)
        self.assertEqual(self.detail(destination_id)["review_count"], len(review_ids))
        self.assertEqual(self.payload(self.public_api.get(version_path))["geometry"], original["geometry"])

        active = self.detail(destination_id)
        restore = self.operator_api.post(f"{ADMIN}{destination_id}/restore-draft/", {
            "boundary_revision_id": initial_boundary, "expected_revision": active["draft_revision"],
            "reason": "恢复旧范围以验证新版本",
        }, format="json", HTTP_IDEMPOTENCY_KEY=str(uuid4()))
        self.assertEqual(restore.status_code, 200, restore.content)
        preview = self.preview(destination_id, self.detail(destination_id)["draft_revision"])
        self.publish(destination_id, self.publish_body(preview, "恢复为新修订"))
        self.assertNotEqual(self.detail(destination_id)["active_boundary_id"], initial_boundary)
        self.assertEqual(self.payload(self.public_api.get(version_path))["destination_id"], destination_id)


    def test_spatial_match_requires_a_separate_reassignment(self):
        call_command("seed_hiking_routes", "--demo", verbosity=0)
        origins = self.payload(self.public_api.get(f"{PUBLIC}destinations/", {"q": "武功山"}))["items"]
        origin_id = origins[0]["id"]
        route_path = f"{PUBLIC}destinations/{origin_id}/routes/"
        original_routes = self.payload(self.public_api.get(route_path))["items"]
        route = original_routes[0]
        version = self.payload(self.public_api.get(f"{PUBLIC}route-versions/{route['version_id']}/"))
        segments = version["geometry"]["coordinates"]
        points = [point for segment in segments for point in segment]
        lons, lats = zip(*[(point[0], point[1]) for point in points], strict=True)
        polygon = rectangle(min(lons) - 0.001, min(lats) - 0.001, max(lons) + 0.001, max(lats) + 0.001)
        destination = self.payload(self.operator_api.post(ADMIN, {
            "name": "S3 测试归属目的地", "region_code": origins[0]["region_code"],
        }, format="json", HTTP_IDEMPOTENCY_KEY=str(uuid4())), 201)
        target_id = destination["id"]
        saved = self.put_boundary(target_id, polygon, destination["draft_revision"])
        self.assertEqual(saved.status_code, 200, saved.content)
        preview = self.preview(target_id, self.detail(target_id)["draft_revision"])
        self.publish(target_id, self.publish_body(preview, "添加交叉覆盖测试范围"))

        self.assertIn(route["id"], {row["id"] for row in self.groups(target_id, "matched")})
        self.assertEqual(self.groups(target_id, "assigned"), [])
        request_path = f"{PUBLIC}destination-candidates/"
        anonymous_match = self.public_api.post(request_path, {"segments": segments}, format="json")
        self.assertIn(anonymous_match.status_code, (401, 403))
        candidates = self.payload(self.reader_api.post(request_path, {"segments": segments}, format="json"))["items"]
        self.assertIn(target_id, {row["destination"]["id"] for row in candidates})
        self.assertIn(route["id"], {row["id"] for row in self.payload(self.public_api.get(route_path))["items"]})

        reassign = f"/api/admin/v1/routes/{route['id']}/reassign/"
        body = {"destination_id": target_id, "version_id": route["version_id"], "reason": "批准独立归属变更"}
        denied = self.reader_api.post(reassign, body, format="json", HTTP_IDEMPOTENCY_KEY=str(uuid4()))
        self.assertEqual(denied.status_code, 403, denied.content)
        self.payload(self.operator_api.post(reassign, body, format="json", HTTP_IDEMPOTENCY_KEY=str(uuid4())))
        target_routes = self.payload(self.public_api.get(f"{PUBLIC}destinations/{target_id}/routes/"))["items"]
        self.assertEqual([row["id"] for row in target_routes], [route["id"]])
        self.assertGreater(target_routes[0]["version_no"], route["version_no"])
        self.assertNotEqual(target_routes[0]["version_id"], route["version_id"])
        self.assertEqual(len(self.payload(self.public_api.get(route_path))["items"]), len(original_routes) - 1)


    def test_operator_surveyed_route_is_selectable_and_edit_keeps_fixed_version(self):
        call_command("seed_hiking_routes", "--demo", verbosity=0)
        destinations = self.payload(self.public_api.get(f"{PUBLIC}destinations/", {"q": "武功山"}))["items"]
        destination_id = destinations[0]["id"]
        body = {
            "destination_id": destination_id,
            "title": "验收用运营测绘路线",
            "difficulty": "moderate",
            "route_type": "point_to_point",
            "segments": [[[114.17, 27.45], [114.18, 27.46]], [[114.19, 27.47], [114.20, 27.48]]],
            "reason": "验收已审核的运营测绘资料",
        }
        admin_routes = "/api/admin/v1/routes/"
        denied = self.reader_api.post(admin_routes, body, format="json", HTTP_IDEMPOTENCY_KEY=str(uuid4()))
        self.assertEqual(denied.status_code, 403, denied.content)
        key = str(uuid4())
        original = self.payload(self.operator_api.post(
            admin_routes, body, format="json", HTTP_IDEMPOTENCY_KEY=key,
        ), 201)
        retry = self.payload(self.operator_api.post(
            admin_routes, body, format="json", HTTP_IDEMPOTENCY_KEY=key,
        ), 201)
        self.assertEqual(retry["version_id"], original["version_id"])
        self.assertFalse(original["demo"])
        self.assertEqual(len(original["geometry"]["coordinates"]), 2)
        self.assertGreater(original["distance_m"], 2500)
        self.assertLess(original["distance_m"], 3200)

        params = {"purpose": "planning", "difficulty": "moderate", "max_distance_m": 3200}
        route_index = f"{PUBLIC}destinations/{destination_id}/routes/"
        visible = self.payload(self.public_api.get(route_index, params))["items"]
        self.assertEqual([item["version_id"] for item in visible], [original["version_id"]])
        next_version = self.payload(self.operator_api.post(
            f"{admin_routes}{original['id']}/versions/",
            {**body, "version_id": original["version_id"], "title": "运营测绘路线新版"},
            format="json", HTTP_IDEMPOTENCY_KEY=str(uuid4()),
        ), 201)
        self.assertGreater(next_version["version_no"], original["version_no"])
        self.assertEqual(self.payload(self.public_api.get(route_index, params))["items"][0]["title"], "运营测绘路线新版")
        preserved = self.payload(self.public_api.get(f"{PUBLIC}route-versions/{original['version_id']}/"))
        self.assertEqual(preserved["title"], original["title"])


class HikingS3SpatialAcceptanceTests(SimpleTestCase):
    def test_hole_excludes_track_and_crossing_still_counts_when_endpoints_are_outside(self):
        geometry = rectangle(114, 27, 114.06, 27.06)
        geometry["coordinates"].append(rectangle(114.02, 27.02, 114.04, 27.04)["coordinates"][0])
        boundary = SimpleNamespace(geometry=normalize_geometry(geometry), quality="verified", uuid=uuid4())
        crossing = Track([[(113.99, 27.03), (114.07, 27.03)]]).evidence(boundary)
        self.assertTrue(crossing["hit"])
        self.assertFalse(crossing["start_hit"])
        self.assertFalse(crossing["end_hit"])
        self.assertAlmostEqual(crossing["coverage_ratio"], 0.5, places=4)

        hole = Track([[(114.025, 27.03), (114.035, 27.03)]]).evidence(boundary)
        self.assertFalse(hole["hit"])
        self.assertEqual(hole["inside_m"], 0)

        split = Track([[(113.98, 27.03), (113.99, 27.03)], [(114.07, 27.03), (114.08, 27.03)]])
        self.assertFalse(split.evidence(boundary)["hit"])
