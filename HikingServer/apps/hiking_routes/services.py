import hashlib
import json
import math
from unicodedata import normalize

from django.core import signing
from django.db import connection, transaction
from django.db.models.expressions import RawSQL
from django.db.models import Count, F, OuterRef, Q, Subquery, Value
from django.db.models.functions import Coalesce
from django.shortcuts import get_object_or_404
from shapely.geometry import Point, shape

from backoffice.rbac import get_user_permission_codes
from common.exceptions import APIError
from hiking_records.models import HikingIdempotencyReceipt

from .geometry import Track
from .geo_store import PublicTrace, boundary_object, preview_geometry, route_reference
from .models import (
    CatalogState, Destination, DestinationAlias, DestinationBoundary, DestinationPublication,
    DestinationRegionGrant, Route, RouteVersion,
)

CAPABILITIES = {
    "view": "hiking:destinations:view",
    "edit": "hiking:destinations:edit",
    "publish": "hiking:destinations:publish",
    "reassign": "hiking:routes:reassign",
    "publish_routes": "hiking:routes:publish",
}
PREVIEW_SALT = "hiking.destination.preview.v1"


def capabilities(user):
    if user.is_superuser:
        return list(CAPABILITIES)
    if not user.is_authenticated or not user.is_staff:
        return []
    permissions = set(get_user_permission_codes(user.pk))
    return [action for action, permission in CAPABILITIES.items() if permission in permissions]


def operator_regions(user):
    if user.is_superuser:
        return set()
    return set(DestinationRegionGrant.objects.filter(operator=user).values_list("region_code", flat=True))


def require_region(user, *regions):
    allowed = operator_regions(user)
    if allowed and any(region not in allowed for region in regions):
        raise APIError("ACTION_NOT_ALLOWED", status_code=403)


def require_destination(user, destination):
    draft_region = destination.draft.get("region_code", destination.region_code) if destination.draft else destination.region_code
    require_region(user, destination.region_code, draft_region)


def lock_catalog():
    CatalogState.objects.select_for_update().get_or_create(pk=1)


def fingerprint(value):
    message = json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=True, allow_nan=False)
    return hashlib.sha256(message.encode()).hexdigest()


def normalize_alias(value):
    return normalize("NFKC", value).casefold()[:120]


def intersects(bounds, prefix=""):
    west, south, east, north = bounds
    if connection.vendor == "mysql":
        table = "hiking_destination_boundary" if prefix.endswith("active_boundary__") else "hiking_routes_trackindex"
        ids = RawSQL(
            f"SELECT id FROM {table} WHERE MBRIntersects(spatial_box, "
            "ST_MakeEnvelope(POINT(%s,%s),POINT(%s,%s))) AND min_lon IS NOT NULL",
            (west, south, east, north),
        )
        return Q(**{prefix+"pk__in": ids})
    return Q(**{prefix+"min_lon__lte": east, prefix+"max_lon__gte": west,
                prefix+"min_lat__lte": north, prefix+"max_lat__gte": south})


def visible_destinations():
    return Destination.objects.filter(status=Destination.Status.PUBLISHED)


def destination_query():
    counts = Route.objects.filter(
        destination_id=OuterRef("pk"), status=Route.Status.PUBLISHED,
        published_version__primary_destination_id=OuterRef("pk"), published_version__route_id=F("pk"),
    ).order_by().values("destination_id").annotate(number=Count("id")).values("number")
    return Destination.objects.select_related("active_boundary", "merged_into").prefetch_related("aliases").annotate(
        published_count=Coalesce(Subquery(counts), Value(0))
    )


def search_destinations(query, text, region):
    if text:
        query = query.filter(Q(name__icontains=text) | Q(aliases__normalized_alias__contains=normalize_alias(text))).distinct()
    if region:
        query = query.filter(region_code=region)
    return query.order_by("id")


def boundary_data(boundary, *, public=False):
    if not boundary:
        return {"geometry": None, "quality": None, "source_kind": None, "source_ref": None}
    return {
        "geometry": None if public else boundary.geometry, "quality": boundary.quality, "source_kind": boundary.source_kind,
        "source_ref": boundary.source_ref,
    }


def profile(destination, *, public=False):
    return {
        "name": destination.name, "region_code": destination.region_code, "summary": destination.summary,
        "center_lon": destination.center_lon, "center_lat": destination.center_lat,
        "aliases": [alias.alias for alias in destination.aliases.all()],
        **boundary_data(destination.active_boundary, public=public),
    }


def destination_review_counts(destinations):
    """Use the same coverage rule as the review queue, scoped to this admin page."""
    by_id = {item.pk: item for item in destinations}
    counts = dict.fromkeys(by_id, 0)
    versions = RouteVersion.objects.filter(
        route__destination_id__in=by_id, route__published_version_id=F("pk"),
        route__status=Route.Status.PUBLISHED,
    ).select_related("route")
    for version in versions.iterator():
        destination_id, geometry = version.route.destination_id, preview_geometry(version)
        boundary = by_id[destination_id].active_boundary
        if needs_review(geometry_evidence(geometry, boundary)):
            counts[destination_id] += 1
    return counts


def destination_data(destination, *, admin_actions=None, review_count=None):
    boundary = destination.active_boundary
    count = getattr(destination, "published_count", None)
    if count is None:
        count = published_routes().filter(destination=destination).count()
    data = {
        "id": str(destination.uuid), **profile(destination, public=admin_actions is None), "status": destination.status,
        "revision": destination.revision, "active_boundary_id": str(boundary.uuid) if boundary else None,
        "boundary_revision": boundary.revision if boundary else None,
        "published_route_count": count, "updated_at": destination.updated_at.isoformat(),
        "merged_into_id": str(destination.merged_into.uuid) if destination.merged_into_id else None,
    }
    if admin_actions is None:
        data["boundary_object"] = boundary_object(boundary)
    else:
        if review_count is None:
            review_count = destination_review_counts([destination])[destination.pk]
        data.update(guide=destination.guide, draft=destination.draft, draft_revision=destination.draft_revision,
                    allowed_actions=admin_actions, review_count=review_count)
    return data


def published_routes():
    return Route.objects.filter(
        Q(destination__status=Destination.Status.PUBLISHED, published_version__primary_destination_id=F("destination_id"))
        | Q(destination__isnull=True, published_version__primary_destination__isnull=True),
        status=Route.Status.PUBLISHED, published_version__isnull=False,
        published_version__route_id=F("id"),
    ).select_related("published_version", "destination").order_by("id")


def route_data(version, *, include_elevation=False, compact=False, summary=False):
    geometry = preview_geometry(version) if compact else version.geometry
    segments = geometry["coordinates"]
    data = {
        "id": str(version.route.uuid), "version_id": str(version.uuid), "version_no": version.version_no,
        "title": version.title, "description": version.description, "difficulty": version.difficulty,
        "distance_m": version.distance_m, "ascent_m": version.ascent_m,
        "estimated_duration_s": version.estimated_duration_s, "coverage": version.coverage,
        "destination_id": str(version.primary_destination.uuid) if version.primary_destination_id else None,
        "destination_name": version.primary_destination.name if version.primary_destination_id else None,
        "geometry": geometry, "route_type": version.route_type, "demo": version.demo,
        "start": segments[0][0] if segments else None, "end": segments[-1][-1] if segments else None,
        "assignment_origin": version.assignment_origin,
        "assignment_confirmed_at": version.assignment_confirmed_at.isoformat(),
    }
    if not summary:
        data.update(waypoints=version.public_waypoints, photos=version.public_photos)
    if compact or isinstance(geometry, PublicTrace):
        ref = route_reference(version)
        if ref:
            data["geometry_object"] = {"size": ref["size"], "sha256": ref["sha256"]}
        else:
            # Never offer an unregistered preview as a self-contained route.
            data["geometry"] = None
    if include_elevation and version.elevation_profile:
        data["elevation_profile"] = version.elevation_profile
    return data


def route_queryset(destination=None):
    query = published_routes().select_related("published_version__primary_destination", "published_version__route")
    return query.filter(destination=destination) if destination else query


def summary_routes(destination=None):
    # Lists only need the cover. Avoid joining each route to the entire guide,
    # elevation profile and all waypoint media when syncing the catalog.
    return route_queryset(destination).annotate(cover_photo=F("published_version__public_photos__0")).defer(
        "published_version__public_photos", "published_version__public_waypoints",
        "published_version__elevation_profile", "published_version__source_trim",
        "destination__draft", "destination__guide", "published_version__primary_destination__draft",
        "published_version__primary_destination__guide",
    )


def route_summary(row):
    data = route_data(row.published_version, compact=True, summary=True)
    data["photos"] = [row.cover_photo] if row.cover_photo else []
    return data


def public_guide(destination, visible=None):
    guide = destination.guide
    sights = guide.get("sights", [])
    ids = {key for sight in sights for key in sight.get("route_ids", [])}
    if not ids:
        return guide
    # Re-check at read time: a published route can move or be withdrawn independently.
    if visible is None:
        visible = {
            str(key) for key in published_routes().filter(destination=destination, uuid__in=ids)
            .values_list("uuid", flat=True)
        }
    return {**guide, "sights": [
        {**sight, "route_ids": [key for key in sight.get("route_ids", []) if key in visible]}
        for sight in sights
    ]}


def route_filters(query, filters):
    if filters["q"]:
        text = filters["q"]
        query = query.filter(
            Q(published_version__title__icontains=text)
            | Q(destination__name__icontains=text)
            | Q(destination__aliases__normalized_alias__contains=normalize_alias(text))
        ).distinct()
    if filters["region"]:
        query = query.filter(destination__region_code=filters["region"])
    mapping = {
        "difficulty": "difficulty", "min_distance_m": "distance_m__gte", "max_distance_m": "distance_m__lte",
        "max_duration_s": "estimated_duration_s__lte", "max_ascent_m": "ascent_m__lte",
    }
    for parameter, lookup in mapping.items():
        if parameter in filters:
            query = query.filter(**{"published_version__" + lookup: filters[parameter]})
    if filters["purpose"] == "planning":
        query = query.filter(published_version__coverage="complete", published_version__demo=False)
    return query


def draft_check(destination, expected):
    if destination.draft_revision != expected:
        raise APIError("REVISION_CONFLICT", status_code=409, details={"current_revision": destination.draft_revision})
    if destination.status == Destination.Status.MERGED:
        raise APIError("DESTINATION_MERGED", status_code=409)


def _check_center(candidate):
    lon = candidate.get("center_lon")
    lat = candidate.get("center_lat")
    if (lon is None) != (lat is None) or any(value is not None and not math.isfinite(value) for value in (lon, lat)):
        raise APIError("INVALID_CENTER", status_code=422, details={"message": "经纬度需要同时填写"})


def draft_payload(destination):
    return {"guide": destination.guide, **(destination.draft if destination.draft is not None else profile(destination))}


def new_destination(actor, values):
    _check_center(values)
    return Destination.objects.create(
        name=values["name"], region_code=values["region_code"], created_by=actor, draft_revision=1, draft={
            "summary": "", "center_lon": None, "center_lat": None, "aliases": [],
            **boundary_data(None), **values,
            "quality": "approximate" if values.get("geometry") else None,
            "source_kind": "proposal" if values.get("geometry") else None,
        }
    )


def duplicates(values, user, excluding=None):
    candidates = destination_query().filter(region_code=values["region_code"]).exclude(status=Destination.Status.MERGED)
    if excluding:
        candidates = candidates.exclude(pk=excluding)
    allowed = operator_regions(user)
    if allowed:
        candidates = candidates.filter(Q(draft__isnull=True) | Q(draft__region_code__in=allowed))
    names = [values["name"], *values.get("aliases", [])]
    matches = Q()
    for name in names:
        matches |= Q(name__icontains=name) | Q(aliases__normalized_alias__contains=normalize_alias(name))
    return [destination_data(row) for row in candidates.filter(matches).order_by("id").distinct()[:8]]


@transaction.atomic
def edit_draft(destination_uuid, revision, values, user):
    destination = get_object_or_404(Destination.objects.select_for_update(), uuid=destination_uuid)
    draft_check(destination, revision)
    candidate = {**draft_payload(destination), **values}
    require_destination(user, destination)
    require_region(user, candidate["region_code"])
    _check_center(candidate)
    destination.draft = candidate
    destination.draft_revision += 1
    destination.save(update_fields=["draft", "draft_revision", "updated_at"])
    return destination


@transaction.atomic
def restore_draft(destination_uuid, revision, boundary_uuid, reason, user):
    destination = get_object_or_404(Destination.objects.select_for_update(), uuid=destination_uuid)
    draft_check(destination, revision)
    require_destination(user, destination)
    boundary = get_object_or_404(destination.boundaries, uuid=boundary_uuid)
    destination.draft = {**draft_payload(destination), **boundary_data(boundary), "restore_reason": reason}
    destination.draft_revision += 1
    destination.save(update_fields=["draft", "draft_revision", "updated_at"])
    return destination


class PreviewBoundary:
    def __init__(self, geometry, quality, uuid=None):
        self.geometry = geometry
        self.quality = quality
        self.uuid = uuid


def evidence_for(version, boundary):
    return geometry_evidence(preview_geometry(version), boundary)


def geometry_evidence(geometry, boundary):
    if boundary is None or not boundary.geometry or not geometry["coordinates"]:
        return None
    return Track(geometry["coordinates"]).evidence(boundary)


def needs_review(evidence):
    return not evidence or not (evidence["start_hit"] and evidence["end_hit"]) or (
        evidence["coverage_ratio"] is not None and evidence["coverage_ratio"] < 0.999
    )


def admin_routes(destination, group, user, status=None):
    routes = Route.objects.filter(published_version__route_id=F("id"))
    routes = routes.filter(status=status or Route.Status.PUBLISHED)
    allowed = operator_regions(user)
    if allowed:
        routes = routes.filter(destination__region_code__in=allowed)
    if group in ("assigned", "review"):
        routes = routes.filter(destination=destination)
    else:
        routes = routes.filter(destination__status=Destination.Status.PUBLISHED).exclude(destination=destination)
    for route in routes.select_related(
        "published_version", "published_version__primary_destination", "published_version__route"
    ).order_by("id"):
        version = route.published_version
        evidence = evidence_for(version, destination.active_boundary)
        if group == "review" and not needs_review(evidence):
            continue
        if group == "matched" and not (evidence and evidence["hit"]):
            continue
        yield route.pk, {**route_data(version), "evidence": evidence}


def impact(destination):
    old = destination.active_boundary
    draft = draft_payload(destination)
    new = PreviewBoundary(draft["geometry"], draft["quality"])
    groups = {"added": [], "lost": [], "unchanged": [], "pending": []}
    route_versions = []
    scope = Q(destination=destination) | Q(published_version__trackindex=None)
    for boundary in (old, new):
        if boundary and boundary.geometry:
            scope |= intersects(shape(boundary.geometry).bounds, "published_version__trackindex__")
    for route in route_queryset().filter(scope):
        version = route.published_version
        route_versions.append(str(version.uuid))
        before = evidence_for(version, old)
        after = evidence_for(version, new)
        old_hit = before and before["hit"]
        new_hit = after and after["hit"]
        if not (old_hit or new_hit or route.destination_id == destination.pk):
            continue
        if after is None or not (old_hit or new_hit):
            bucket = "pending"
        elif old_hit and new_hit:
            bucket = "unchanged" if not (needs_review(after) and not needs_review(before)) else "lost"
        else:
            bucket = "added" if new_hit else "lost"
        groups[bucket].append({**route_data(version, compact=True), "evidence": after})
    warnings = []
    if new.geometry is None:
        warnings.append("范围待补充")
    else:
        polygon = shape(new.geometry)
        if draft["center_lon"] is not None and not polygon.covers(Point(draft["center_lon"], draft["center_lat"])):
            warnings.append("展示中心在范围之外")
        if polygon.area > 2:
            warnings.append("范围面积较大，请核对边界")
        for other in visible_destinations().exclude(pk=destination.pk).filter(intersects(polygon.bounds, "active_boundary__")).select_related("active_boundary"):
            geometry = other.active_boundary.geometry
            if geometry and polygon.intersection(shape(geometry)).area > 0:
                warnings.append(f"范围与「{other.name}」重叠")
    return {
        **groups, "warnings": warnings, "old_geometry": old.geometry if old else None, "new_geometry": new.geometry,
    }, fingerprint([route_versions, [warnings, *[[row["version_id"] for row in groups[name]] for name in groups]]])


def preview(destination, user, revision):
    draft_check(destination, revision)
    if destination.draft is None:
        raise APIError("DESTINATION_DRAFT_REQUIRED", status_code=409)
    data, impact_hash = impact(destination)
    token = signing.dumps({
        "destination": str(destination.uuid), "actor": user.pk, "draft_revision": revision,
        "base_revision": destination.revision, "impact_hash": impact_hash,
    }, salt=PREVIEW_SALT, compress=True)
    return {
        **data, "preview_id": token, "draft_revision": revision,
        "base_revision": destination.revision, "impact_hash": impact_hash,
    }


def replace_aliases(destination, names, previous_name=""):
    aliases = {normalize_alias(name): name for name in names}
    if previous_name and normalize_alias(previous_name) != normalize_alias(destination.name):
        aliases.setdefault(normalize_alias(previous_name), previous_name)
    destination.aliases.all().delete()
    DestinationAlias.objects.bulk_create([
        DestinationAlias(destination=destination, alias=alias, normalized_alias=key)
        for key, alias in aliases.items() if key != normalize_alias(destination.name)
    ])


@transaction.atomic
def publish(destination_uuid, user, payload):
    lock_catalog()
    destination = get_object_or_404(Destination.objects.select_for_update(), uuid=destination_uuid)
    require_destination(user, destination)
    token = payload["preview_id"]
    key = fingerprint([str(destination_uuid), user.pk, token])
    digest = fingerprint(payload)
    receipt = DestinationPublication.objects.filter(key=key).first()
    if receipt:
        if receipt.request_hash != digest:
            raise APIError("IDEMPOTENCY_CONFLICT", status_code=409)
        return receipt.response
    draft_check(destination, payload["draft_revision"])
    if destination.revision != payload["base_revision"] or destination.draft is None:
        raise APIError("REVISION_CONFLICT", status_code=409)
    try:
        reference = signing.loads(token, salt=PREVIEW_SALT, max_age=600)
    except signing.BadSignature as exc:
        raise APIError("PREVIEW_EXPIRED", status_code=409) from exc
    _, current_hash = impact(destination)
    expected = {
        "destination": str(destination.uuid), "actor": user.pk, "draft_revision": destination.draft_revision,
        "base_revision": destination.revision, "impact_hash": current_hash,
    }
    if reference != expected:
        raise APIError("PREVIEW_CHANGED", status_code=409)
    values = destination.draft
    destination.guide = values.get("guide", destination.guide)
    old_name = destination.name if destination.revision else ""
    destination.revision += 1
    destination.draft_revision += 1
    for key_name in ("name", "region_code", "summary", "center_lon", "center_lat"):
        setattr(destination, key_name, values[key_name] if key_name != "summary" else values[key_name] or "")
    boundary = {key_name: values.get(key_name) for key_name in ("geometry", "quality", "source_kind", "source_ref")}
    previous = boundary_data(destination.active_boundary)
    if boundary != previous and (boundary["geometry"] is not None or previous["geometry"] is not None):
        published_boundary = DestinationBoundary.objects.create(
            destination=destination, revision=destination.revision, geometry=boundary["geometry"],
            quality=boundary["quality"] or "approximate", source_kind=boundary["source_kind"] or "manual",
            source_ref=boundary["source_ref"] or "", operator=user, reason=payload["reason"],
        )
        destination.active_boundary = published_boundary if published_boundary.geometry else None
    destination.status = Destination.Status.PUBLISHED
    destination.draft = None
    destination.save()
    replace_aliases(destination, values["aliases"], old_name)
    response = destination_data(destination, admin_actions=capabilities(user))
    DestinationPublication.objects.create(
        key=key, request_hash=digest, destination=destination, operator=user,
        reason=payload["reason"], revision=destination.revision, response=response,
    )
    return response


@transaction.atomic
def reassign(route_uuid, user, values):
    lock_catalog()
    target = get_object_or_404(visible_destinations().select_for_update(), uuid=values["destination_id"])
    route = get_object_or_404(Route.objects.select_for_update(), uuid=route_uuid, status=Route.Status.PUBLISHED)
    current = get_object_or_404(route.versions, pk=route.published_version_id)
    require_region(user, target.region_code, getattr(current.primary_destination, "region_code", None))
    if current.uuid != values["version_id"]:
        if (current.primary_destination_id == target.pk and current.assignment_note == values["reason"]
                and current.assignment_confirmed_by_id == user.pk):
            return route_data(current)
        raise APIError("REVISION_CONFLICT", status_code=409, details={"current_version_id": str(current.uuid)})
    if current.primary_destination_id == target.pk:
        return route_data(current)
    fields = ("title", "description", "difficulty", "route_type", "distance_m", "ascent_m", "estimated_duration_s",
              "coverage", "geometry", "elevation_profile", "demo")
    version = RouteVersion.objects.create(
        route=route, version_no=current.version_no + 1, primary_destination=target,
        assignment_boundary=target.active_boundary, assignment_note=values["reason"], assignment_confirmed_by=user,
        content_source=current, **{name: getattr(current, name) for name in fields},
    )
    route.destination = target
    route.published_version = version
    route.save(update_fields=["destination", "published_version", "updated_at"])
    return route_data(version)


@transaction.atomic
def publish_route(user, values, route_uuid=None, key=None):
    lock_catalog()
    key_digest = fingerprint(key) if key else None
    request_hash = fingerprint([str(route_uuid), {**values, "destination_id": str(values["destination_id"]),
                                                 "version_id": str(values.get("version_id", ""))}])
    target = None
    if values["destination_id"] is not None:
        target = get_object_or_404(visible_destinations().select_for_update(), uuid=values["destination_id"])
    # A region-scoped operator cannot publish an unassigned route.
    require_region(user, getattr(target, "region_code", None))
    if key_digest:
        # Concurrent writes from one operator must consult the same receipt.
        type(user).objects.select_for_update().only("pk").get(pk=user.pk)
        receipt = HikingIdempotencyReceipt.objects.filter(
            owner=user, operation="route.publish", key_digest=key_digest,
        ).first()
        if receipt:
            if receipt.request_hash != request_hash:
                raise APIError("IDEMPOTENCY_CONFLICT", status_code=409)
            return receipt.response
    if route_uuid:
        route = get_object_or_404(Route.objects.select_for_update(), uuid=route_uuid)
        current = get_object_or_404(route.versions, pk=route.published_version_id)
        if current.uuid != values["version_id"]:
            raise APIError("REVISION_CONFLICT", status_code=409, details={"current_version_id": str(current.uuid)})
        require_region(user, getattr(current.primary_destination, "region_code", None))
        if getattr(target, "pk", None) != current.primary_destination_id:
            raise APIError("USE_ROUTE_REASSIGNMENT", status_code=422)
        version_no = current.version_no + 1
    else:
        route = Route.objects.create(destination=target)
        version_no = 1
    segments = [segment for segment in values["segments"] if len(set(segment)) > 1]
    fields = ("title", "description", "difficulty", "route_type", "ascent_m", "estimated_duration_s", "coverage")
    version = RouteVersion.objects.create(
        route=route, version_no=version_no, primary_destination=target,
        distance_m=round(Track(segments).total_m), geometry={"type": "MultiLineString", "coordinates": segments},
        assignment_boundary=target.active_boundary if target else None, assignment_note=values["reason"],
        assignment_confirmed_by=user, **{name: values[name] for name in fields},
    )
    route.destination = target
    route.published_version = version
    route.status = Route.Status.PUBLISHED
    route.withdrawn_at = None
    route.withdrawal_reason = ""
    route.withdrawal_requires_operator = False
    route.save(update_fields=[
        "destination", "published_version", "status", "withdrawn_at", "withdrawal_reason",
        "withdrawal_requires_operator", "updated_at",
    ])
    response = route_data(version)
    if key_digest:
        HikingIdempotencyReceipt.objects.create(
            owner=user, operation="route.publish", key_digest=key_digest, request_hash=request_hash, response=response,
        )
    return response


@transaction.atomic
def change_visibility(destination_uuid, user, values):
    lock_catalog()
    target_id = values.get("target_destination_id")
    ids = [destination_uuid, target_id] if target_id else [destination_uuid]
    rows = {row.uuid: row for row in Destination.objects.select_for_update().filter(uuid__in=ids).order_by("id")}
    destination = rows.get(destination_uuid)
    target = rows.get(target_id)
    if destination is None:
        raise APIError("DESTINATION_NOT_FOUND", status_code=404)
    require_destination(user, destination)
    if destination.revision != values["expected_revision"] or destination.status != Destination.Status.PUBLISHED:
        raise APIError("REVISION_CONFLICT", status_code=409)
    if target_id:
        if target is None or target.pk == destination.pk or target.status != Destination.Status.PUBLISHED:
            raise APIError("INVALID_MERGE_TARGET", status_code=422)
        require_destination(user, target)
        old_aliases = [alias.alias for alias in target.aliases.all()]
        old_aliases.extend(alias.alias for alias in destination.aliases.all())
        replace_aliases(target, old_aliases, destination.name)
    destination.status = Destination.Status.MERGED if target_id else Destination.Status.HIDDEN
    destination.merged_into = target
    destination.revision += 1
    destination.draft_revision += 1
    destination.save()
    response = destination_data(destination, admin_actions=capabilities(user))
    values = {key: str(value) for key, value in values.items()}
    key = fingerprint([str(destination_uuid), destination.revision, values])
    DestinationPublication.objects.create(
        key=key, request_hash=fingerprint(values), destination=destination, operator=user,
        reason=values["reason"], revision=destination.revision, response=response,
    )
    return response
