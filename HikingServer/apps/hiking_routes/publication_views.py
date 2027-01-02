from django.shortcuts import get_object_or_404
from rest_framework.response import Response

from backoffice.audit import write_audit_log
from common.exceptions import APIError
from common.response import success_response
from hiking_records.views import PrivateJSONView

from . import publication, publication_files, publication_inputs
from .models import Route, RouteFavorite
from .publication_inputs import OwnedRouteInput, RouteWithdrawalInput, VersionFileLinksInput
from .serializers import ListInput
from .services import published_routes, route_data
from .views import ManagementJSONView, PublicJSONView, page, validated


def _key(request):
    key = request.headers.get("Idempotency-Key", "").strip()
    if not key:
        raise APIError("IDEMPOTENCY_KEY_REQUIRED", status_code=400)
    if len(key) > 128:
        raise APIError("INVALID_IDEMPOTENCY_KEY", status_code=400)
    return key


class FileUploads(PrivateJSONView):
    def post(self, request):
        from .community_rules import enforce
        enforce(request.user, "publish")
        values = validated(publication_inputs.FileBatch, request.data)
        return success_response(publication_files.grants(request.user, values), status_code=201)


class RoutePublications(PrivateJSONView):
    def post(self, request):
        from .community_rules import enforce
        enforce(request.user, "publish")
        values = validated(publication_inputs.Publication, request.data)
        return success_response(publication.publish(request.user, _key(request), values))


class PublicationDetail(PrivateJSONView):
    def get(self, request):
        return success_response(publication.by_key(request.user, _key(request)))


class PublicationCancel(PrivateJSONView):
    def post(self, request):
        publication.cancel(request.user, _key(request))
        return Response(status=204)


class RouteWithdraw(PrivateJSONView):
    def post(self, request, route_id):
        values = validated(RouteWithdrawalInput, request.data)
        publication.withdraw(request.user, route_id, values.get("expected_version_id"), values.get("reason"))
        return Response(status=204)


class AdminWithdrawRoute(ManagementJSONView):
    def post(self, request, route_id):
        self.require(request, "publish_routes")
        values = validated(RouteWithdrawalInput, request.data)
        if not values.get("reason") or not values.get("expected_version_id"):
            raise APIError("WITHDRAWAL_DETAILS_REQUIRED", status_code=400)
        publication.withdraw(
            request.user, route_id, values["expected_version_id"], values["reason"], operator=True,
        )
        write_audit_log(request, action="hiking.route.withdraw", resource_type="hiking_route",
                        resource_id=str(route_id), status_code=204)
        return Response(status=204)


class OwnedRoutes(PrivateJSONView):
    def get(self, request):
        routes = Route.objects.filter(owner=request.user, published_version__isnull=False).select_related(
            "published_version__route", "published_version__primary_destination", "published_version__source_activity",
        ).order_by("-id")
        filters = validated(OwnedRouteInput, request.query_params)
        if activity_id := filters.get("activity_id"):
            routes = routes.filter(published_version__source_activity__uuid=activity_id,
                                   published_version__source_activity__deleted_at=None)
        if route_id := filters.get("route_id"):
            routes = routes.filter(uuid=route_id)
        scope = {k: str(v) if k.endswith("_id") else v for k, v in filters.items()}
        rows, cursor = page(request, routes, {**scope, "owner": str(request.user.pk)})
        # Never add private source identifiers or crop distances to route_data.
        items = []
        for row in rows:
            source = row.published_version.source_activity
            activity = source.uuid if source and not source.deleted_at and source.owner_id == request.user.pk else None
            trim = row.published_version.source_trim
            items.append({**route_data(row.published_version, compact=True), "status": row.status,
                          "updated_at_seconds": row.updated_at.timestamp(),
                          "source_activity_id": str(activity) if activity else None,
                          "trim": trim, "operator_locked": row.withdrawal_requires_operator})
        return success_response({"items": items, "next_cursor": cursor})


class FavoriteStatuses(PrivateJSONView):
    def post(self, request):
        ids = validated(publication_inputs.FavoriteStatusInput, request.data)["route_ids"]
        # Match the single-route check, including saved routes that were withdrawn.
        saved = RouteFavorite.objects.filter(
            owner=request.user, route__uuid__in=ids,
        ).values_list("route__uuid", flat=True)
        return success_response({"favorite_ids": [str(route_id) for route_id in saved]})


class Favorites(PrivateJSONView):
    def get(self, request, route_id=None):
        favorites = RouteFavorite.objects.filter(owner=request.user)
        if route_id:
            return success_response({"is_favorite": favorites.filter(route__uuid=route_id).exists()})
        scope = {**validated(ListInput, request.query_params), "owner": str(request.user.pk)}
        rows, cursor = page(request, favorites.select_related("route").order_by("-id"), scope)
        public = {row.pk: row.published_version for row in published_routes().filter(
            pk__in=[favorite.route_id for favorite in rows],
        ).select_related("published_version__route", "published_version__primary_destination")}
        return success_response({"items": [
            {
                "route_id": str(row.route.uuid), "available": row.route_id in public,
                "route": route_data(public[row.route_id], compact=True) if row.route_id in public else None,
            }
            for row in rows
        ], "next_cursor": cursor})

    def put(self, request, route_id=None):
        if route_id is None:
            raise APIError("METHOD_NOT_ALLOWED", status_code=405)
        route = get_object_or_404(published_routes(), uuid=route_id)
        RouteFavorite.objects.get_or_create(owner=request.user, route=route)
        return Response(status=204)

    def delete(self, request, route_id=None):
        if route_id is None:
            raise APIError("METHOD_NOT_ALLOWED", status_code=405)
        RouteFavorite.objects.filter(owner=request.user, route__uuid=route_id).delete()
        return Response(status=204)


class OfflineManifest(PublicJSONView):
    requires_catalog_authority = True
    def get(self, request, route_id, version_no):
        version = publication_files.version_for_download(route_id, version_no)
        asset = publication_files.get_manifest_file(version)
        signed = publication_files.sign_file(asset, version)
        signed["manifest_file_id"] = signed.pop("file_id")
        return success_response({**signed, "version_id": str(version.uuid)})

    def finalize_response(self, request, response, *args, **kwargs):
        response = super().finalize_response(request, response, *args, **kwargs)
        response["Cache-Control"] = "private, no-store"
        return response


class VersionFileLinks(PublicJSONView):
    requires_catalog_authority = True
    def post(self, request, version_id):
        values = validated(VersionFileLinksInput, request.data)
        version = get_object_or_404(publication_files.visible_versions(), uuid=version_id)
        links = publication_files.version_links(version, values["file_ids"])
        return success_response({"files": links})

    def finalize_response(self, request, response, *args, **kwargs):
        result = super().finalize_response(request, response, *args, **kwargs)
        result["Cache-Control"] = "private, no-store"
        return result


class PublicationPrivate(PrivateJSONView):
    def post(self, request):
        publication.make_private_by_key(request.user, _key(request))
        return Response(status=204)


class RouteVisibility(PrivateJSONView):
    def post(self, request, route_id):
        values = validated(publication_inputs.RouteVisibilityInput, request.data)
        if values["visibility"] == "public":
            from .community_rules import enforce
            enforce(request.user, "publish")
        publication.set_visibility(request.user, route_id, **values)
        return Response(status=204)
