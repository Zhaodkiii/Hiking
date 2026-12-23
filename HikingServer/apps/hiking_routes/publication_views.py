from django.core import signing
from django.db.models import Q
from django.shortcuts import get_object_or_404
from django.utils import timezone
from django.utils.dateparse import parse_datetime
from rest_framework.response import Response

from backoffice.audit import write_audit_log
from common.exceptions import APIError
from common.response import success_response
from hiking_records.views import PrivateJSONView

from . import file_operations, publication, publication_files
from . import publication_jobs as jobs
from .models import (
    Route,
    RouteFavorite,
    RoutePublicationJob,
    RouteFileOperation,
    UserRoutePreview,
)
from .publication_inputs import (
    OwnedRouteInput,
    RouteWithdrawalInput,
    UserRoutePreviewInput,
    UserRoutePublicationInput,
    VersionFileLinksInput,
)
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


class GPXUploads(PrivateJSONView):
    def post(self, request):
        from .publication_inputs import GPXUploadInput
        values = validated(GPXUploadInput, request.data)
        return success_response(publication_files.sign_gpx(request.user, **values), status_code=201)


class RoutePreviews(PrivateJSONView):
    def get(self, request, preview_id=None):
        rows = UserRoutePreview.objects.filter(
            owner=request.user, published_version__isnull=True, expires_at__gt=timezone.now(),
        ).filter(
            Q(source_revision__isnull=True) | Q(source_revision__activity__deleted_at__isnull=True),
        ).select_related("destination", "source_revision__activity").order_by("-id")
        if preview_id:
            return success_response(publication.preview_data(get_object_or_404(rows, uuid=preview_id)))
        filters = validated(ListInput, request.query_params)
        items, cursor = page(request, rows, {**filters, "owner": str(request.user.pk)})
        return success_response({
            "items": [publication.preview_data(item, thumbnails=False) for item in items], "next_cursor": cursor,
        })

    def post(self, request, preview_id=None):
        if preview_id is not None:
            raise APIError("METHOD_NOT_ALLOWED", status_code=405)
        validated(UserRoutePreviewInput, request.data)
        operation = file_operations.accept(request.user, "preview", _key(request), request.data)
        return file_operations.response(operation)


class FileOperationDetail(PrivateJSONView):
    def get(self, request, kind, operation_id=None):
        query = {"uuid": operation_id} if operation_id else {"digest": publication.fingerprint(_key(request))}
        rows = RouteFileOperation.objects.select_related(
            "preview__destination", "preview__source_revision__activity", "owner",
        )
        return file_operations.response(get_object_or_404(rows, owner=request.user, kind=kind, **query))


def _job_page(rows, filters, owner_id, active):
    # Offset paging can skip an outstanding job when the previous page finishes.
    scope = [owner_id, str(filters.get("activity_id", "")), active]
    salt = "hiking.publication.jobs"
    if cursor := filters.get("cursor"):
        try:
            token = signing.loads(cursor, salt=salt, max_age=3600)
            if token["scope"] != scope:
                raise signing.BadSignature
            updated = parse_datetime(token["time"])
            rows = rows.filter(Q(updated_at__lt=updated) | Q(updated_at=updated, pk__lt=token["id"]))
        except signing.BadSignature as exc:
            raise APIError("INVALID_CURSOR", status_code=400) from exc
    limit = filters["limit"]
    items = list(rows.order_by("-updated_at", "-id")[:limit + 1])
    if len(items) <= limit:
        return items, None
    last = items[limit - 1]
    return items[:limit], signing.dumps(
        {"scope": scope, "time": last.updated_at.isoformat(), "id": last.pk}, salt=salt,
    )


class RoutePublications(PrivateJSONView):
    def post(self, request):
        from .community_rules import enforce
        enforce(request.user, "publish")
        if "snapshot_id" in request.data:
            from .snapshot_publication import SnapshotPublicationInput, accept_snapshot
            job = accept_snapshot(request.user, validated(SnapshotPublicationInput, request.data), _key(request))
            return success_response(jobs.job_data(job), status_code=202 if job.state in jobs.EXECUTABLE else 200)
        values = validated(UserRoutePublicationInput, request.data)
        preview = get_object_or_404(UserRoutePreview, owner=request.user, uuid=values["preview_id"])
        key = _key(request)
        if preview.source_revision_id:
            job = jobs.accept(request.user, preview.uuid, key)
            return success_response(jobs.job_data(job), status_code=202 if job.state in jobs.EXECUTABLE else 200)
        operation = file_operations.accept(request.user, "publish", key, request.data, preview=preview)
        return file_operations.response(operation)

    def get(self, request):
        filters = validated(OwnedRouteInput, request.query_params)
        rows = RoutePublicationJob.objects.filter(owner=request.user).select_related("preview", "activity")
        if activity_id := filters.get("activity_id"):
            rows = rows.filter(activity__uuid=activity_id)
        active = request.query_params.get("active") in ("1", "true")
        if active:
            rows = rows.filter(state__in=jobs.ACTIVE)
        items, cursor = _job_page(rows, filters, request.user.pk, active)
        return success_response({"items": [jobs.job_data(job) for job in items], "next_cursor": cursor})


class PublicationDetail(PrivateJSONView):
    def get(self, request, job_id=None):
        job = (get_object_or_404(RoutePublicationJob, owner=request.user, uuid=job_id)
               if job_id else jobs.by_key(request.user, _key(request)))
        return success_response(jobs.job_data(job))


class PublicationCancel(PrivateJSONView):
    def post(self, request, job_id=None):
        task = jobs.cancel(request.user, job_id=job_id, key=_key(request) if not job_id else None)
        return success_response(jobs.job_data(task)) if task else Response(status=204)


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
            "published_version__route", "published_version__primary_destination",
        ).order_by("-id")
        filters = validated(OwnedRouteInput, request.query_params)
        sources = UserRoutePreview.objects.filter(owner=request.user, published_version__isnull=False)
        if activity_id := filters.get("activity_id"):
            sources = sources.filter(source_revision__activity__uuid=activity_id,
                                     source_revision__activity__deleted_at=None)
            routes = routes.filter(published_version_id__in=sources.values("published_version_id"))
        if route_id := filters.get("route_id"):
            routes = routes.filter(uuid=route_id)
        scope = {k: str(v) if k.endswith("_id") else v for k, v in filters.items()}
        rows, cursor = page(request, routes, {**scope, "owner": str(request.user.pk)})
        # Never add private source identifiers or crop distances to route_data.
        metadata = {version: (activity, payload.get("_trim")) for version, activity, payload in
                    sources.filter(published_version_id__in=[r.published_version_id for r in rows])
                    .values_list("published_version_id", "source_revision__activity__uuid", "payload")}
        items = []
        for row in rows:
            activity, trim = metadata.get(row.published_version_id, (None, None))
            items.append({**route_data(row.published_version, compact=True), "status": row.status,
                          "updated_at_seconds": row.updated_at.timestamp(),
                          "source_activity_id": str(activity) if activity else None,
                          "trim": trim, "operator_locked": row.withdrawal_requires_operator})
        return success_response({"items": items, "next_cursor": cursor})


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
                "route": route_data(public[row.route_id]) if row.route_id in public else None,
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
        # Recheck visibility after generating the offline package.
        publication_files.version_for_download(route_id, version_no)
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
