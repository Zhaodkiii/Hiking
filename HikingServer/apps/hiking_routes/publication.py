"""Preview and publish a user-owned activity or GPX without exposing its source."""

from datetime import timedelta
from types import SimpleNamespace
from uuid import uuid4, uuid5

from django.db import transaction
from django.shortcuts import get_object_or_404
from django.utils import timezone

from common.exceptions import APIError
from hiking_records.models import (
    HikingActivity,
    HikingActivityRevision,
    HikingIdempotencyReceipt,
    HikingUploadSession,
    PendingActivitySnapshot,
)
from hiking_records.storage import read_original, sign_get

from .geo_store import PreparedRouteGeometry
from .models import Route, RouteVersion, RouteVersionFile, UserRoutePreview
from .publication_files import create_package
from .publication_geometry import (
    activity_segments,
    crop_track, display_segments, retained_ascent,
    gpx_waypoints_after_trim,
    parse_publication_gpx,
    public_waypoint,
    published_elevation_profile,
)
from .services import (
    fingerprint,
    lock_catalog,
    require_region,
    route_data,
    visible_destinations,
)

PREVIEW_LIFETIME = timedelta(hours=24)
_FIELDS = ("title", "description", "difficulty", "route_type", "coverage", "estimated_duration_s")


def _activity_source(owner, activity_uuid, number):
    source = get_object_or_404(
        HikingActivityRevision.objects.select_related("track_upload", "activity"),
        owner=owner, activity__owner=owner, activity__deleted_at__isnull=True,
        activity__uuid=activity_uuid, revision=number, kind="upsert",
    )
    _check_source(source)
    return source


def _check_source(source):
    if source.activity.deleted_at is not None or source.activity.sync_revision != source.revision:
        raise APIError("ROUTE_SOURCE_CHANGED", status_code=409)
    if source.manifest["status"] != "finished" or source.track_upload_id is None:
        raise APIError("FINISHED_TRACK_REQUIRED", status_code=422)


def _photo_ranges(parts):
    ranges = {}
    before = 0
    for part in parts:
        start, end = (int(part[key] * 1000 + 0.5) for key in ("source_start_m", "source_end_m"))
        ranges.setdefault(part["source_segment_id"], []).append((start, end, before))
        before += end - start
    return ranges


def validate_photo_confirmation(manifest, values):
    """Only unlocated standalone attachments require the author's explicit consent."""
    approved = set(values.get("confirmed_unlocated_photo_ids", ()))
    required = set()
    if values.get("trim_start_m") or values.get("trim_end_m"):
        required = {
            item["attachment_id"] for item in manifest.get("attachments", [])
            if not item.get("waypoint_id") and item["role"] in ("activity_photo", "review_photo")
            and item.get("segment_id") is None and item.get("offset_mm") is None
        }
    if required and not approved:
        raise APIError("ROUTE_PHOTO_POSITION_REQUIRED", status_code=422)
    if approved != required:
        raise APIError("ROUTE_PHOTO_CONFIRMATION_MISMATCH", status_code=422)
    return approved


def _activity_photos(manifest, waypoints, retained, original, approved):
    included = {point["id"]: point["distance_from_start_m"] for point in waypoints}
    cropped = retained is not original
    visible = _photo_ranges(retained)
    source = _photo_ranges(original) if cropped else visible
    ordered, seen = [], set()
    for item in manifest.get("attachments", []):
        identifier = item["attachment_id"]
        if identifier in seen:
            continue
        seen.add(identifier)
        waypoint = item.get("waypoint_id")
        if waypoint:
            if waypoint not in included:
                continue
            along = round(included[waypoint] * 1000)
        else:
            segment, offset = item.get("segment_id"), item.get("offset_mm")
            located = type(offset) is int and any(a <= offset <= b for a, b, _ in source.get(segment, ()))
            if cropped and not located and identifier not in approved:
                raise APIError("ROUTE_PHOTO_POSITION_REQUIRED", status_code=422)
            along = next((base + offset - a for a, b, base in visible.get(segment, ())
                          if a <= offset <= b), None) if located else None
            if cropped and located and along is None:
                continue
        order = (along is None, along, item.get("captured_at") or "~", item.get("sort_order", 0), identifier)
        ordered.append((order, {"id": identifier, "waypoint_id": waypoint, "source_file_id": item["file_id"]}))
    return [photo for _, photo in sorted(ordered)], len(seen) - len(ordered)


def scope_hash(preview):
    # The stored geometry descriptor is immutable and already content-addressed.
    return fingerprint([preview.source_revision_id, preview.destination_id, preview.destination_revision,
                        str(preview.expected_version_uuid), preview.__dict__["payload"]])


def _check_update(owner, route_uuid, version_uuid, destination, *, lock=False, status=None):
    routes = Route.objects.select_for_update() if lock else Route.objects.all()
    route = get_object_or_404(routes, uuid=route_uuid, owner=owner)
    current = get_object_or_404(route.versions, pk=route.published_version_id)
    if route.withdrawal_requires_operator:
        raise APIError("ROUTE_WITHDRAWN_BY_OPERATOR", status_code=403)
    if current.uuid != version_uuid or (status is not None and route.status != status):
        raise APIError("REVISION_CONFLICT", status_code=409, details={"current_version_id": str(current.uuid), "current_status": route.status})
    if current.primary_destination_id != destination.pk:
        raise APIError("USE_ROUTE_REASSIGNMENT", status_code=422)
    return route, current.version_no + 1


def preview_fields(owner, values):
    destination = get_object_or_404(visible_destinations(), uuid=values["destination_id"])
    route_uuid = values.get("route_id") or uuid4()
    expected = values.get("expected_version_id")
    expected_status = None
    if expected:
        route, _ = _check_update(owner, route_uuid, expected, destination)
        expected_status = route.status
    source = None
    waypoints = []
    photos = []
    approved = set()
    if "activity_id" in values:
        source = _activity_source(owner, values["activity_id"], values["source_revision"])
        approved = validate_photo_confirmation(source.manifest, values)
        upload = source.track_upload
        if (upload.owner_id != owner.pk or upload.activity_id != source.activity_id
                or upload.purpose != HikingUploadSession.Purpose.TRACK or not upload.file_id
                or upload.file.user_id != owner.pk or upload.file.is_deleted):
            raise APIError("FILE_NOT_FOUND", status_code=404)
        segments = activity_segments(read_original(upload))
    else:
        from .publication_files import consume_gpx
        content = consume_gpx(owner, values["gpx_token"])
        segments, waypoints = parse_publication_gpx(content, include_waypoints=values.get("include_gpx_waypoints", True))
    retained = crop_track(segments, values["trim_start_m"], values["trim_end_m"])
    warnings = []
    if source is not None:
        cropped = bool(values["trim_start_m"] or values["trim_end_m"])
        original = crop_track(segments, 0, 0) if cropped else retained
        points = source.manifest.get("waypoints", [])
        for item in points:
            waypoint = public_waypoint(item, retained, original)
            if waypoint is None:
                if not cropped:
                    raise APIError("INVALID_ROUTE_WAYPOINT", status_code=422)
                continue
            waypoints.append(waypoint)
        photos, hidden = _activity_photos(source.manifest, waypoints, retained, original, approved)
        if hidden or len(points) != len(waypoints):
            warnings.append(f"已隐藏裁剪范围外的 {len(points) - len(waypoints)} 个标记点和 {hidden} 张照片")
    elif waypoints and (values["trim_start_m"] or values["trim_end_m"]):
        waypoints, warnings = gpx_waypoints_after_trim(waypoints, retained, crop_track(segments, 0, 0))
    geometry = {"type": "MultiLineString", "coordinates": display_segments(retained)}
    return {
        "owner": owner, "destination": destination, "destination_revision": destination.revision,
        "route_uuid": route_uuid, "expected_version_uuid": expected, "source_revision": source,
        "payload": {
            **{field: values[field] for field in _FIELDS},
            "_confirmed_unlocated_photo_ids": sorted(approved),
            "ascent_m": values["ascent_m"] if values["ascent_m"] is not None else retained_ascent(retained), "expected_status": expected_status,
            "_schema": 1, "_trim": [values["trim_start_m"], values["trim_end_m"]],
            "distance_m": round(sum(p["source_end_m"] - p["source_start_m"] for p in retained)),
            "geometry": geometry, "elevation_profile": published_elevation_profile(retained),
            "waypoints": waypoints, "photos": photos, "warnings": warnings,
        },
        "expires_at": timezone.now() + PREVIEW_LIFETIME,
    }


def make_preview(owner, values, *, claim=None):
    if UserRoutePreview.objects.filter(owner=owner, published_version=None, expires_at__gt=timezone.now()).exclude(uuid=values.get("replaces_preview_id")).count() >= 100:
        raise APIError("ROUTE_PREVIEW_LIMIT", status_code=429)
    snapshot = None
    if "snapshot_id" in values:
        snapshot = get_object_or_404(
            PendingActivitySnapshot.objects.select_related("revision"),
            owner=owner, activity__owner=owner, activity__uuid=values["activity_id"],
            activity__deleted_at__isnull=True, snapshot_uuid=values["snapshot_id"],
        )
        if snapshot.state != "ready" or not snapshot.revision_id:
            code = "SNAPSHOT_NOT_READY" if snapshot.state == "pending" else "ROUTE_SOURCE_CHANGED"
            raise APIError(code, status_code=409)
        if (snapshot.revision.activity_id != snapshot.activity_id
                or snapshot.revision.snapshot_uuid != snapshot.snapshot_uuid):
            raise APIError("ROUTE_SOURCE_CHANGED", status_code=409)
        values = {**values, "source_revision": snapshot.revision.revision}
    fields = preview_fields(owner, values)
    if snapshot is not None:
        from .snapshot_publication import confirmation_hash
        confirmation = {**values, "destination_revision": fields["destination_revision"]}
        fields["payload"]["_scope_hash"] = confirmation_hash(confirmation, snapshot.manifest, fields["payload"])
        fields["payload"]["_snapshot_id"] = str(snapshot.snapshot_uuid)
    # All object I/O precedes the short SQL transaction. A stale task must
    # never retire the prior draft after another worker has taken its lease.
    fields["payload"]["geometry"] = PreparedRouteGeometry.prepare(fields["payload"]["geometry"])
    # Invalidate only the previous private preview of this draft. A stale open
    # review must never publish a less restrictive crop after it was replaced.
    with transaction.atomic():
        if claim is not None and not claim.select_for_update().first():
            return None
        if previous := values.get("replaces_preview_id"):
            old = UserRoutePreview.objects.select_for_update().filter(owner=owner, uuid=previous).first()
            if old and old.published_version_id:
                raise APIError("ROUTE_ALREADY_PUBLISHED", status_code=409)
            if old and old.publication_jobs.exclude(state__in=["cancelled", "needs_review"]).exists():
                raise APIError("PUBLICATION_IN_PROGRESS", status_code=409)
            if old:
                old.expires_at = timezone.now()
                old.save(update_fields=["expires_at"])
        row = UserRoutePreview.objects.create(**fields)
        if claim is not None:
            claim.update(state="ready", token=None, preview=row, request_data={})
        if token := values.get("gpx_token"):
            from .publication_files import cleanup_gpx
            transaction.on_commit(lambda: cleanup_gpx(owner, token), robust=True)
        # Use the same immutable descriptor for the initial and restored scope hash.
        return UserRoutePreview.objects.select_related("source_revision__activity", "destination").get(pk=row.pk)


def preview_data(preview, *, thumbnails=True):
    data = {key: value for key, value in preview.payload.items() if key != "expected_status" and not key.startswith("_")}
    data["photos"] = [{key: photo[key] for key in ("id", "waypoint_id")} for photo in data["photos"]]
    source = preview.source_revision
    if thumbnails and source and data["photos"]:
        uploads = photo_uploads(preview)
        for photo, original in zip(data["photos"], preview.__dict__["payload"]["photos"]):
            upload = uploads[original["source_file_id"]]
            asset = getattr(upload, "photo_asset", None)
            if asset and asset.state == "ready" and asset.thumbnail:
                descriptor = asset.thumbnail
                photo.update(thumbnail_url=sign_get(SimpleNamespace(**descriptor)),
                             thumbnail_size=descriptor["size"], thumbnail_sha256=descriptor["sha256"])
            else:
                # Private owner-only preview. OSS transforms lazily and the URL
                # cannot be repurposed to fetch the full-resolution original.
                photo["thumbnail_url"] = sign_get(upload, preview_thumbnail=True)
    return {
        **data, "scope_hash": preview.payload.get("_scope_hash") or scope_hash(preview),
        "scope_schema": 1 if "_scope_hash" in preview.payload else None,
        "snapshot_id": preview.payload.get("_snapshot_id"), "destination_revision": preview.destination_revision,
        "preview_id": str(preview.uuid), "expires_at": preview.expires_at,
        "public_photos": len(data["photos"]), "public_waypoints": len(data["waypoints"]),
        "hidden_photos": len(source.manifest.get("attachments", [])) - len(data["photos"]) if source else 0,
        "hidden_waypoints": len(source.manifest.get("waypoints", [])) - len(data["waypoints"]) if source else 0,
        "source_activity_id": str(source.activity.uuid) if source else None,
        "source_revision": source.revision if source else None,
        "destination_id": str(preview.destination.uuid), "destination_name": preview.destination.name,
        "route_id": str(preview.route_uuid) if preview.expected_version_uuid else None,
    }


def _receipt(owner, digest, request_hash):
    receipt = HikingIdempotencyReceipt.objects.filter(
        owner=owner, operation="route.user.publish", key_digest=digest,
    ).first()
    if receipt:
        if receipt.request_hash != request_hash:
            raise APIError("IDEMPOTENCY_CONFLICT", status_code=409)
        return receipt.response
    return None


def _result(version):
    return {**route_data(version, include_elevation=True), "route_id": str(version.route.uuid)}


def photo_uploads(preview):
    photos = preview.__dict__["payload"]["photos"]
    if not photos:
        return {}
    identifiers = {photo["source_file_id"] for photo in photos}
    source = preview.source_revision
    uploads = {
        str(upload.file_uuid): upload for upload in HikingUploadSession.objects.select_related("photo_asset", "activity", "file").filter(
            pk__in=source.revision_files.values("upload_id"), owner_id=preview.owner_id,
            activity_id=source.activity_id, file_uuid__in=identifiers,
            purpose=HikingUploadSession.Purpose.PHOTO, file__user_id=preview.owner_id, file__is_deleted=False,
        )
    }
    if uploads.keys() != identifiers:
        raise APIError("FILE_NOT_FOUND", status_code=404)
    return uploads


def _photo_references(preview, points_by_source, uploads):
    result = []
    for photo in preview.payload["photos"]:
        asset = uploads[photo["source_file_id"]].photo_asset
        if asset.state != "ready" or not asset.display or not asset.thumbnail:
            raise APIError("PHOTO_NOT_READY", status_code=409)
        result.append((points_by_source.get(photo["waypoint_id"]), asset.display, asset.thumbnail))
    return result


def _validate_preview(preview, destination, *, accepted=False):
    if preview.source_revision_id and preview.__dict__["payload"].get("_schema") != 1:
        raise APIError("ROUTE_PREVIEW_EXPIRED", status_code=410)
    if not accepted and preview.expires_at <= timezone.now():
        raise APIError("ROUTE_PREVIEW_EXPIRED", status_code=410)
    if destination.status != destination.Status.PUBLISHED or destination.revision != preview.destination_revision:
        raise APIError("ROUTE_DESTINATION_CHANGED", status_code=409)
    if preview.source_revision_id:
        _check_source(preview.source_revision)


def _prepare_assets(preview, version_no, uploads=None):
    payload = preview.payload
    points = [{
        **point, "id": str(uuid5(preview.version_uuid, f"waypoint/{index}")),
    } for index, point in enumerate(payload["waypoints"], 1)]
    points_by_source = {old["id"]: new["id"] for old, new in zip(payload["waypoints"], points)}
    route = Route(uuid=preview.route_uuid)
    version = RouteVersion(
        uuid=preview.version_uuid, route=route, version_no=version_no, primary_destination=preview.destination,
        assignment_confirmed_at=preview.created_at, elevation_profile=payload.get("elevation_profile", []),
        **{field: payload[field] for field in (*_FIELDS, "ascent_m", "distance_m", "geometry")},
    )
    return create_package(
        route_data(version, include_elevation=True), preview.version_uuid, preview.route_uuid, version_no, points,
        _photo_references(preview, points_by_source, uploads or {}),
    )


def publish_gpx_preview(owner, preview_uuid, digest):
    request_hash = fingerprint(str(preview_uuid))
    if response := _receipt(owner, digest, request_hash):
        return response
    preview = get_object_or_404(
        UserRoutePreview.objects.select_related("destination", "published_version"),
        owner=owner, uuid=preview_uuid, source_revision__isnull=True,
    )
    if preview.published_version_id:
        return _store_publication(owner, preview_uuid, digest, request_hash, None)
    _validate_preview(preview, preview.destination)
    version_no = 1
    if preview.expected_version_uuid:
        _, version_no = _check_update(
            owner, preview.route_uuid, preview.expected_version_uuid, preview.destination,
            status=preview.payload.get("expected_status"),
        )
    package = _prepare_assets(preview, version_no)
    return _store_publication(owner, preview_uuid, digest, request_hash, package,
                              prepared=PreparedRouteGeometry(preview))


@transaction.atomic
def _store_publication(owner, preview_uuid, digest, request_hash, package, *, accepted=None, prepared=None):
    lock_catalog()
    if not accepted and (response := _receipt(owner, digest, request_hash)):
        return response
    preview = get_object_or_404(UserRoutePreview.objects.select_for_update(), owner=owner, uuid=preview_uuid)
    if preview.published_version_id:
        version = preview.published_version
    else:
        from .community_rules import enforce
        enforce(owner, "publish")
        destination = preview.destination
        if preview.source_revision_id:
            # Serialize with activity deletion or a new private snapshot.
            source = preview.source_revision
            source.activity = HikingActivity.objects.select_for_update().get(pk=source.activity_id)
        _validate_preview(preview, destination, accepted=accepted is not None)
        if accepted is not None and scope_hash(preview) != scope_hash(accepted):
            raise APIError("SCOPE_CHANGED", status_code=409)
        payload = preview.__dict__["payload"]
        geometry = PreparedRouteGeometry(accepted) if accepted else prepared
        if geometry is None or geometry.ref != payload["geometry"]:
            raise APIError("SCOPE_CHANGED", status_code=409)
        if preview.expected_version_uuid:
            route, version_no = _check_update(
                owner, preview.route_uuid, preview.expected_version_uuid, destination, lock=True,
                status=payload.get("expected_status"),
            )
        else:
            route = Route.objects.create(uuid=preview.route_uuid, destination=destination, owner=owner)
            version_no = 1
        assets, points, gallery = package
        version = RouteVersion.objects.create(
            uuid=preview.version_uuid, route=route, version_no=version_no, primary_destination=destination,
            assignment_boundary=destination.active_boundary, assignment_confirmed_by=owner,
            public_waypoints=points, public_photos=gallery, elevation_profile=payload.get("elevation_profile", []),
            geometry=geometry, **{field: payload[field] for field in (*_FIELDS, "ascent_m", "distance_m")},
        )
        RouteVersionFile.objects.bulk_create(RouteVersionFile(version=version, **asset) for asset in assets)
        route.destination = destination
        route.published_version = version
        route.status = Route.Status.PUBLISHED
        route.withdrawn_at = None
        route.withdrawal_reason = ""
        route.save(update_fields=["destination", "published_version", "status", "withdrawn_at", "withdrawal_reason", "updated_at"])
        preview.published_version = version
        preview.save(update_fields=["published_version"])
    if accepted:
        return {"route_id": str(version.route.uuid), "version_id": str(version.uuid),
                "version_no": version.version_no, "published_at": version.assignment_confirmed_at.isoformat()}
    response = _result(version)
    HikingIdempotencyReceipt.objects.create(
        owner=owner, operation="route.user.publish", key_digest=digest, request_hash=request_hash, response=response,
    )
    return response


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
