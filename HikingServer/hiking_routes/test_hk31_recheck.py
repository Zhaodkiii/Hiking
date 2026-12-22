"""HK-31 fault and recovery checks. No cloud or external consumer calls."""

from concurrent.futures import ThreadPoolExecutor
from datetime import timedelta
from io import StringIO
from types import SimpleNamespace
from unittest.mock import patch
from uuid import uuid4

from django.contrib.auth import get_user_model
from django.core.management import call_command
from django.http import HttpResponse
from django.test import RequestFactory, SimpleTestCase, TestCase, override_settings
from django.utils import timezone
from rest_framework.test import APIClient

from backoffice.models import AdminAuditLog
from common.middleware.catalog_guard import CatalogGuard
from common.middleware.representation_cache import RepresentationCacheMiddleware

from .catalog_operations import drain_deliveries
from .models import CatalogChange, CatalogDelivery, Route

API = "/api/v1/hiking/"


class ContractRecheck(TestCase):
    @classmethod
    def setUpTestData(cls):
        call_command("seed_hiking_routes", "--demo", stdout=StringIO())
        cls.route = Route.objects.filter(
            status="published", destination__isnull=False
        ).first()
        cls.detail = API + f"routes/{cls.route.uuid}/"

    def test_t034_contradictory_date_and_match_list(self):
        first = self.client.get(self.detail)
        for method in (self.client.get, self.client.head):
            for tag in ('"a,b", ' + first["ETag"][2:], first["ETag"], "*"):
                reply = method(
                    self.detail,
                    HTTP_IF_NONE_MATCH=tag,
                    HTTP_IF_MODIFIED_SINCE="Thu, 01 Jan 1970 00:00:01 GMT",
                )
                self.assertEqual(reply.status_code, 304)
                self.assertFalse(reply.content)
            changed = method(
                self.detail,
                HTTP_IF_NONE_MATCH='"old"',
                HTTP_IF_MODIFIED_SINCE="Thu, 01 Jan 2099 00:00:01 GMT",
            )
            self.assertEqual(changed.status_code, 200)
            missing = method(API + f"routes/{uuid4()}/", HTTP_IF_NONE_MATCH="*")
            self.assertEqual(missing.status_code, 404)

    def test_t033_encoding_and_language(self):
        first = self.client.get(
            self.detail, HTTP_ACCEPT_ENCODING="gzip", HTTP_ACCEPT_LANGUAGE="zh"
        )
        self.assertTrue(first["ETag"].startswith("W/"))
        for encoding, language, expected in [
            ("br", "zh", 200),
            ("gzip", "en", 200),
            ("gzip", "zh", 304),
        ]:
            self.assertEqual(
                self.client.get(
                    self.detail,
                    HTTP_ACCEPT_ENCODING=encoding,
                    HTTP_ACCEPT_LANGUAGE=language,
                    HTTP_IF_NONE_MATCH=first["ETag"],
                ).status_code,
                expected,
            )

    def test_t037_same_second_parent_change_removal_and_unrelated_projection(self):
        urls = [
            self.detail,
            API + "routes/",
            API + "routes/?explore=true",
            API + "regions/",
        ]
        with patch("django.utils.timezone.now", return_value=timezone.now()):
            initial = {url: self.client.get(url)["ETag"] for url in urls}
            place = self.route.destination
            place.name += " 修订"
            place.save()
            for url in urls:
                r = self.client.get(url, HTTP_IF_NONE_MATCH=initial[url])
                self.assertEqual(
                    r.status_code, 304 if url.endswith("regions/") else 200
                )
                if r.status_code == 200:
                    self.assertNotEqual(r["ETag"], initial[url])
                    initial[url] = r["ETag"]
            self.route.status = "withdrawn"
            self.route.save()
            self.assertEqual(
                self.client.get(
                    self.detail, HTTP_IF_NONE_MATCH=initial[self.detail]
                ).status_code,
                404,
            )
            for url in urls[1:3]:
                response = self.client.get(url, HTTP_IF_NONE_MATCH=initial[url])
                self.assertEqual(response.status_code, 200)
                self.assertNotEqual(response["ETag"], initial[url])
                self.assertNotIn(str(self.route.uuid), response.content.decode())

    def test_t037_remove_non_latest_and_reorder(self):
        from file_manager.models import ManagedFile

        user = get_user_model().objects.create_user("u")
        client = APIClient()
        client.force_authenticate(user)
        now = timezone.now()
        with patch("django.utils.timezone.now", return_value=now):
            items = [
                ManagedFile.objects.create(user=user, original_name=str(i))
                for i in range(3)
            ]
            url = "/api/v1/files/"
            old = client.get(url)
            self.assertEqual(old.status_code, 200)
            items[1].soft_delete()
            removed = client.get(url, HTTP_IF_NONE_MATCH=old["ETag"])
            self.assertEqual(removed.status_code, 200)
            self.assertNotEqual(removed["ETag"], old["ETag"])
            ManagedFile.objects.filter(pk=items[0].pk).update(
                created_at=now + timedelta(microseconds=1)
            )
            sorted_page = client.get(url, HTTP_IF_NONE_MATCH=removed["ETag"])
            self.assertEqual(sorted_page.status_code, 200)
            self.assertNotEqual(sorted_page["ETag"], removed["ETag"])

    def test_t038_t087_writer_pin_and_failover(self):
        tag = self.client.get(self.detail)["ETag"]

        class LaggingReplica:
            def db_for_read(self, *args, **kwargs):
                return "stale"

        with override_settings(
            DATABASE_ROUTERS=[
                "common.middleware.catalog_guard.PrimaryCatalogRouter",
                LaggingReplica(),
            ]
        ):
            self.assertEqual(Route.objects.all().db, "default")
            self.route.status = "withdrawn"
            self.route.save()
            with override_settings(HIKING_CATALOG_AUTHORITY_READY=False):
                for url in (
                    self.detail,
                    API + "resource-changes/",
                    self.detail + "versions/1/offline-manifest/",
                ):
                    result = self.client.get(url, HTTP_IF_NONE_MATCH=tag)
                    self.assertEqual(result.status_code, 503)
                    self.assertNotIn("ETag", result)
                    self.assertIn("no-store", result["Cache-Control"])
                self.assertEqual(
                    self.client.post(
                        API + f"route-versions/{uuid4()}/file-links/"
                    ).status_code,
                    503,
                )
            self.assertEqual(
                self.client.get(self.detail, HTTP_IF_NONE_MATCH=tag).status_code, 404
            )

    def test_t084_projection_rollback(self):
        tag = self.client.get(self.detail)["ETag"]
        with override_settings(HIKING_CACHE_PROJECTIONS={"regions", "routes"}):
            self.assertIn("ETag", self.client.get(API + "routes/"))
            for headers in ({}, {"HTTP_IF_NONE_MATCH": tag}):
                r = self.client.get(self.detail, **headers)
                self.assertEqual(r.status_code, 200)
                self.assertNotIn("ETag", r)
                self.assertIn("no-store", r["Cache-Control"])
        with override_settings(HIKING_CACHE_PROJECTIONS=set()):
            self.assertNotIn("ETag", self.client.get(API + "routes/"))
            self.route.status = "withdrawn"
            self.route.save()
            self.assertEqual(
                self.client.get(self.detail, HTTP_IF_NONE_MATCH=tag).status_code, 404
            )
        self.assertEqual(
            self.client.get(self.detail, HTTP_IF_NONE_MATCH=tag).status_code, 404
        )

    @override_settings(
        HIKING_CHANGE_CONSUMERS={"south": "south.send", "north": "north.send"},
        HIKING_CHANGE_REGIONS={"south": "华南", "north": "华北"},
    )
    def test_t064_t068_partial_failure_replay_and_review(self):
        url = "/api/admin/v1/hiking/cache-events/"
        admin = APIClient()
        a = get_user_model().objects.create_superuser("op1")
        b = get_user_model().objects.create_superuser("op2")
        admin.force_authenticate(a)
        self.route.status = "withdrawn"
        self.route.save()
        source = CatalogChange.objects.get(operation="deny", target=self.route.uuid)
        self.assertEqual(
            self.client.get(self.detail, HTTP_IF_NONE_MATCH="*").status_code, 404
        )
        accepted = set()
        attempts = []

        def load(name):
            def deliver(event):
                key = (name, event["event_id"])
                attempts.append(key)
                if name == "south.send":
                    raise TimeoutError()
                if key not in accepted:
                    accepted.add(key)
                    raise SystemExit()

            return deliver

        with patch("hiking_routes.catalog_operations.import_string", side_effect=load):
            with self.assertRaises(SystemExit):
                drain_deliveries()
            for _ in range(6):
                CatalogDelivery.objects.update(next_at=timezone.now())
                drain_deliveries()
        self.assertEqual(len(accepted), 1)
        self.assertEqual(attempts.count(next(iter(accepted))), 2)
        row = admin.get(url, {"target": str(self.route.uuid)}).json()["data"]["events"][
            0
        ]
        self.assertEqual(
            row["impact"],
            {"consumers": 2, "related_routes": 1, "offline_devices": None},
        )
        self.assertEqual(
            {d["region"]: d["state"] for d in row["deliveries"]},
            {"华南": "failed", "华北": "sent"},
        )
        for task in row["deliveries"]:
            r = admin.post(url, {"action": "retry", "id": task["id"]}, format="json")
            self.assertEqual(r.status_code, 200 if task["state"] == "failed" else 409)
        with patch(
            "hiking_routes.catalog_operations.import_string",
            return_value=lambda e: accepted.add(("south.send", e["event_id"])),
        ):
            self.assertEqual(drain_deliveries(), 1)
        self.assertEqual(len(accepted), 2)
        request = {"action": "request", "id": source.pk, "request_id": str(uuid4())}
        review = admin.post(url, request, format="json").json()["data"]
        admin.force_authenticate(b)
        self.assertEqual(
            admin.post(
                url, {"action": "approve", "id": review["id"]}, format="json"
            ).status_code,
            200,
        )
        self.assertEqual(CatalogChange.objects.latest("id").operation, "deny")
        self.assertEqual(
            set(AdminAuditLog.objects.values_list("action", flat=True)),
            {
                "catalog.refresh.retry",
                "catalog.refresh.approve",
                "catalog.refresh.request",
            },
        )
        review = admin.post(
            url, {**request, "request_id": str(uuid4())}, format="json"
        ).json()["data"]
        self.route.status = "published"
        self.route.save()
        admin.force_authenticate(a)
        self.assertEqual(
            admin.post(
                url, {"action": "approve", "id": review["id"]}, format="json"
            ).status_code,
            409,
        )

    @override_settings(HIKING_CHANGE_CONSUMERS={"edge": "local.handler"})
    def test_t064_skip_queued_restore_after_newer_denial(self):
        for status in ("withdrawn", "published", "withdrawn"):
            self.route.status = status
            self.route.save()
        called = []
        with patch(
            "hiking_routes.catalog_operations.import_string", return_value=called.append
        ):
            self.assertEqual(drain_deliveries(), 3)
        self.assertEqual([event["operation"] for event in called], ["deny", "deny"])
        self.assertEqual(
            CatalogDelivery.objects.get(event__operation="restore").state, "superseded"
        )

    def test_t065_expired_cursor_and_deny(self):
        url = API + "resource-changes/"
        cursor = self.client.get(url).json()["data"]["next_cursor"]
        self.route.status = "withdrawn"
        self.route.save()
        with patch(
            "django.core.signing.time.time",
            return_value=(timezone.now() + timedelta(days=31)).timestamp(),
        ):
            page = self.client.get(url, {"cursor": cursor}).json()["data"]
        self.assertTrue(page["reset_required"])
        self.assertEqual([e["operation"] for e in page["events"]], ["deny"])
        self.assertEqual(
            self.client.post(
                url,
                {"version_ids": [str(self.route.published_version.uuid)]},
                content_type="application/json",
            ).json()["data"]["visible_version_ids"],
            [],
        )


class HeaderAndAdmissionChecks(SimpleTestCase):
    def test_t033_t039_t040_untrusted_variation_and_cookie(self):
        factory = RequestFactory()
        for vary, cookie, code in [
            ("*", False, 0),
            ("Vary-Unknown", False, 0),
            ("", True, 0),
            ("", False, 412),
        ]:
            response = HttpResponse(b"{}", content_type="application/json")
            response.data = {"code": code, "data": {}}
            if vary:
                response["Vary"] = vary
            if cookie:
                response.set_cookie("session", "private")
            request = factory.get(API + "routes/", HTTP_IF_NONE_MATCH="*")
            request.resolver_match = SimpleNamespace(
                func=SimpleNamespace(
                    view_class=SimpleNamespace(cache_projection="routes")
                )
            )
            result = RepresentationCacheMiddleware(
                lambda req, response=response: response
            )(request)
            self.assertEqual(result.status_code, 200)
            self.assertIn("no-store", result["Cache-Control"])
            self.assertNotIn("ETag", result)

    @override_settings(HIKING_BROWSE_MAX_ACTIVE=8)
    def test_t041_t085_t086_hotspot_shedding_and_recovery(self):
        factory = RequestFactory()

        class Detail:
            cache_projection = "detail"

        view = SimpleNamespace(view_class=Detail)
        guard = CatalogGuard(lambda r: HttpResponse())
        path = {"route_id": uuid4()}
        live = [factory.get("/") for _ in range(4)]
        for r in live:
            self.assertIsNone(guard.process_view(r, view, (), path))

        def request(n):
            r = factory.get("/")
            response = guard.process_view(r, view, (), path)
            return (response.status_code, response["Retry-After"])

        with ThreadPoolExecutor(max_workers=16) as pool:
            for size in (32, 128, 512):
                results = list(pool.map(request, range(size)))
                self.assertTrue(
                    all(code == 429 and 2 <= int(wait) <= 5 for code, wait in results)
                )
        sync = factory.get("/")
        self.assertIsNone(
            guard.process_view(
                sync,
                SimpleNamespace(
                    view_class=SimpleNamespace(requires_catalog_authority=True)
                ),
                (),
                {},
            )
        )
        self.assertIsNone(guard.process_view(factory.post("/"), view, (), path))
        for r in live:
            guard(r)
        self.assertIsNone(guard.process_view(factory.get("/"), view, (), path))
