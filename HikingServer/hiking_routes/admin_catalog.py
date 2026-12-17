"""Read models for the route operations workspace."""
from uuid import UUID

from django.db.models import F, Q
from django.shortcuts import get_object_or_404
from rest_framework import serializers

from common.response import success_response

from . import services
from .models import Route, RouteVersion
from .serializers import ListInput
from .views import ManagementJSONView, page, validated


class AdminRouteFilters(ListInput):
    owner_id = serializers.IntegerField(min_value=1, required=False)
    status = serializers.ChoiceField(choices=Route.Status.choices, required=False)


def permitted_versions(user):
    query = RouteVersion.objects.select_related("route", "primary_destination").defer(
        "geometry", "elevation_profile", "public_waypoints", "public_photos",
    )
    regions = services.operator_regions(user)
    if regions:
        query = query.filter(
            primary_destination__region_code__in=regions,
            route__destination__region_code__in=regions,
        )
    return query


def summary(version, operator=None):
    from .community import allowed
    route = version.route
    return {
        "id": str(route.uuid),
        "version_id": str(version.uuid),
        "version_no": version.version_no,
        "title": version.title,
        "description": version.description,
        "destination_id": str(version.primary_destination.uuid) if version.primary_destination_id else None,
        "destination_name": version.primary_destination.name if version.primary_destination_id else None,
        "difficulty": version.difficulty,
        "distance_m": version.distance_m,
        "ascent_m": version.ascent_m,
        "estimated_duration_s": version.estimated_duration_s,
        "status": route.status,
        "owner_id": route.owner_id if operator and allowed(operator, "view") else None,
        "origin": "operator" if route.owner_id is None else "user",
        "updated_at": route.updated_at,
    }


class AdminRouteCatalog(ManagementJSONView):
    def get(self, request):
        self.require(request, "view")
        filters = validated(AdminRouteFilters, request.query_params)
        rows = permitted_versions(request.user).filter(route__published_version_id=F("pk"))
        if filters.get("owner_id"):
            from .community import require
            require(request.user, "view")
            rows = rows.filter(route__owner_id=filters["owner_id"])
        if filters.get("status"):
            rows = rows.filter(route__status=filters["status"])
        if filters["region"]:
            rows = rows.filter(primary_destination__region_code=filters["region"])
        if filters["q"]:
            matches = Q(title__icontains=filters["q"])
            try:
                matches |= Q(route__uuid=UUID(filters["q"]))
            except ValueError:
                pass
            rows = rows.filter(matches)
        versions, cursor = page(request, rows.order_by("-route__updated_at", "-pk"), filters)
        return success_response({"items": [summary(version, request.user) for version in versions], "next_cursor": cursor})


class AdminRouteVersions(ManagementJSONView):
    def get(self, request, route_id):
        self.require(request, "view")
        filters = validated(ListInput, request.query_params)
        rows = permitted_versions(request.user).filter(route__uuid=route_id)
        get_object_or_404(rows, route__published_version_id=F("pk"))
        versions, cursor = page(request, rows.order_by("-version_no"), filters)
        return success_response({"items": [summary(version, request.user) for version in versions], "next_cursor": cursor})


class AdminRouteVersionDetail(ManagementJSONView):
    def get(self, request, route_id, version_id):
        self.require(request, "view")
        version = get_object_or_404(permitted_versions(request.user), route__uuid=route_id, uuid=version_id)
        return success_response({**summary(version, request.user), "geometry": version.geometry})
