"""Version inventory and bounded public deltas. Live account data stays separate."""
from collections import defaultdict
from uuid import UUID

from django.conf import settings
from django.db import transaction
from rest_framework.permissions import AllowAny

from accounts.auth.authentication import SparkJWTAuthentication
from common.exceptions import APIError
from common.response import success_response
from map_chat.core import formal_account
from map_chat.rooms import discoverable_rooms, discovery_page

from . import services as s
from .views import JSONView, PublicJSONView
from .weather import forecast_enabled


def _ids(params, name):
    try:
        values = params.get(name, "").split(",")
        if len(values) > 20 or len(params.getlist(name)) != 1:
            raise ValueError
        return list(dict.fromkeys(UUID(value) for value in values))
    except ValueError as exc:
        raise APIError("INVALID_ARGUMENT", status_code=400) from exc


class SpatialCatalog(PublicJSONView):
    cache_projection = "routes"

    @transaction.atomic
    def get(self, request):
        params = request.query_params
        places_only = set(params) == {"places_only"} and params.get("places_only") == "1"
        if not places_only and params and set(params) not in ({"routes"}, {"destinations"}):
            raise APIError("INVALID_ARGUMENT", status_code=400)
        if "routes" in params:
            rows = s.summary_routes().filter(uuid__in=_ids(params, "routes"))
            return success_response({"items": [s.route_summary(r) for r in rows]})

        batch = "destinations" in params
        places = s.destination_query().filter(status="published").order_by("pk").defer("draft")
        routes = s.published_routes()
        rooms = discoverable_rooms()
        if batch:
            places = places.filter(uuid__in=_ids(params, "destinations"))
            place_ids = [place.pk for place in places]
            routes = routes.filter(destination_id__in=place_ids)
            rooms = rooms.filter(destination_id__in=place_ids)
        visible = defaultdict(set)
        versions = []
        for pk, rid, vid in routes.values_list("destination_id", "uuid", "published_version__uuid"):
            visible[pk].add(str(rid))
            if not batch and not places_only:
                versions.append({"id": str(rid), "version_id": str(vid)})
        active = {}
        if settings.IM_ENABLED:
            active = {pk: (str(uid), state) for pk, uid, state in rooms.values_list("destination_id", "uuid", "state")}
        entries = []
        for place in places:
            room_id, state = active.get(place.pk, (None, None))
            forecast = forecast_enabled(place)
            boundary = place.active_boundary
            token = s.fingerprint([
                place.revision, place.updated_at.isoformat(), place.name, place.center_lon, place.center_lat,
                place.region_code, place.summary, place.guide, sorted(a.alias for a in place.aliases.all()),
                place.published_count, sorted(visible[place.pk]), room_id, state, forecast,
                [str(boundary.uuid), boundary.revision, boundary.quality, boundary.__dict__["geometry"]]
                if boundary else None,
            ])
            if batch:
                entries.append({**s.destination_data(place), "token": token,
                                "guide": s.public_guide(place, visible[place.pk]), "forecast_available": forecast,
                                "room_id": room_id, "room_state": state})
            else:
                entries.append({"id": str(place.uuid), "token": token})
        return success_response({"items": entries} if batch else {"destinations": entries, "routes": versions})


class SpatialRooms(JSONView):
    authentication_classes = [SparkJWTAuthentication]
    permission_classes = [AllowAny]

    def get(self, request):
        if not settings.IM_ENABLED:
            raise APIError("IM_DISABLED", status_code=503)
        if request.user.is_authenticated and not formal_account(request.user):
            raise APIError("FORMAL_ACCOUNT_REQUIRED", status_code=403)
        ids = _ids(request.query_params, "ids")
        found = discoverable_rooms().in_bulk(ids, field_name="uuid")
        response = success_response(discovery_page(request.user, [found[uid] for uid in ids if uid in found]))
        response["Cache-Control"] = "private, no-store"
        return response
