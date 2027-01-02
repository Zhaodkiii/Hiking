"""Support partial updates from NetworkKit clients without a PATCH verb."""
import re

from django.utils.deprecation import MiddlewareMixin


# This is deliberately not a general method override. Only the four existing
# PATCH resources used by the phone client, with JSON and explicit intent.
_UUID = r"[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}"
_TARGET = re.compile(
    rf"/api/v1/(?:notifications/preferences|hiking/plans/{_UUID}"
    rf"|hiking/map-chat/(?:rooms/{_UUID}/me|me/contact-settings))/"
)


class MobilePatchMiddleware(MiddlewareMixin):
    def process_request(self, request):
        if (
            request.method == "POST"
            and request.headers.get("X-Hiking-Method") == "PATCH"
            and request.content_type == "application/json"
            and _TARGET.fullmatch(request.path_info)
        ):
            # Do this before logging, CSRF, authentication, permissions and
            # idempotency so they all see the same method as a native PATCH.
            request.method = request.META["REQUEST_METHOD"] = "PATCH"
