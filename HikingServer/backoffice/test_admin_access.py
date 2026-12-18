from django.contrib.auth import get_user_model
from django.test import TestCase
from rest_framework.test import APIClient
from hiking_routes.services import operator_regions, capabilities
from .models import AdminRole, AdminRolePermission, AdminPermission, AdminAuditLog


class AccessTests(TestCase):
    def setUp(self):
        self.root = get_user_model().objects.create_superuser("operator", password="fixture")
        self.user = get_user_model().objects.create_user("editor")
        self.client = APIClient()
        self.client.force_authenticate(self.root)
        self.url = f"/api/admin/v1/users/{self.user.pk}/admin-access/"
        role = AdminRole.objects.create(code="test_manager", name="地点管理员")
        perm, _ = AdminPermission.objects.get_or_create(code="hiking:destinations:view",
                                                        defaults={"name": "查看", "permission_type": "api"})
        AdminRolePermission.objects.create(role=role, permission=perm)
        self.body = dict(is_staff=True, role_codes=[role.code], scope="selected",
                         region_codes=["CN-AH-HF"], previous=self.client.get(self.url).json()["data"]["current"])

    def save(self, **changes):
        return self.client.put(self.url, {**self.body, **changes}, format="json")

    def test_assign_change_revoke(self):
        result = self.save()
        self.assertEqual(result.status_code, 200, result.content)
        self.user.refresh_from_db()
        self.assertIn("view", capabilities(self.user))
        self.client.force_authenticate(self.user)
        self.assertEqual(self.client.get("/api/admin/v1/users/").status_code, 403)
        self.assertEqual(self.client.get("/api/admin/v1/hiking-capabilities/").status_code, 200)
        self.client.force_authenticate(self.root)
        self.assertEqual(operator_regions(self.user), {"CN-AH-HF"})
        self.assertEqual(self.save().status_code, 409)
        result = self.save(previous=result.json()["data"]["current"], scope="all", region_codes=[])
        self.assertFalse(operator_regions(self.user))
        self.assertEqual(self.save(previous=result.json()["data"]["current"], scope="none",
                                   role_codes=[], region_codes=[], is_staff=False).status_code, 200)
        self.user.refresh_from_db()
        self.assertFalse(self.user.is_staff)
        self.assertFalse(self.user.admin_user_roles.exists())
        self.assertEqual(AdminAuditLog.objects.filter(action="admin.user.access.update").count(), 3)

    def test_rejected_updates(self):
        for fields in (dict(role_codes=["super_admin"]), dict(region_codes=[]), dict(region_codes=["bogus"]),
                       dict(role_codes=[]), dict(scope="all")):
            self.assertEqual(self.save(**fields).status_code, 400)
        self.assertEqual(self.client.get(f"/api/admin/v1/users/{self.root.pk}/admin-access/").status_code, 403)
        self.user.is_staff = True
        self.user.save()
        self.client.force_authenticate(self.user)
        self.assertEqual(self.save().status_code, 403)
        self.assertEqual(self.client.post("/api/admin/v1/rbac/roles/", {}, format="json").status_code, 403)
