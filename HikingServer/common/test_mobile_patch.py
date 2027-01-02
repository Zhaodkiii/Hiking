from django.test import RequestFactory, SimpleTestCase
from common.middleware.mobile_patch import MobilePatchMiddleware


class MobilePatchTest(SimpleTestCase):
    def apply(self, path, method="POST", verb="PATCH", content="application/json"):
        request = RequestFactory().generic(
            method, "/api/v1/" + path, data=b"{}", content_type=content,
            HTTP_X_HIKING_METHOD=verb, HTTP_IF_MATCH='"43"', HTTP_IDEMPOTENCY_KEY="key",
        )
        result = MobilePatchMiddleware(lambda req: req)(request)
        self.assertEqual(result.META["REQUEST_METHOD"], result.method)
        self.assertEqual(result.headers["If-Match"], '"43"')
        self.assertEqual(result.headers["Idempotency-Key"], "key")
        self.assertEqual(result.body, b"{}")
        return result.method

    def test_json_patch(self):
        key = "13841902-c4f7-4a66-a972-2be1428a69f7"
        for path in ("notifications/preferences/", f"hiking/plans/{key}/",
                     f"hiking/map-chat/rooms/{key}/me/", "hiking/map-chat/me/contact-settings/"):
            self.assertEqual(self.apply(path), "PATCH")

    def test_no_other_method_or_resource(self):
        for path in ("auth/logout/", "hiking/plans/", "hiking/map-chat/rooms/invalid/me/",
                     "notifications/preferences/extra/", "deactivation/"):
            self.assertEqual(self.apply(path), "POST")
        path = "notifications/preferences/"
        self.assertEqual(self.apply(path, "GET"), "GET")
        self.assertEqual(self.apply(path, verb="DELETE"), "POST")
        self.assertEqual(self.apply(path, content="text/plain"), "POST")
