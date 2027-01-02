"""HK-31: single post-render decision point for API cache eligibility.

Responses not explicitly enrolled remain private and non-reusable. The view
always runs, so neither a stale ETag nor a shared lookup can bypass visibility.
"""

import logging

from django.conf import settings
from django.http import HttpResponseNotModified
from django.utils.cache import patch_vary_headers
from django.utils.http import http_date

from common.http_cache import build_etag, etag_matches

log = logging.getLogger("hiking.cache")
# Fresh seconds, maximum age inclusive of the stale interval.
POLICY = {
    "regions": (86400, 604800),
    "destinations": (1800, 604800),
    "routes": (300, 86400),
    "detail": (3600, 604800),
    "search": (600, 7200),
    "files": (0, 0),
}
VARY = ("Accept", "Accept-Language", "Accept-Encoding", "Cookie", "Authorization")


class RepresentationCacheMiddleware:
    def __init__(self, get_response):
        self.get_response = get_response

    def __call__(self, request):
        response = self.get_response(request)
        if not request.path_info.startswith("/api/"):
            return response
        match = request.resolver_match
        view = getattr(match.func, "view_class", None) if match else None
        policy = getattr(view, "cache_projection", None)
        if (
            request.method not in {"GET", "HEAD"}
            or response.status_code != 200
            or policy not in settings.HIKING_CACHE_PROJECTIONS
            or policy not in POLICY
            or response.streaming
            or response.cookies
            or response.has_header("Cache-Control")
            or response.get("Content-Type", "").split(";")[0] != "application/json"
            or not isinstance(getattr(response, "data", None), dict)
            or response.data.get("code") != 0
        ):
            response.setdefault("Cache-Control", "private, no-store")
            return response
        principal = None
        if policy == "files":
            principal = getattr(request.user, "pk", None)
            if principal is None:
                response["Cache-Control"] = "private, no-store"
                return response
        elif request.headers.get("Authorization") or request.headers.get("Cookie"):
            response["Cache-Control"] = "private, no-store"
            return response
        elif any(request.GET.getlist("q")):
            policy = "search"
        if policy not in settings.HIKING_CACHE_PROJECTIONS:
            response["Cache-Control"] = "private, no-store"
            return response
        fresh, maximum = POLICY[policy]
        data = response.data["data"]
        if (
            isinstance(data, dict)
            and data.get("items") == []
            and not data.get("destinations")
            and not data.get("clusters")
        ):
            fresh, maximum = 60, 60
        # Public cursors expire after one hour, with issuance rounded down by up to 30 min.
        if policy in {"regions", "destinations"} and isinstance(data, dict) and data.get("next_cursor"):
            fresh = min(fresh, 1500)
            maximum = fresh
        if policy == "files":
            response["Cache-Control"] = "private, no-cache"
        else:
            directives = ["private", f"max-age={fresh}"]
            if maximum > fresh:
                directives.extend(
                    [
                        f"stale-while-revalidate={maximum - fresh}",
                        f"stale-if-error={maximum - fresh}",
                    ]
                )
            response["Cache-Control"] = ", ".join(directives)
        patch_vary_headers(response, VARY)
        vary = sorted(field.strip().lower() for field in response["Vary"].split(","))
        if set(vary) - {
            field.lower() for field in (*VARY, "Origin")
        } or request.headers.get("Range"):
            response["Cache-Control"] = "private, no-store"
            return response
        # Raw authorization tokens and cookies must never become identity keys.
        tag = build_etag(
            {
                "path": request.path_info,
                "query": sorted(request.GET.lists()),
                "principal": principal,
                "vary": [
                    (key, request.headers.get(key))
                    for key in vary
                    if key not in {"authorization", "cookie"}
                ],
            },
            response.content,
        )
        response["ETag"] = tag
        response.setdefault("Date", http_date())
        if etag_matches(request.headers.get("If-None-Match"), tag):
            result = HttpResponseNotModified()
            for name, value in response.items():
                if name.lower() not in {
                    "content-type",
                    "content-length",
                    "content-encoding",
                    "transfer-encoding",
                }:
                    result[name] = value
            response = result
        log.debug(
            "conditional projection=%s status=%d bytes=%d",
            policy,
            response.status_code,
            len(response.content),
        )
        return response
