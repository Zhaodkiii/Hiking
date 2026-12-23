"""Admission control for catalog reads. No shared cache or broker dependency."""

from random import randint
from threading import Lock

from django.conf import settings
from django.db import DEFAULT_DB_ALIAS
from django.http import JsonResponse


class PrimaryCatalogRouter:
    """Catalog access checks must use the writer, even when replicas are added."""

    def db_for_read(self, model, **hints):
        # A route withdrawal also invalidates message references in the same
        # transaction. A replica could miss a reference or revive an old grant.
        if model._meta.app_label in {"hiking_routes", "file_manager", "accounts", "map_chat"}:
            return DEFAULT_DB_ALIAS
        return None


def unavailable(code, status):
    response = JsonResponse(
        {"code": status * 10, "msg": code, "data": None}, status=status
    )
    response["Cache-Control"] = "private, no-store"
    response["Retry-After"] = str(randint(2, 5))
    return response


class CatalogGuard:
    """Nonblocking, per-process limits. Sync checks and uploads never queue behind browse."""

    def __init__(self, get_response):
        self.get_response = get_response
        self._lock = Lock()
        self._active = {}

    def __call__(self, request):
        try:
            return self.get_response(request)
        finally:
            key = getattr(request, "_catalog_slot", None)
            if key is not None:
                with self._lock:
                    self._active[key] -= 1
                    if self._active[key] == 0:
                        del self._active[key]
                del request._catalog_slot

    def process_view(self, request, callback, args, kwargs):
        cls = getattr(callback, "view_class", None)
        public_read = request.method in ("GET", "HEAD") and getattr(
            cls, "cache_projection", None
        ) in {"routes", "regions", "destinations", "detail"}
        if not public_read and not getattr(cls, "requires_catalog_authority", False):
            return None
        if not settings.HIKING_CATALOG_AUTHORITY_READY:
            return unavailable("CATALOG_AUTHORITY_UNAVAILABLE", 503)
        if not public_read:
            return None
        ceiling = settings.HIKING_BROWSE_MAX_ACTIVE
        if not ceiling:
            return None
        # Never keep raw queries, account IDs or arbitrary path strings.
        key = (cls.__name__, tuple(sorted(kwargs.items())))
        with self._lock:
            count = self._active.get(key, 0)
            if sum(self._active.values()) >= ceiling or count >= max(1, ceiling // 2):
                return unavailable("BROWSE_BUSY", 429)
            self._active[key] = count + 1
            request._catalog_slot = key
        return None
