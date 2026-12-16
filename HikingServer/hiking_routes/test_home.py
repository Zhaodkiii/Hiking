from django.contrib.auth import get_user_model
from django.core.management import call_command
from django.test import TestCase
from rest_framework.test import APIClient

from .models import Destination, Route
from .publication_files import visible_versions


class HomeTests(TestCase):
    def test_independent_and_grouped_routes(self):
        call_command("seed_hiking_routes", "--demo")
        admin = APIClient()
        admin.force_authenticate(get_user_model().objects.create_superuser("home-admin"))
        response = admin.post("/api/admin/v1/routes/", {
            "title": "独立线路", "destination_id": None, "difficulty": "easy", "reason": "测试独立线路",
            "segments": [[[117.1, 31.8], [117.2, 31.9]]],
        }, format="json")
        self.assertEqual(response.status_code, 201, response.content)
        route = response.json()["data"]
        self.assertIsNone(route["destination_id"])
        self.assertTrue(visible_versions().filter(uuid=route["version_id"]).exists())
        url = "/api/v1/hiking/routes/"
        self.assertNotIn("destinations", self.client.get(url).json()["data"])
        photos = ["https://upload.wikimedia.org/one.jpg", "https://upload.wikimedia.org/two.jpg"]
        Destination.objects.update(guide={"photos": photos})
        page = self.client.get(url, {"include_destinations": "true"}).json()["data"]
        self.assertEqual(page["destinations"][0]["guide"]["photos"], photos)
        self.assertIn(route["id"], [row["id"] for row in page["items"]])
        self.assertCountEqual([d["id"] for d in page["destinations"]],
                              {r["destination_id"] for r in page["items"] if r["destination_id"]})
        detail = f'/api/v1/hiking/route-versions/{route["version_id"]}/'
        self.assertEqual(self.client.get(detail).status_code, 200)
        Route.objects.filter(uuid=route["id"]).update(destination=Destination.objects.first())
        self.assertEqual(self.client.get(detail).status_code, 404)
