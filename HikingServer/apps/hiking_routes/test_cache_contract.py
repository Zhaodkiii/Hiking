"""Integration checks for the actual DRF + middleware stack, isolated SQLite only."""

from io import StringIO
from uuid import uuid4

from django.contrib.auth import get_user_model
from django.core.management import call_command
from django.test import SimpleTestCase, TestCase, override_settings
from rest_framework.test import APIClient

from common.http_cache import etag_matches

from .models import Destination, Route

API = "/api/v1/hiking/"


class TagTests(SimpleTestCase):
    def test_weak_compare_multivalue_and_strong_mutation(self):
        self.assertTrue(etag_matches('"a", W/"b,c", "d"', '"b,c"'))
        self.assertTrue(etag_matches('"a", "b"', '"b"', strong=True))
        self.assertFalse(etag_matches('W/"b"', '"b"', strong=True))
        self.assertTrue(etag_matches("*", 'W/"b"'))
        self.assertFalse(etag_matches("*", '"b"', strong=True, allow_star=False))
        for malformed in ('"b"garbage', "b", '"b" "a"', '"unclosed', '*,"b"', None):
            self.assertFalse(etag_matches(malformed, '"b"'))


class CacheContractTests(TestCase):
    @classmethod
    def setUpTestData(cls):
        call_command("seed_hiking_routes", "--demo", stdout=StringIO())
        cls.route = Route.objects.filter(
            status="published", destination__isnull=False
        ).first()

    def test_destination_includes_display_region_and_paged_cache_expires_before_cursor(self):
        place = self.route.destination
        place.region_code = "CN-ZJ-HZ"
        place.save(update_fields=["region_code"])
        detail = self.client.get(API + f"destinations/{place.uuid}/")
        self.assertEqual(detail.json()["data"]["region_name"], "浙江省 · 杭州市")
        Destination.objects.create(name="测试地点", region_code="CN-JX", status="published")
        first = self.client.get(API + "regions/?limit=1")
        self.assertTrue(first.json()["data"]["next_cursor"])
        self.assertEqual(first["Cache-Control"], "private, max-age=1500")

    def test_favorite_statuses_are_private_scoped_and_bounded(self):
        client = APIClient()
        url = API + "me/favorites/statuses/"
        route_id = str(self.route.uuid)
        body = {"route_ids": [route_id, str(uuid4())]}
        self.assertEqual(client.post(url, body, format="json").status_code, 401)
        owner = get_user_model().objects.create_user("owner")
        client.force_authenticate(owner)
        single = API + f"me/favorites/{route_id}/"
        self.assertEqual(client.put(single, {}, format="json").status_code, 204)
        with self.assertNumQueries(1):
            result = client.post(url, body, format="json")
        self.assertEqual(result.json()["data"], {"favorite_ids": [route_id]})
        self.assertIn("no-store", result["Cache-Control"])
        client.force_authenticate(get_user_model().objects.create_user("other"))
        self.assertEqual(client.post(url, body, format="json").json()["data"]["favorite_ids"], [])
        client.force_authenticate(owner)
        for ids in ([], [route_id, route_id], ["invalid"], [str(uuid4()) for _ in range(51)]):
            self.assertEqual(client.post(url, {"route_ids": ids}, format="json").status_code, 400)
        self.assertEqual(client.delete(single).status_code, 204)
        self.assertEqual(client.post(url, body, format="json").json()["data"]["favorite_ids"], [])

    def test_public_validator_headers_and_exact_scope(self):
        d = self.route.destination.uuid
        v = self.route.published_version
        for path in [
            "regions/",
            "routes/",
            "destinations/",
            f"destinations/{d}/",
            f"destinations/{d}/routes/",
            f"routes/{self.route.uuid}/",
            f"routes/{self.route.uuid}/versions/{v.version_no}/",
            f"route-versions/{v.uuid}/",
        ]:
            with self.subTest(path=path):
                url = API + path
                first = self.client.get(url, HTTP_ACCEPT_LANGUAGE="zh-Hans")
                self.assertEqual(first.status_code, 200)
                self.assertTrue(first["ETag"].startswith('W/"'))
                second = self.client.get(
                    url,
                    HTTP_IF_NONE_MATCH='"older", ' + first["ETag"][2:],
                    HTTP_ACCEPT_LANGUAGE="zh-Hans",
                )
                self.assertEqual(second.status_code, 304)
                self.assertEqual(second.content, b"")
                for key in ("ETag", "Cache-Control", "Vary"):
                    self.assertEqual(first[key], second[key])
                self.assertEqual(
                    self.client.get(
                        url, HTTP_IF_NONE_MATCH=first["ETag"], HTTP_ACCEPT_LANGUAGE="en"
                    ).status_code,
                    200,
                )
                self.assertEqual(
                    self.client.head(url, HTTP_IF_NONE_MATCH="*").status_code, 304
                )

    def test_change_and_revocation_beat_etag(self):
        d = self.route.destination
        url = API + f"destinations/{d.uuid}/"
        tag = self.client.get(url)["ETag"]
        d.summary = "已更新"
        d.save()
        updated = self.client.get(url, HTTP_IF_NONE_MATCH=tag)
        self.assertEqual(updated.status_code, 200)
        self.assertNotEqual(updated["ETag"], tag)
        d.status = Destination.Status.HIDDEN
        d.save()
        gone = self.client.get(url, HTTP_IF_NONE_MATCH="*")
        self.assertEqual(gone.status_code, 404)
        self.assertIn("no-store", gone["Cache-Control"])

    def test_sensitive_bypass_and_switch(self):
        for headers in [
            {"HTTP_AUTHORIZATION": "Bearer ignored"},
            {"HTTP_COOKIE": "sessionid=x"},
        ]:
            r = self.client.get(API + "routes/", HTTP_IF_NONE_MATCH="*", **headers)
            self.assertEqual(r.status_code, 200)
            self.assertNotIn("ETag", r)
            self.assertIn("no-store", r["Cache-Control"])
        self.assertIn(
            "no-store", self.client.get(API + "routes/nearby/")["Cache-Control"]
        )
        with override_settings(HIKING_CACHE_PROJECTIONS=set()):
            r = self.client.get(API + "routes/", HTTP_IF_NONE_MATCH="*")
            self.assertNotIn("ETag", r)
            self.assertIn("no-store", r["Cache-Control"])

    def test_paginated_filter_and_empty_search(self):
        r = self.client.get(API + "routes/", {"limit": 1})
        self.assertTrue(r.json()["data"]["next_cursor"])
        self.assertEqual(
            self.client.get(
                API + "routes/", {"limit": 1}, HTTP_IF_NONE_MATCH=r["ETag"]
            ).status_code,
            304,
        )
        other = self.client.get(
            API + "routes/", {"limit": 2}, HTTP_IF_NONE_MATCH=r["ETag"]
        )
        self.assertEqual(other.status_code, 200)
        empty = self.client.get(API + "routes/", {"q": "no-such-route"})
        self.assertEqual(empty["Cache-Control"], "private, max-age=60")

    def test_private_file_list_is_scoped(self):
        client = APIClient()
        client.force_authenticate(get_user_model().objects.create_user("first"))
        response = client.get("/api/v1/files/")
        tag = response["ETag"]
        validated = client.get("/api/v1/files/", HTTP_IF_NONE_MATCH=tag)
        self.assertEqual(validated.status_code, 304)
        self.assertEqual(validated["Cache-Control"], "private, no-cache")
        client.force_authenticate(get_user_model().objects.create_user("second"))
        self.assertEqual(
            client.get("/api/v1/files/", HTTP_IF_NONE_MATCH=tag).status_code, 200
        )


class CatalogChangeTests(TestCase):
    url = API + "resource-changes/"

    @classmethod
    def setUpTestData(cls):
        call_command("seed_hiking_routes", "--demo", stdout=StringIO())
        cls.route = Route.objects.filter(
            status="published", destination__isnull=False
        ).first()

    def test_bootstrap_preserves_denials_and_freezes_page(self):
        first = self.client.get(self.url).json()["data"]
        self.assertEqual(first["events"], [])
        route = self.route
        for status in ("withdrawn", "published"):
            route.status = status
            route.save()
        batch = self.client.get(self.url, {"limit": 1}).json()["data"]
        self.assertEqual(batch["events"][0]["operation"], "deny")
        self.assertTrue(batch["has_more"])
        route.save()
        frozen = self.client.get(self.url, {"cursor": batch["next_cursor"]}).json()[
            "data"
        ]
        self.assertEqual([item["operation"] for item in frozen["events"]], ["restore"])
        self.assertFalse(frozen["has_more"])
        latest = self.client.get(self.url, {"cursor": frozen["next_cursor"]}).json()[
            "data"
        ]
        self.assertEqual(
            [item["operation"] for item in latest["events"]], ["invalidate"]
        )

    def test_public_feed_deny_and_restore(self):
        cursor = self.client.get(self.url).json()["data"]["next_cursor"]
        draft = Destination.objects.create(name="hidden", region_code="CN")
        route = self.route
        route.status = "withdrawn"
        route.save()
        route.status = "published"
        route.save()
        first = self.client.get(self.url, {"cursor": cursor, "limit": 1})
        self.assertIn("no-store", first["Cache-Control"])
        page = first.json()["data"]
        self.assertTrue(page["has_more"])
        deny = page["events"][0]
        self.assertEqual(deny["operation"], "deny")
        self.assertEqual(deny["target"], {"kind": "route", "id": str(route.uuid)})
        self.assertNotIn(str(draft.uuid), first.content.decode())
        self.assertNotIn("owner", first.content.decode())
        after = self.client.get(self.url, {"cursor": page["next_cursor"]}).json()[
            "data"
        ]
        self.assertFalse(after["has_more"])
        self.assertEqual(after["events"][0]["operation"], "restore")
        self.assertGreater(
            after["events"][0]["visibility_revision"], deny["visibility_revision"]
        )

    def test_reconciliation_and_invalid_cursor(self):
        from uuid import uuid4

        url = self.url
        route = self.route
        body = {"version_ids": [str(route.published_version.uuid), str(uuid4())]}
        response = self.client.post(url, body, content_type="application/json")
        self.assertIn("no-store", response["Cache-Control"])
        self.assertEqual(
            response.json()["data"]["visible_version_ids"], body["version_ids"][:1]
        )
        d = route.destination
        d.status = "hidden"
        d.save()
        self.assertEqual(
            self.client.post(url, body, content_type="application/json").json()["data"][
                "visible_version_ids"
            ],
            [],
        )
        self.assertTrue(
            self.client.get(url, {"cursor": "corrupt"}).json()["data"]["reset_required"]
        )
        self.assertEqual(self.client.get(url, {"limit": 501}).status_code, 400)
        self.assertEqual(self.client.get(url, {"account_id": 1}).status_code, 400)

    def test_rollback_does_not_emit(self):
        from django.db import transaction

        from .models import CatalogChange

        total = CatalogChange.objects.count()
        with transaction.atomic():
            row = self.route
            row.status = "withdrawn"
            row.save()
            self.assertEqual(CatalogChange.objects.count(), total + 1)
            transaction.set_rollback(True)
        self.assertEqual(CatalogChange.objects.count(), total)


class CatalogOperationsTests(TestCase):
    url = "/api/admin/v1/hiking/cache-events/"

    def setUp(self):
        self.a = get_user_model().objects.create_superuser("a")
        self.b = get_user_model().objects.create_superuser("b")
        self.client = APIClient()

    def test_second_approver_and_no_restore(self):
        from uuid import uuid4

        from .models import CatalogChange

        self.assertIn(self.client.get(self.url).status_code, [401, 403])
        d = Destination.objects.create(name="P", region_code="CN", status="published")
        self.client.force_authenticate(self.a)
        data = self.client.get(self.url).json()["data"]
        event = data["events"][0]
        body = {
            "action": "request",
            "request_id": str(uuid4()),
            "id": event["event_id"],
        }
        row = self.client.post(self.url, body, format="json").json()["data"]
        self.assertEqual(
            self.client.post(self.url, body, format="json").json()["data"], row
        )
        action = {"action": "approve", "id": row["id"]}
        self.assertEqual(
            self.client.post(self.url, action, format="json").status_code, 403
        )
        self.client.force_authenticate(self.b)
        self.assertEqual(
            self.client.post(self.url, action, format="json").status_code, 200
        )
        self.assertEqual(
            CatalogChange.objects.filter(target=d.uuid, operation="invalidate").count(),
            2,
        )
        self.assertEqual(
            self.client.post(self.url, action, format="json").status_code, 409
        )

    @override_settings(
        HIKING_CHANGE_CONSUMERS={
            "test": "placeholder.handler",
            "other": "other.handler",
        }
    )
    def test_independent_delivery_retry(self):
        from unittest.mock import Mock, patch

        from django.utils import timezone

        from .catalog_operations import drain_deliveries
        from .models import CatalogDelivery

        Destination.objects.create(name="P", region_code="CN", status="published")
        success = Mock()
        failing = Mock(side_effect=RuntimeError("do not expose payload"))
        with patch(
            "hiking_routes.catalog_operations.import_string",
            side_effect=lambda name: success if name == "other.handler" else failing,
        ):
            for _ in range(6):
                CatalogDelivery.objects.update(next_at=timezone.now())
                drain_deliveries()
        self.assertEqual(success.call_count, 1)
        task = CatalogDelivery.objects.get(consumer="test")
        self.assertEqual((task.state, task.error_code), ("failed", "RuntimeError"))
        self.client.force_authenticate(self.a)
        self.assertEqual(
            self.client.post(
                self.url, {"action": "retry", "id": task.pk}, format="json"
            ).status_code,
            200,
        )
        with patch(
            "hiking_routes.catalog_operations.import_string", return_value=success
        ):
            self.assertEqual(drain_deliveries(), 1)
        self.assertEqual(CatalogDelivery.objects.filter(state="sent").count(), 2)
