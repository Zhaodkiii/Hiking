from datetime import timedelta
from uuid import uuid4, UUID
from django.conf import settings
from django.db import transaction
from itertools import islice
import re

from django.core import signing
from django.db.models import F, Q
from django.shortcuts import get_object_or_404
from django.utils import timezone
from rest_framework.parsers import JSONParser
from rest_framework.permissions import AllowAny, IsAuthenticated
from rest_framework.renderers import JSONRenderer
from rest_framework.views import APIView

from common.exceptions import APIError
from common.response import success_response

from . import serializers as inputs
from . import services as s
from hiking_records.views import PrivateJSONView
from .nearby import nearby_routes
from .place_index import ROLES, current_links, roles
from .models import Destination, FieldSimulation


def validated(serializer_class, data):
    serializer = serializer_class(data=data)
    serializer.is_valid(raise_exception=True)
    return serializer.validated_data


class BrowseCursorSigner(signing.TimestampSigner):
    """Group public pagination tokens within thirty minutes, preserving signed expiry."""
    def timestamp(self):
        now = int(timezone.now().timestamp())
        return signing.b62_encode(now - now % 1800)


def page(request, records, filters):
    scope = s.fingerprint([request.path, {key: value for key, value in filters.items() if key != "cursor"}])
    limit = filters["limit"]
    cursor = filters.get("cursor")
    offset = 0
    if cursor:
        try:
            payload = signing.loads(cursor, salt="hiking.routes.cursor", max_age=3600)
            if payload["scope"] != scope:
                raise signing.BadSignature
            offset = payload["offset"]
        except signing.BadSignature as exc:
            raise APIError("INVALID_CURSOR", status_code=400) from exc
    if hasattr(records, "query"):
        rows = list(records[offset:offset + limit + 1])
    else:
        rows = list(islice(records, offset, offset + limit + 1))
    next_cursor = None
    if len(rows) > limit:
        signer = BrowseCursorSigner if getattr(request.parser_context["view"], "cache_projection", None) else signing.TimestampSigner
        next_cursor = signer(salt="hiking.routes.cursor").sign_object({"scope": scope, "offset": offset + limit})
    return rows[:limit], next_cursor


class JSONView(APIView):
    parser_classes = [JSONParser]
    renderer_classes = [JSONRenderer]


class PublicJSONView(JSONView):
    authentication_classes = []
    permission_classes = [AllowAny]


class ManagementJSONView(JSONView):
    permission_classes = [IsAuthenticated]

    def require(self, request, capability):
        actions = s.capabilities(request.user)
        if capability not in actions:
            raise APIError("ACTION_NOT_ALLOWED", status_code=403)
        return actions

    def finalize_response(self, request, response, *args, **kwargs):
        response = super().finalize_response(request, response, *args, **kwargs)
        response["Cache-Control"] = "private, no-store"
        return response


class Capabilities(ManagementJSONView):
    def get(self, request):
        return success_response({"allowed_actions": s.capabilities(request.user)})


class DestinationList(JSONView):
    cache_projection = "destinations"

    permission_classes = [AllowAny]

    def get_permissions(self):
        return [IsAuthenticated()] if self.request.method == "POST" else super().get_permissions()

    def get(self, request):
        filters = validated(inputs.ListInput, request.query_params)
        query = s.search_destinations(
            s.destination_query().filter(status=Destination.Status.PUBLISHED), filters["q"], filters["region"]
        )
        rows, cursor = page(request, query, filters)
        items = []
        for row in rows:
            item = s.destination_data(row)
            # Keep the list light without making a partial guide look like a complete guide.
            guide = row.guide or {}
            photos = guide.get("photos") or []
            cover = photos[0] if photos else next(
                (point["photo_url"] for point in guide.get("sights", []) if point.get("photo_url")), None
            )
            if cover:
                item["cover_photo_url"] = cover
            items.append(item)
        return success_response({"items": items, "next_cursor": cursor})

    def post(self, request):
        values = validated(inputs.DestinationProposalInput, request.data)
        if Destination.objects.filter(
            created_by=request.user, status=Destination.Status.DRAFT,
            created_at__gte=timezone.now() - timedelta(days=1),
        ).count() >= 10:
            raise APIError("RATE_LIMITED", status_code=429)
        query = (
            s.destination_query().filter(status=Destination.Status.PUBLISHED, region_code=values["region_code"])
        )
        duplicates = [
            s.destination_data(row) for row in s.search_destinations(query, values["name"], "")[:8]
        ]
        destination = s.new_destination(request.user, values)
        return success_response({"id": str(destination.uuid), "draft_revision": 1, "duplicate_candidates": duplicates}, status_code=201)


class DestinationDetail(PublicJSONView):
    cache_projection = "destinations"

    def get(self, request, destination_id):
        row = get_object_or_404(
            s.destination_query().filter(status__in=(Destination.Status.PUBLISHED, Destination.Status.MERGED)), uuid=destination_id
        )
        original_id = row.uuid
        checked = set()
        while row.status == Destination.Status.MERGED and row.merged_into_id and row.pk not in checked:
            checked.add(row.pk)
            row = get_object_or_404(s.destination_query(), pk=row.merged_into_id)
        if row.status != Destination.Status.PUBLISHED:
            raise APIError("DESTINATION_NOT_FOUND", status_code=404)
        data = s.destination_data(row)
        data["region_name"] = REGION_NAMES.get(row.region_code, row.region_code)
        from .weather import forecast_enabled
        data["guide"] = s.public_guide(row)
        data["forecast_available"] = forecast_enabled(row)
        if row.uuid != original_id:
            data["redirected_from_id"] = str(original_id)
        return success_response(data)


REGION_NAMES = {
    "CN-CQ-CQ": "重庆市",
    "CN-FJ-QZ": "福建省 · 泉州市",
    "CN-GD-DG": "广东省 · 东莞市",
    "CN-GD-FS": "广东省 · 佛山市",
    "CN-GD-GZ": "广东省 · 广州市",
    "CN-GD-SZ": "广东省 · 深圳市",
    "CN-HA-ZZ": "河南省 · 郑州市",
    "CN-HB-WH": "湖北省 · 武汉市",
    "CN-HE-TS": "河北省 · 唐山市",
    "CN-JS-CZ": "江苏省 · 常州市",
    "CN-JS-NJ": "江苏省 · 南京市",
    "CN-JS-NT": "江苏省 · 南通市",
    "CN-JS-SZ": "江苏省 · 苏州市",
    "CN-JS-WX": "江苏省 · 无锡市",
    "CN-JS-XZ": "江苏省 · 徐州市",
    "CN-LN-DL": "辽宁省 · 大连市",
    "CN-SC-CD": "四川省 · 成都市",
    "CN-SD-JN": "山东省 · 济南市",
    "CN-SD-YT": "山东省 · 烟台市",
    "CN-SH-SH": "上海市",
    "CN-SN-XA": "陕西省 · 西安市",
    "CN-ZJ-HZ": "浙江省 · 杭州市",
    "CN-ZJ-NB": "浙江省 · 宁波市",
    "CN-ZJ-WZ": "浙江省 · 温州市",
    "CN-BJ-BJ": "北京市",
    "CN-TJ-TJ": "天津市",
    "CN-HN-CS": "湖南省 · 长沙市",
    "CN-SD-QD": "山东省 · 青岛市",
    "CN-FJ-FZ": "福建省 · 福州市",
    "CN-AH-HF": "安徽省 · 合肥市",
    "CN-AH-TC": "安徽省 · 天长市",
    "CN-JX": "江西省",
    "CN-JX-PX": "江西省 · 萍乡市",
    "CN-YN-DQ": "云南省 · 迪庆州 · 德钦县",
}


def region_page(request, codes, filters):
    rows, cursor = page(request, codes, filters)
    return success_response({"items": [
        {"region_code": code, "name": REGION_NAMES.get(code, code), "parent_code": None} for code in rows
    ], "next_cursor": cursor})


class Regions(PublicJSONView):
    cache_projection = "regions"

    def get(self, request):
        filters = validated(inputs.ListInput, request.query_params)
        query = s.visible_destinations().values_list("region_code", flat=True).distinct().order_by("region_code")
        if filters["q"]:
            matching_codes = [code for code, name in REGION_NAMES.items() if filters["q"] in name]
            query = query.filter(Q(region_code__icontains=filters["q"]) | Q(region_code__in=matching_codes))
        return region_page(request, query, filters)


class AdminRegions(ManagementJSONView):
    def get(self, request):
        self.require(request, "view")
        filters = validated(inputs.ListInput, request.query_params)
        codes = s.operator_regions(request.user)
        if not codes:
            existing = Destination.objects.order_by().values_list("region_code", flat=True).distinct()
            codes = set(REGION_NAMES).union(existing)
        term = filters["q"].casefold()
        matches = sorted(code for code in codes if term in code.casefold() or term in REGION_NAMES.get(code, "").casefold())
        return region_page(request, matches, filters)


class RouteList(PublicJSONView):
    cache_projection = "routes"

    def get(self, request, destination_id=None):
        filters = validated(inputs.RouteListInput, request.query_params)
        destination = get_object_or_404(s.visible_destinations(), uuid=destination_id) if destination_id else None
        relation = filters.get("relation")
        links = None
        if destination and relation and filters["purpose"] == "browse":
            links = current_links().filter(destination=destination, source__version__isnull=False)
            field = ROLES.get(relation)
            if field:
                links = links.filter(**{field: True})
            match = Q(published_version_id__in=links.values("source__version_id"))
            if not field:
                match |= Q(destination=destination)
            query = s.summary_routes().filter(match)
        else:
            query = s.summary_routes(destination)
        rows, cursor = page(request, s.route_filters(query, filters), filters)
        explore = filters.get("explore") and destination is None and filters["purpose"] == "browse"
        by_version = {}
        if links is not None:
            by_version = {link.source.version_id: roles(link) for link in links.filter(
                source__version_id__in=[row.published_version_id for row in rows]).select_related("source")}
        items = []
        for row in rows:
            item = s.route_summary(row)
            if row.published_version_id in by_version:
                item["place_match"] = by_version[row.published_version_id]
            items.append(item)
        if destination and filters.get("gallery") and items:
            from .map_window import destination_gallery
            destination_gallery(items, destination.uuid)
        result = {"items": items, "next_cursor": cursor}
        if explore or filters.get("include_destinations"):
            places = s.destination_query().select_related(None).defer("draft").filter(
                status=Destination.Status.PUBLISHED
            )
            extras = []
            if explore:
                standalone = s.search_destinations(places.filter(published_count=0), filters["q"], filters["region"])
                extras, extra_cursor = page(request, standalone, filters)
                result["next_cursor"] = cursor or extra_cursor
            parents = places.filter(pk__in={row.destination_id for row in rows if row.destination_id})
            result["destinations"] = [
                {
                    "id": str(place.uuid), "name": place.name, "region_code": place.region_code,
                    "center_lon": place.center_lon, "center_lat": place.center_lat,
                    "status": place.status, "revision": place.revision, "summary": place.summary,
                    "aliases": [alias.alias for alias in place.aliases.all()],
                    "published_route_count": place.published_count,
                    "guide": {"photos": (place.guide or {}).get("photos", [])},
                } for place in [*parents.order_by("id"), *extras]
            ]
        return success_response(result)


class MyPlaceActivities(PrivateJSONView):
    def get(self, request):
        filters = validated(inputs.PlaceActivityInput, request.query_params)
        # Filter ownership and current revision before pagination. Never return raw GPS points.
        query = current_links().filter(
            source__activity__owner=request.user, source__activity__status="finished",
            source__activity__deleted_at=None, source__revision=F("source__activity__sync_revision"),
        ).select_related("destination", "source__activity")
        if "destination_id" in filters:
            query = query.filter(destination__uuid=filters["destination_id"])
        else:
            query = query.filter(source__activity__uuid=filters["activity_id"])
        field = ROLES.get(filters["relation"])
        if field:
            query = query.filter(**{field: True})
        rows, cursor = page(request, query.order_by("-source__activity__started_at", "-inside_m", "pk"),
                            {**{k: str(v) if k.endswith("_id") else v for k, v in filters.items()}, "owner": request.user.pk})
        items = []
        for link in rows:
            activity = link.source.activity
            items.append({
                "activity_id": str(activity.uuid), "started_at": activity.started_at,
                "destination_id": str(link.destination.uuid), "name": link.destination.name,
                **link.source.summary, "place_match": roles(link),
            })
        return success_response({"items": items, "next_cursor": cursor})


class NearbyRoutes(PublicJSONView):
    def get(self, request):
        filters = validated(inputs.RouteListInput, request.query_params)
        params = validated(inputs.NearbyInput, request.query_params)
        # Keep JSON geometry and guides out of the distance sort. Recheck public
        # visibility when hydrating the page and never attach a stale distance.
        query = nearby_routes(s.route_filters(s.published_routes(), filters), **params)
        ranked = query.values("id", "published_version_id", "start_distance_m")
        keys, cursor = page(request, ranked, {**filters, **params})
        rows = s.route_filters(s.summary_routes(), filters).in_bulk([k["id"] for k in keys])
        return success_response({
            "items": [{**s.route_summary(rows[k["id"]]),
                       "start_distance_m": round(k["start_distance_m"], 1)}
                      for k in keys if k["id"] in rows
                      and rows[k["id"]].published_version_id == k["published_version_id"]],
            "next_cursor": cursor,
        })


class GeometryLinks(PublicJSONView):
    requires_catalog_authority = True

    def post(self, request):
        from .publication_files import geometry_links
        ids = validated(inputs.GeometryLinksInput, request.data)
        response = success_response({"items": geometry_links(**ids)})
        response["Cache-Control"] = "private, no-store"
        return response


class RouteDetail(PublicJSONView):
    cache_projection = "detail"

    def get(self, request, route_id=None, version_id=None, version_no=None):
        if version_id or version_no:
            # A pinned version remains accessible while its parent is public and
            # the destination from that version is still visible.
            from .publication_files import visible_versions
            versions = visible_versions()
            lookup = {"uuid": version_id} if version_id else {"route__uuid": route_id, "version_no": version_no}
            version = get_object_or_404(versions, **lookup)
        else:
            version = get_object_or_404(s.route_queryset(), uuid=route_id).published_version
        from .publication_files import public_detail
        return success_response(public_detail(version))


def simulation_data(row):
    scene = getattr(row, "simulation", None) or FieldSimulation()
    stale = not scene.heartbeat or timezone.now() - scene.heartbeat > timedelta(seconds=90)
    message = scene.message
    if scene.enabled and stale:
        message = "等待模拟器启动或恢复"
    return dict(available=getattr(settings, "FIELD_SIMULATOR", False), enabled=scene.enabled,
                visitors=scene.visitors, hikers=scene.hikers, teams=scene.teams,
                anonymous=scene.anonymous, message=message, heartbeat=scene.heartbeat)


class AdminSimulation(ManagementJSONView):
    @transaction.atomic
    def post(self, request, destination_id):
        self.require(request, "edit")
        if not getattr(settings, "FIELD_SIMULATOR", False):
            raise APIError("SIMULATION_DISABLED", status_code=403)
        row = get_object_or_404(Destination.objects.select_for_update(), uuid=destination_id)
        s.require_destination(request.user, row)
        data = validated(inputs.SimulationInput, request.data)
        if data["enabled"] and (row.status != "published" or not row.active_boundary
                                or row.active_boundary.quality != "verified"):
            raise APIError("BOUNDARY_NOT_VERIFIED", status_code=409)
        scene, _ = FieldSimulation.objects.get_or_create(destination=row)
        if any(getattr(scene, k) != v for k, v in data.items()):
            FieldSimulation.objects.filter(pk=scene.pk).update(
                **data, changed_by=request.user, generation=uuid4(), heartbeat=None,
                message="等待启动" if data["enabled"] else "等待清理")
        return success_response(simulation_data(Destination.objects.get(pk=row.pk)))


class AdminDestinations(ManagementJSONView):
    def get(self, request):
        actions = self.require(request, "view")
        filters = validated(inputs.AdminListInput, request.query_params)
        term = filters["q"]
        query = s.search_destinations(s.destination_query(), "", filters["region"])
        if term:
            codes = [code for code, name in REGION_NAMES.items() if term in name]
            match = (Q(name__icontains=term) | Q(region_code__icontains=term) | Q(region_code__in=codes)
                     | Q(aliases__normalized_alias__contains=s.normalize_alias(term)))
            try:
                match |= Q(uuid=UUID(term))
            except ValueError:
                pass
            query = query.filter(match).distinct()
        query = query.select_related("simulation").defer("simulation__sessions")
        if filters["simulated"] is not None:
            query = query.filter(simulation__enabled=True) if filters["simulated"] else query.exclude(simulation__enabled=True)
        allowed = s.operator_regions(request.user)
        if allowed:
            query = query.filter(region_code__in=allowed)
            query = query.filter(Q(draft__isnull=True) | Q(draft__region_code__in=allowed))
        if "status" in filters:
            query = query.filter(status=filters["status"])
        if filters["has_boundary"] is not None:
            query = query.filter(active_boundary__isnull=not filters["has_boundary"])
        rows, cursor = page(request, query, filters)
        if filters.get("simulation_only"):
            return success_response({"items": [
                {"id": str(row.uuid), "simulation": simulation_data(row)} for row in rows
            ], "next_cursor": cursor})
        counts = s.destination_review_counts(rows)
        return success_response({"items": [
            dict(s.destination_data(row, admin_actions=actions, review_count=counts[row.pk]),
                 simulation=simulation_data(row)) for row in rows
        ], "next_cursor": cursor})

    def post(self, request):
        actions = self.require(request, "edit")
        values = validated(inputs.AdminDestinationInput, request.data)
        s.require_region(request.user, values["region_code"])
        destination = s.new_destination(request.user, values)
        return success_response({
            **s.destination_data(destination, admin_actions=actions),
            "duplicate_candidates": s.duplicates(values, request.user, excluding=destination.pk),
        }, status_code=201)


class AdminDestinationDetail(ManagementJSONView):
    def get(self, request, destination_id):
        actions = self.require(request, "view")
        row = get_object_or_404(s.destination_query(), uuid=destination_id)
        s.require_destination(request.user, row)
        return success_response(s.destination_data(row, admin_actions=actions))


class AdminDraft(ManagementJSONView):
    def patch(self, request, destination_id):
        actions = self.require(request, "edit")
        values = validated(inputs.DraftInput, request.data)
        revision = values.pop("expected_revision")
        destination = s.edit_draft(destination_id, revision, values, request.user)
        return success_response(s.destination_data(destination, admin_actions=actions))


class AdminBoundary(ManagementJSONView):
    def put(self, request, destination_id):
        actions = self.require(request, "edit")
        values = validated(inputs.BoundaryInput, request.data)
        revision = values.pop("draft_revision")
        destination = s.edit_draft(destination_id, revision, values, request.user)
        return success_response(s.destination_data(destination, admin_actions=actions))


class AdminPreview(ManagementJSONView):
    def post(self, request, destination_id):
        self.require(request, "edit")
        values = validated(inputs.PreviewInput, request.data)
        row = get_object_or_404(s.destination_query(), uuid=destination_id)
        s.require_destination(request.user, row)
        return success_response(s.preview(row, request.user, values["draft_revision"]))


class AdminPublish(ManagementJSONView):
    def post(self, request, destination_id):
        self.require(request, "publish")
        values = validated(inputs.PublishInput, request.data)
        return success_response(s.publish(destination_id, request.user, values))


class AdminRestore(ManagementJSONView):
    def post(self, request, destination_id):
        actions = self.require(request, "publish")
        values = validated(inputs.RestoreInput, request.data)
        row = s.restore_draft(destination_id, values["expected_revision"], values["boundary_revision_id"], values["reason"], request.user)
        return success_response(s.destination_data(row, admin_actions=actions))


class AdminBoundaryHistory(ManagementJSONView):
    def get(self, request, destination_id):
        self.require(request, "view")
        filters = validated(inputs.ListInput, request.query_params)
        row = get_object_or_404(Destination, uuid=destination_id)
        s.require_destination(request.user, row)
        rows, cursor = page(request, row.boundaries.select_related("operator").order_by("-revision"), filters)
        return success_response({"items": [{
            "id": str(boundary.uuid), "revision": boundary.revision, **s.boundary_data(boundary),
            "published_at": boundary.published_at.isoformat(), "reason": boundary.reason,
            "operator": boundary.operator.get_username() if boundary.operator else None,
        } for boundary in rows], "next_cursor": cursor})


class AdminDestinationRoutes(ManagementJSONView):
    def get(self, request, destination_id):
        self.require(request, "view")
        filters = validated(inputs.GroupInput, request.query_params)
        row = get_object_or_404(s.destination_query(), uuid=destination_id)
        s.require_destination(request.user, row)
        records = s.admin_routes(row, filters["group"], request.user, filters.get("status"))
        rows, cursor = page(request, records, filters)
        return success_response({"items": [data for _, data in rows], "next_cursor": cursor})


class AdminReassign(ManagementJSONView):
    def post(self, request, route_id):
        self.require(request, "reassign")
        return success_response(s.reassign(route_id, request.user, validated(inputs.ReassignInput, request.data)))


class AdminPublishRoute(ManagementJSONView):
    def post(self, request, route_id=None):
        self.require(request, "publish_routes")
        serializer = inputs.NewRouteVersionInput if route_id else inputs.PublishRouteInput
        key = request.headers.get("Idempotency-Key")
        if key is not None and not re.fullmatch(r"[!-~]{1,128}", key):
            raise APIError("INVALID_IDEMPOTENCY_KEY", details={"header": "Idempotency-Key"})
        data = s.publish_route(request.user, validated(serializer, request.data), route_id, key=key)
        return success_response(data, status_code=201)


class AdminDestinationVisibility(ManagementJSONView):
    merge = False

    def post(self, request, destination_id):
        self.require(request, "publish")
        serializer = inputs.DestinationMergeInput if self.merge else inputs.DestinationStatusInput
        return success_response(s.change_visibility(destination_id, request.user, validated(serializer, request.data)))


class AdminBoundarySearch(ManagementJSONView):
    def get(self, request):
        from . import osm

        self.require(request, "edit")
        filters = validated(inputs.BoundarySearchInput, request.query_params)
        search = osm.online if filters["online"] else osm.offline
        return success_response({"items": search(filters["q"])})
