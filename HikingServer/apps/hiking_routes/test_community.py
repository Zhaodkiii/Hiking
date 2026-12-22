from datetime import timedelta

from django.contrib.auth import get_user_model
from django.core.management import call_command
from django.test import TestCase
from django.utils import timezone
from rest_framework.test import APIClient

from accounts.models import LoginAudit
from backoffice.models import AdminAuditLog

from .models import CommunityAction, CommunityReport, HikingProfile, Route


class CommunityTests(TestCase):
    base = "/api/admin/v1/community/"
    mobile = "/api/v1/hiking/"

    def setUp(self):
        call_command("seed_hiking_routes", "--demo")
        users = get_user_model().objects
        self.admin = users.create_superuser("manager")
        self.owner = users.create_user("author")
        self.reader = users.create_user("reader")
        self.work = Route.objects.filter(published_version__isnull=False).first()
        self.work.owner = self.owner
        self.work.save()
        self.p = HikingProfile.objects.get(user=self.owner)
        self.p.nickname = "远山"
        self.p.save()
        self.member = self.base + f"members/{self.owner.pk}/"
        self.profile = self.mobile + f"profiles/{self.p.public_id}/"
        self.ops = APIClient()
        self.ops.force_authenticate(self.admin)
        self.app = APIClient()
        self.app.force_authenticate(self.reader)

    def change(self, action, url=None, expected=200, **values):
        result = self.ops.post(
            url or self.member,
            {"action": action, "reason": "test", **values},
            format="json",
        )
        self.assertEqual(result.status_code, expected, result.content)

    def test_directory(self):
        for view in [
            "members/",
            "creators/",
            "medals/",
            "reports/",
            "analytics/",
            f"detail/{self.owner.pk}/",
            f"followers/{self.owner.pk}/",
            f"following/{self.owner.pk}/",
        ]:
            self.assertEqual(self.ops.get(self.base + view).status_code, 200)
        data = self.ops.get("/api/admin/v1/users/", {"q": "远山"}).json()["data"]
        self.assertEqual(data["items"][0]["community"]["works"], 1)
        works = self.ops.get(
            "/api/admin/v1/hiking/route-catalog/", {"owner_id": self.owner.pk}
        ).json()["data"]
        self.assertEqual([r["owner_id"] for r in works["items"]], [self.owner.pk])
        self.reader.is_staff = True
        self.reader.save()
        self.assertEqual(self.app.get(self.base + "members/").status_code, 403)
        self.assertEqual(
            self.app.post(
                self.member, {"action": "hide", "reason": "x", "days": 5}, format="json"
            ).status_code,
            403,
        )

    def test_restrictions(self):
        self.change("hide", days=2)
        self.assertEqual(self.app.get(self.profile).status_code, 404)
        self.p.refresh_from_db()
        self.assertTrue(self.p.is_public)
        self.change("revoke", revision=CommunityAction.objects.get(kind="hide").pk)
        self.assertEqual(self.app.get(self.profile).status_code, 200)
        self.change("social", self.base + f"members/{self.reader.pk}/", days=1)
        self.assertEqual(self.app.put(self.profile + "follow/").status_code, 403)
        self.change("publish", days=1)
        self.app.force_authenticate(self.owner)
        self.assertEqual(
            self.app.post(
                self.mobile + "route-publications/", {}, format="json"
            ).status_code,
            403,
        )
        self.assertTrue(
            AdminAuditLog.objects.filter(action="community.publish").exists()
        )

    def test_moderation(self):
        self.change("creator", revision=1, recommended=True, verified=True)
        url = self.mobile + "creators/recommended/"
        self.assertTrue(self.app.get(url).json()["data"]["items"][0]["verified"])
        self.change("hide", days=1)
        self.assertFalse(self.app.get(url).json()["data"]["items"])
        self.assertEqual(self.app.get(self.profile).status_code, 404)
        self.change(
            "medal", self.base + "medals/1/", title="寻山", threshold=30, enabled=True
        )
        self.assertEqual(
            self.app.get(self.mobile + "me/profile/").json()["data"]["medals"][1][
                "threshold"
            ],
            30,
        )

    def test_reports(self):
        for _ in range(2):
            r = self.app.post(
                self.mobile + "reports/",
                dict(category="profile", target=str(self.p.public_id), reason="spam"),
                format="json",
            )
            self.assertEqual(r.status_code, 200)
        report = CommunityReport.objects.get()
        url = self.base + f"reports/{report.pk}/"
        self.change("confirm", url)
        self.change("dismiss", url, expected=404)

    def test_retention(self):
        now = timezone.now()
        get_user_model().objects.filter(pk=self.owner.pk).update(
            date_joined=now - timedelta(days=8)
        )
        event = LoginAudit.objects.create(user=self.owner, outcome="success")
        LoginAudit.objects.filter(pk=event.pk).update(
            created_at=now - timedelta(days=1)
        )
        rows = self.ops.get(self.base + "analytics/").json()["data"]["items"]
        self.assertEqual(rows[8]["d7"], 100)
        self.assertIsNone(rows[8]["d30"])

    def test_profile_update_and_region_scope(self):
        from unittest.mock import patch
        from .models import DestinationRegionGrant

        self.change("reject", revision=1, expected=400)
        self.app.force_authenticate(self.owner)
        updated = self.app.put(
            self.mobile + "me/profile/",
            {"nickname": "新名字", "bio": "", "is_public": True},
            format="json",
        )
        self.assertEqual(self.app.get(self.profile).status_code, 200)
        self.assertTrue(updated.json()["data"]["visible"])
        self.reader.is_staff = True
        self.reader.save()
        DestinationRegionGrant.objects.create(operator=self.reader, region_code="other")
        self.ops.force_authenticate(self.reader)
        with patch("hiking_routes.community.allowed", return_value=True):
            self.assertEqual(
                self.ops.get(self.base + "creators/").json()["data"]["total"], 0
            )
            self.change("publish", days=1, expected=403)
            self.assertEqual(self.ops.get(self.base + "reports/").status_code, 403)

    def test_expired_and_private(self):
        self.change("hide", days=1)
        CommunityAction.objects.update(expires=timezone.now() - timedelta(minutes=1))
        self.assertEqual(self.app.get(self.profile).status_code, 200)
        self.p.is_public = False
        self.p.save()
        self.assertEqual(self.app.get(self.profile).status_code, 404)
        self.assertEqual(
            self.ops.get(self.base + f"detail/{self.owner.pk}/").json()["data"][
                "preview"
            ],
            [],
        )
