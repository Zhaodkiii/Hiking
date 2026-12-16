from uuid import uuid4

from django.contrib.auth import get_user_model
from django.test import TestCase
from django.utils import timezone
from rest_framework.test import APIClient

from backoffice.models import AdminAuditLog
from hiking_plans.models import Outing
from hiking_plans.outings import today
from hiking_records.models import HikingActivity
from hiking_routes.models import Destination, RoutePublicationJob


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
        cls.job = RoutePublicationJob.objects.create(
            owner=cls.solo, activity=cls.activity, next_at=timezone.now(),
            scope_hash="test", progress={"ready": 7, "total": 8, "private_field": "must not be returned"},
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
        self.assertEqual(data["jobs"][0]["progress"], {"ready": 7, "total": 8})
        self.assertNotIn("owner", data)
        self.assertTrue(AdminAuditLog.objects.filter(
            user=self.operator, action="hiking.sync.diagnose", resource_id=str(self.activity.uuid),
        ).exists())

    def test_filter_publication_task_by_uuid(self):
        self.api.force_authenticate(self.operator)
        response = self.api.get("/api/admin/v1/hiking/publication-jobs/", {"job_id": str(self.job.uuid)})
        self.assertEqual(response.status_code, 200)
        rows = response.json()["data"]["items"]
        self.assertEqual([row["id"] for row in rows], [str(self.job.uuid)])
