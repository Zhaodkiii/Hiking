from datetime import timedelta
from uuid import uuid4
from django.contrib.auth import get_user_model
from django.test import TestCase
from django.utils.timezone import now
from rest_framework.test import APIClient
from hiking_routes.models import Destination
from .core import author_for
from .urls import spec, route, validate
from .models import Audit, Message, Place, Room


class ModerationTests(TestCase):
    def setUp(self):
        self.admin, self.a, self.b = [
            get_user_model().objects.create_user(username=x, is_superuser=x == "admin")
            for x in ("admin", "alice", "bob")
        ]
        self.client = APIClient()
        self.client.force_authenticate(self.a)
        self.base = "/api/admin/v1/map-chat/"
        self.public = "/api/v1/hiking/map-chat/"
        dest = Destination.objects.create(name="武功山", region_code="CN", status="published")
        self.room = Room.objects.get(destination=dest)
        self.path = self.base + f"rooms/{self.room.uuid}/"
        self.msg = Message.objects.create(
            room=self.room,
            author=author_for(self.room, self.b),
            client_message_id=uuid4(),
            kind="text",
            body="测试消息",
            entry_kind="general",
            state="published",
            expires_at=now() + timedelta(days=1),
            publish_seq=1,
            published_at=now(),
        )

    def write(self, path, status=200, method="post", rev=1, **input):
        key = str(uuid4())
        if path.startswith(self.base):
            input.update(request_id=key, reason="测试处理", expected_revision=rev)
        elif path.endswith("reports/"):
            input["client_request_id"] = key
        response = getattr(self.client, method)(path, input, format="json", HTTP_IDEMPOTENCY_KEY=key)
        self.assertEqual(response.status_code, status, response.content)
        if status < 300:
            definition = next(
                ops[method]
                for key, ops in spec["paths"].items()
                if route(key) == response.resolver_match.route
            )
            validate(
                response.json(), definition["responses"][str(status)]["content"]["application/json"]["schema"]
            )
        return response.json()["data"]

    def test_operator_permissions_version_and_resume(self):
        self.assertEqual(self.client.get(self.base + "rooms/").status_code, 403)
        self.write(self.path, 403, "patch", state="closed")
        self.client.force_authenticate(self.admin)
        self.write(self.path, method="patch", state="closed")
        self.write(self.path, 409, "patch", state="read_only")
        self.write(self.path + "resume/", 409, rev=2, token="invalid")
        preview = self.write(self.path + "preview/", rev=2, action="resume")
        self.write(self.path + "resume/", rev=2, token=preview["token"])
        self.room.refresh_from_db()
        self.assertEqual(self.room.state, "open")
        self.assertEqual(Audit.objects.count(), 3)
        audit = self.client.get(self.base + "audits/").json()
        validate(
            audit,
            spec["paths"][self.base + "audits/"]["get"]["responses"]["200"]["content"]["application/json"][
                "schema"
            ],
        )
        self.assertEqual(len(audit["data"]["items"]), 3)

    def test_claim_hide_appeal(self):
        report = self.public + f"rooms/{self.room.uuid}/messages/{self.msg.uuid}/reports/"
        case = self.write(report, category="spam", detail="广告")
        self.assertEqual(case, self.write(report, category="spam"))
        self.client.force_authenticate(self.admin)
        path = self.base + "cases/" + case["case_id"] + "/"
        self.assertNotIn("excerpt", self.client.get(self.base + "cases/").json()["data"]["items"][0])
        self.write(path + "resolve/", 403, action="hide")
        claim = self.write(path + "claim/")
        self.assertNotIn("excerpt", claim)
        self.assertEqual(
            self.client.get(self.base + "cases/").json()["data"]["items"][0]["excerpt"], "测试消息"
        )
        rule = self.write(self.base + "restrictions/", rev=2, scope="room_mute", case_id=case["case_id"])
        self.write(self.base + "restrictions/" + rule["id"] + "/revoke/")
        self.write(path + "resolve/", rev=3, action="hide")
        self.msg.refresh_from_db()
        self.assertEqual(self.msg.state, "hidden")
        self.assertIsNone(self.msg.body)
        self.client.force_authenticate(self.b)
        self.write(self.public + "me/appeals/", 409, case_id=case["case_id"], reason="无权")
        self.client.force_authenticate(self.a)
        self.write(self.public + "me/appeals/", case_id=case["case_id"], reason="请复核")
        self.assertEqual(
            self.client.get(self.public + "me/cases/").json()["data"]["items"][0]["state"], "appealed"
        )

    def test_region_grant_and_independent_moderation_role(self):
        from backoffice.models import AdminPermission, AdminRole, AdminRolePermission, AdminUserRole
        from hiking_routes.models import DestinationRegionGrant

        role = AdminRole.objects.create(name="地区运营", code="regional")
        grant, _ = AdminPermission.objects.get_or_create(
            code="map_chat.manage", defaults=dict(name="管理地点群", permission_type="button")
        )
        AdminRolePermission.objects.create(role=role, permission=grant)
        AdminUserRole.objects.create(user=self.a, role=role)
        DestinationRegionGrant.objects.create(operator=self.a, region_code="CN")
        other = Destination.objects.create(name="其他地区", region_code="XX", status="published")
        outside = Room.objects.get(destination=other)
        items = self.client.get(self.base + "rooms/").json()["data"]["items"]
        self.assertEqual([x["room_id"] for x in items], [str(self.room.uuid)])
        self.assertEqual(self.client.get(self.base + "cases/").status_code, 403)
        self.assertEqual(self.client.get(self.base + "audits/").status_code, 403)
        self.write(self.base + f"rooms/{outside.uuid}/", 404, "patch", state="closed")
        self.write(self.path, method="patch", avatar_enabled=False)
        outside.refresh_from_db()
        self.assertEqual(outside.state, "open")
        self.room.refresh_from_db()
        self.assertFalse(self.room.avatar_enabled)

    def test_places_validate_geometry_and_revision(self):
        from hiking_routes.models import DestinationBoundary

        self.client.force_authenticate(self.admin)
        dest = self.room.destination
        dest.active_boundary = DestinationBoundary.objects.create(
            destination=dest,
            revision=1,
            quality="verified",
            reason="fixture",
            geometry={
                "type": "Polygon",
                "coordinates": [[[110, 30], [111, 30], [111, 31], [110, 31], [110, 30]]],
            },
        )
        dest.save()
        self.room.refresh_from_db()
        path = self.path + "places/"
        self.write(path, 422, rev=self.room.revision, name="外部", point={"lon": 20, "lat": 30})
        place = self.write(path, rev=self.room.revision, name="山脚", point={"lon": 110.5, "lat": 30.5})
        path = self.base + "places/" + place["id"] + "/"
        Place.objects.filter(uuid=place["id"]).update(state="enabled")
        renamed = self.write(path, method="patch", name="山脚入口")
        self.assertTrue(renamed["enabled"])
        edited = self.write(path, method="patch", rev=renamed["revision"], enabled=False)
        page = self.client.get(self.base + "rooms/").json()
        self.assertEqual(page["data"]["items"][0]["places"], [edited])
        validate(
            page,
            spec["paths"][self.base + "rooms/"]["get"]["responses"]["200"]["content"]["application/json"][
                "schema"
            ],
        )
        self.assertFalse(edited["enabled"])
        self.assertEqual(edited["name"], renamed["name"])
        self.write(path, 409, "patch", enabled=True)
