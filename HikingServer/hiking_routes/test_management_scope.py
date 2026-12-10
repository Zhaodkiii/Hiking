from django.contrib.auth import get_user_model
from django.test import TestCase
from rest_framework.test import APIClient

from backoffice.models import AdminRole, AdminUserRole
from backoffice.rbac import bootstrap_admin_permissions

from .models import DestinationRegionGrant
from .services import new_destination


class DestinationScopeTests(TestCase):
    def test_regional_editor_cannot_read_move_or_create_outside_grant(self):
        bootstrap_admin_permissions()
        account = get_user_model().objects.create_user(username="scoped-hiker", is_staff=True)
        AdminUserRole.objects.create(user=account, role=AdminRole.objects.get(code="super_admin"))
        DestinationRegionGrant.objects.create(operator=account, region_code="CN-JX")
        own = new_destination(account, {"name": "辖区内地点", "region_code": "CN-JX"})
        elsewhere = new_destination(account, {"name": "辖区外地点", "region_code": "CN-FJ"})
        client = APIClient()
        client.force_authenticate(user=account)
        endpoint = "/api/admin/v1/destinations/"
        self.assertEqual([row["id"] for row in client.get(endpoint).data["data"]["items"]], [str(own.uuid)])
        self.assertEqual(client.get(f"{endpoint}{elsewhere.uuid}/").status_code, 403)
        self.assertEqual(client.patch(
            f"{endpoint}{own.uuid}/draft/",
            {"expected_revision": 1, "region_code": "CN-FJ"}, format="json",
        ).status_code, 403)
        self.assertEqual(client.post(
            endpoint, {"name": "辖区外新地点", "region_code": "CN-FJ"}, format="json",
        ).status_code, 403)

    def test_public_proposals_do_not_disclose_other_drafts_with_same_name(self):
        account = get_user_model().objects.create_user(username="hiker")
        new_destination(account, {"name": "未发布地点", "region_code": "CN-JX"})
        client = APIClient()
        client.force_authenticate(user=account)
        response = client.post("/api/v1/hiking/destinations/", {
            "name": "未发布地点", "region_code": "CN-JX",
        }, format="json")
        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.data["data"]["duplicate_candidates"], [])
