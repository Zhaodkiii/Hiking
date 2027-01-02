from uuid import uuid4

from django.contrib.auth import get_user_model
from django.test import TestCase
from rest_framework.test import APIClient

from backoffice.models import AdminAuditLog
from hiking_plans.models import Outing
from hiking_plans.outings import today
from hiking_records.models import HikingActivity
from hiking_routes.models import Destination


class HikingWorkspaceTests(TestCase):
    @classmethod
    def setUpTestData(cls):
        users = get_user_model()
        cls.operator = users.objects.create(username="hiking-admin", is_staff=True, is_superuser=True)
        cls.solo = users.objects.create(username="solo")
        cls.private = users.objects.create(username="private")
        cls.place = Destination.objects.create(name="验收地点", region_code="CN-JX-PX", status="published")
        cls.activity = HikingActivity.objects.create(
            uuid=uuid4(), owner=cls.solo, destination_id=cls.place.uuid, sync_revision=3,
        )

    def setUp(self):
        self.api = APIClient()

    def test_calendar_counts_private_people_without_returning_them(self):
        Outing.objects.create(user=self.solo, destination=self.place, day=today(), visible=True, note="公开")
        Outing.objects.create(user=self.private, destination=self.place, day=today(), visible=False, note="私人留言")
        self.api.force_authenticate(self.operator)
        response = self.api.get("/api/admin/v1/hiking/outings/calendar/", {
            "destination_id": str(self.place.uuid), "day": today().isoformat(),
        })
        self.assertEqual(response.status_code, 200)
        data = response.json()["data"]
        self.assertEqual(data["days"][0]["count"], 2)
        self.assertEqual([row["note"] for row in data["people"]], ["公开"])

    def test_diagnostics_requires_admin_permission_and_audits_exact_read(self):
        endpoint = "/api/admin/v1/hiking/diagnostics/"
        payload = {"activity_id": str(self.activity.uuid), "case_reference": "HIKING-QA"}
        self.api.force_authenticate(self.solo)
        self.assertEqual(self.api.post(endpoint, payload, format="json").status_code, 403)
        self.api.force_authenticate(self.operator)
        response = self.api.post(endpoint, payload, format="json")
        self.assertEqual(response.status_code, 200)
        data = response.json()["data"]
        self.assertEqual(data["revision"], 3)
        self.assertEqual(data["publications"], [])
        self.assertEqual(data["uploads"], [])
        self.assertNotIn("snapshots", data)
        self.assertNotIn("jobs", data)
        self.assertNotIn("owner", data)
        self.assertTrue(AdminAuditLog.objects.filter(
            user=self.operator, action="hiking.sync.diagnose", resource_id=str(self.activity.uuid),
        ).exists())

    def test_activity_review_is_read_only_and_requires_fresh_confirmation(self):
        root = "/api/admin/v1/hiking/activities/"
        self.api.force_authenticate(self.solo)
        self.assertEqual(self.api.get(root).status_code, 403)
        self.api.force_authenticate(self.operator)
        uid = str(self.activity.uuid)
        items = self.api.get(root, {"q": uid, "status": "draft"}).json()["data"]["items"]
        self.assertEqual([a["id"] for a in items], [uid])
        self.assertEqual(self.api.get(root+uid+"/").json()["data"]["place"], "验收地点")
        payload = {"ids": [uid]}
        def preview():
            return self.api.post(root+"review/", {"ids": [uid]}, format="json").json()["data"]
        payload["token"] = preview()["token"]
        self.activity.refresh_from_db()
        self.assertIsNone(self.activity.deleted_at)
        self.assertEqual(self.api.post(root+"clean/", payload, format="json").status_code, 409)
        payload["confirm"] = "确认清理"
        self.activity.live_session = uuid4()
        self.activity.save()
        self.assertTrue(preview()["items"][0]["blocked"])
        self.assertEqual(self.api.post(root+"clean/", payload, format="json").status_code, 409)
        self.activity.live_session = None
        self.activity.save()
        payload["token"] = preview()["token"]
        self.assertEqual(self.api.post(root+"clean/", payload, format="json").status_code, 200)
        self.activity.refresh_from_db()
        self.assertIsNotNone(self.activity.deleted_at)
        self.assertEqual(self.activity.revisions.get().kind, "delete")
        self.assertEqual(self.api.post(root+"clean/", payload, format="json").status_code, 409)

    def test_activity_batch_refuses_protected_member_and_region_escape(self):
        from unittest.mock import patch
        root = "/api/admin/v1/hiking/activities/"
        other = HikingActivity.objects.create(uuid=uuid4(), owner=self.private, status="recording")
        self.api.force_authenticate(self.operator)
        ids = [str(self.activity.uuid), str(other.uuid)]
        with patch("backoffice.activity_views.operator_regions", return_value=["CN-JX-PX"]), \
             patch("backoffice.hiking_views.operator_regions", return_value=["CN-JX-PX"]):
            self.assertEqual(self.api.get(root).json()["data"]["total"], 1)
            self.assertEqual(self.api.get(root+ids[1]+"/").status_code, 404)
            self.assertEqual(self.api.post(root+"review/", {"ids": ids}, format="json").status_code, 400)
        token = self.api.post(root+"review/", {"ids": ids}, format="json").json()["data"]["token"]
        payload = {"ids": ids, "token": token, "confirm": "确认清理"}
        self.assertEqual(self.api.post(root+"clean/", payload, format="json").status_code, 409)
        self.assertFalse(HikingActivity.objects.filter(deleted_at__isnull=False).exists())
