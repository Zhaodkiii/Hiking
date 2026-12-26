"""Single-commit mobile publication. The server never receives an original track."""
import json

from hiking_records.activity_services import _lock_owner
from django.db import transaction
from django.shortcuts import get_object_or_404
from django.utils import timezone

from common.exceptions import APIError
from hiking_records.models import HikingActivity, HikingIdempotencyReceipt
from .geo_store import PublicTrace
from .models import Route, RouteVersion, RouteVersionFile
from .services import fingerprint, lock_catalog, require_region, route_data, visible_destinations
from .publication_files import descriptors

_FIELDS = ("title", "description", "difficulty", "route_type", "coverage", "estimated_duration_s")


def _check_update(owner, route_uuid, version_uuid, destination):
    routes = Route.objects.select_for_update()
    route = get_object_or_404(routes, uuid=route_uuid, owner=owner)
    current = get_object_or_404(route.versions, pk=route.published_version_id)
    if route.withdrawal_requires_operator:
        raise APIError("ROUTE_WITHDRAWN_BY_OPERATOR", status_code=403)
    if current.uuid != version_uuid:
        raise APIError("REVISION_CONFLICT", status_code=409, details={"current_version_id": str(current.uuid), "current_status": route.status})
    if current.primary_destination_id != getattr(destination, "pk", None):
        raise APIError("USE_ROUTE_REASSIGNMENT", status_code=422)
    return route, current.version_no + 1


@transaction.atomic
def withdraw(actor, route_uuid, expected_version, reason, *, operator=False):
    lock_catalog()
    routes = Route.objects.select_for_update()
    if not operator:
        routes = routes.filter(owner=actor)
    route = get_object_or_404(routes, uuid=route_uuid)
    version = route.published_version
    if operator:
        if not version:
            raise APIError("ROUTE_NOT_FOUND", status_code=404)
        require_region(actor, getattr(version.primary_destination, "region_code", None))
    if expected_version is not None and (not version or version.uuid != expected_version):
        raise APIError("REVISION_CONFLICT", status_code=409)
    if route.status != Route.Status.WITHDRAWN or (operator and not route.withdrawal_requires_operator):
        route.status = Route.Status.WITHDRAWN
        route.withdrawn_at = timezone.now()
        route.withdrawal_reason = reason or ""
        route.withdrawal_requires_operator = operator
        route.save(update_fields=["status", "withdrawn_at", "withdrawal_reason", "withdrawal_requires_operator", "updated_at"])


_OPERATION = "route.user.publish"


def _receipts(owner, key):
    return HikingIdempotencyReceipt.objects.filter(
        owner=owner, operation=_OPERATION, key_digest=fingerprint(key),
    )


def _result(version):
    return {**route_data(version, include_elevation=True, compact=True), "route_id": str(version.route.uuid)}


def _replay(receipt):
    if receipt.response.get("cancelled"):
        raise APIError("PUBLICATION_CANCELLED", status_code=409)
    version = get_object_or_404(RouteVersion.objects.select_related("route", "primary_destination"),
                                route__owner=receipt.owner, uuid=receipt.response["version_id"])
    return _result(version)


def by_key(owner, key):
    return _replay(get_object_or_404(_receipts(owner, key)))


@transaction.atomic
def cancel(owner, key):
    _lock_owner(owner)
    receipt = _receipts(owner, key).first()
    if receipt:
        if receipt.response.get("cancelled"):
            return
        raise APIError("ALREADY_PUBLISHED", status_code=409)
    HikingIdempotencyReceipt.objects.create(
        owner=owner, operation=_OPERATION, key_digest=fingerprint(key),
        request_hash=fingerprint(None), response={"cancelled": True},
    )


def publish(owner, key, values):
    # Hash verified object identities rather than expiring signatures. Renewing a
    # grant after a connection loss can safely replay the very same publication.
    assets = descriptors(owner, values)
    payload = json.loads(json.dumps({k: v for k, v in values.items() if k != "files"}, default=str))
    digest = fingerprint([payload, sorted((file["final_key"], file["size"]) for file in assets)])
    with transaction.atomic():
        _lock_owner(owner)
        receipt = _receipts(owner, key).first()
        if receipt:
            if not receipt.response.get("cancelled") and receipt.request_hash != digest:
                raise APIError("IDEMPOTENCY_CONFLICT", status_code=409)
            return _replay(receipt)

        activity = None
        if "activity_id" in values:
            activity = get_object_or_404(
                HikingActivity.objects.select_for_update(), uuid=values["activity_id"], owner=owner,
                status="finished", deleted_at=None, sync_revision__gt=0,
            )
            if activity.sync_revision != values.get("source_revision", activity.sync_revision):
                raise APIError("ROUTE_SOURCE_CHANGED", status_code=409)
        lock_catalog()
        destination = (get_object_or_404(visible_destinations(), uuid=values["destination_id"])
                       if "destination_id" in values else None)
        if RouteVersion.objects.filter(uuid=values["version_id"]).exists():
            raise APIError("REVISION_CONFLICT", status_code=409)
        ids = [file["uuid"] for file in assets]
        if any(RouteVersionFile.objects.filter(uuid__in=ids[i:i+500]).exists() for i in range(0, len(ids), 500)):
            raise APIError("DUPLICATE_ROUTE_FILE", status_code=409)
        if "expected_version_id" in values:
            route, number = _check_update(owner, values["route_id"], values["expected_version_id"], destination)
            if number != values["version_no"]:
                raise APIError("REVISION_CONFLICT", status_code=409)
        else:
            if Route.objects.filter(uuid=values["route_id"]).exists():
                raise APIError("REVISION_CONFLICT", status_code=409)
            route = Route.objects.create(uuid=values["route_id"], destination=destination, owner=owner)
        track = next(asset for asset in assets if asset["role"] == "track")
        version = RouteVersion.objects.create(
            uuid=values["version_id"], version_no=values["version_no"], route=route,
            primary_destination=destination, assignment_boundary_id=destination.active_boundary_id if destination else None,
            assignment_confirmed_by=owner, source_activity=activity,
            source_trim=[values["trim_start_m"], values["trim_end_m"]],
            public_waypoints=payload["waypoints"], public_photos=payload["photos"],
            geometry=PublicTrace(values["segments"], track={
                "bucket": track["bucket"], "key": track["final_key"],
                "size": track["size"], "sha256": track["sha256"],
            }),
            **{name: values[name] for name in (*_FIELDS, "elevation_profile", "distance_m", "ascent_m")},
        )
        RouteVersionFile.objects.bulk_create(RouteVersionFile(version=version, **file) for file in assets)
        route.published_version = version
        route.status = Route.Status.PUBLISHED
        route.withdrawn_at = None
        route.withdrawal_reason = ""
        route.save(update_fields=["published_version", "status", "withdrawn_at", "withdrawal_reason", "updated_at"])
        HikingIdempotencyReceipt.objects.create(
            owner=owner, operation=_OPERATION, key_digest=fingerprint(key), request_hash=digest,
            response={"version_id": str(version.uuid)},
        )
    return _result(version)


@transaction.atomic
def make_private_by_key(owner, key):
    """Serialize with publish, including a POST whose response never reached the phone."""
    _lock_owner(owner)
    receipt = _receipts(owner, key).first()
    if not receipt:
        cancel(owner, key)
        return
    if receipt.response.get("cancelled"):
        return
    version = get_object_or_404(RouteVersion.objects.select_related("route"),
                                route__owner=owner, uuid=receipt.response["version_id"])
    withdraw(owner, version.route.uuid, version.uuid, "owner_private")


@transaction.atomic
def set_visibility(owner, route_id, activity_id, expected_version_id, visibility):
    # Reuse only the owner's already published, privacy-filtered immutable snapshot.
    _lock_owner(owner)
    public = visibility == "public"
    if public:
        get_object_or_404(HikingActivity.objects.select_for_update(), owner=owner, uuid=activity_id,
                          status="finished", deleted_at=None)
    lock_catalog()
    route = get_object_or_404(Route.objects.select_for_update(), owner=owner, uuid=route_id)
    version = route.published_version
    if not version or version.uuid != expected_version_id:
        raise APIError("REVISION_CONFLICT", status_code=409)
    if not version.source_activity or version.source_activity.uuid != activity_id or version.source_activity.owner_id != owner.pk:
        raise APIError("ROUTE_SOURCE_CHANGED", status_code=409)
    if not public:
        withdraw(owner, route_id, expected_version_id, "owner_private")
        return
    if route.withdrawal_requires_operator:
        raise APIError("ROUTE_WITHDRAWN_BY_OPERATOR", status_code=403)
    if version.primary_destination_id:
        get_object_or_404(visible_destinations(), pk=version.primary_destination_id)
    if route.status == Route.Status.PUBLISHED:
        return
    if route.status != Route.Status.WITHDRAWN:
        raise APIError("REVISION_CONFLICT", status_code=409)
    route.status = Route.Status.PUBLISHED
    route.withdrawn_at = None
    route.withdrawal_reason = ""
    route.save(update_fields=["status", "withdrawn_at", "withdrawal_reason", "updated_at"])
