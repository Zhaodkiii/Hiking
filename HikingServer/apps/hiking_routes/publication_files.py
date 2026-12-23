"""Build immutable route files and issue strictly version-scoped OSS links."""

import hashlib
import json
import logging
import re
from datetime import timedelta
from uuid import uuid5

import oss2
from django.conf import settings
from django.db import transaction
from django.db.models import Q
from django.shortcuts import get_object_or_404
from django.utils import timezone

from common.exceptions import APIError
from common.oss_acl import require_private_reuse
from common.oss_direct import read_checked, sign_put
from hiking_records.storage import (
    SIGNED_URL_SECONDS,
    already_exists,
    bucket_for_upload,
    worker_bucket,
    read_verified,
    sign_get,
)

from .models import Destination, RouteVersion, RouteVersionFile
from .services import published_routes, route_data

logger = logging.getLogger(__name__)


def visible_versions():
    return RouteVersion.objects.filter(
        Q(primary_destination__status=Destination.Status.PUBLISHED) | Q(primary_destination__isnull=True),
        route_id__in=published_routes().values("id"),
    ).select_related("route", "primary_destination")


def version_for_download(route_uuid, version_no):
    return get_object_or_404(visible_versions(), route__uuid=route_uuid, version_no=version_no)


def _json(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode("utf-8")


def _write(route_uuid, version_uuid, path, role, required, content, mime="application/json"):
    bucket_name = settings.ALIYUN_OSS_BUCKET
    bucket = worker_bucket(bucket_name)
    sha256 = hashlib.sha256(content).hexdigest()
    key = f"hiking/{settings.HIKING_OSS_ENV}/routes/{route_uuid}/versions/{version_uuid}/{sha256}/{path}"
    try:
        bucket.put_object(key, content, headers={
            "Content-Type": mime, "x-oss-object-acl": "private",
            "x-oss-forbid-overwrite": "true",
        })
    except oss2.exceptions.OssError as exc:
        # Some SDK versions decode 409/FileAlreadyExists as a plain ServerError.
        if already_exists(exc):
            require_private_reuse(bucket, key)
            read_verified(bucket, key, len(content), sha256)
        else:
            logger.warning("route package write failed version=%s role=%s status=%s code=%s oss_request=%s",
                           version_uuid, role, exc.status, exc.code, getattr(exc, "request_id", None))
            raise APIError("OSS_UNAVAILABLE", status_code=503) from exc
    return {
        "uuid": uuid5(version_uuid, path), "bucket": bucket_name, "final_key": key, "path": path, "role": role,
        "size": len(content), "sha256": sha256, "required": required,
    }


def _public_file(asset):
    return {**{field: asset[field] for field in ("path", "role", "size", "sha256", "required")},
            "file_id": str(asset["uuid"])}


def _variant_reference(version_uuid, index, role, descriptor):
    """Only immutable, sanitized media can be bound to a public version."""
    name = "thumb.jpg" if role == "thumbnail" else "display.jpg"
    path = f"photos/{index}/{name}"
    digest = descriptor["sha256"]
    prefix = f"hiking/{settings.HIKING_OSS_ENV}/media/"
    if (descriptor["bucket"] != settings.ALIYUN_OSS_BUCKET or descriptor["size"] <= 0
            or not re.fullmatch(r"[0-9a-f]{64}", digest)
            or not re.fullmatch(re.escape(prefix) + r"[0-9]+/[0-9a-fA-F-]{36}/v1/"
                                + re.escape(f"{digest}/{name}"), descriptor["final_key"])):
        raise APIError("INVALID_ROUTE_PHOTO", status_code=422)
    return {
        "uuid": uuid5(version_uuid, path), "path": path, "role": role, "required": role == "thumbnail",
        **{field: descriptor[field] for field in ("bucket", "final_key", "size", "sha256")},
    }


def create_package(route, version_uuid, route_uuid, version_no, points, photos):
    """Return database rows only after every blob exists at a server-owned key."""
    assets = []
    gallery = []
    photo_descriptors = {}
    by_waypoint = {point["id"]: {**point, "photos": []} for point in points}
    for index, (waypoint, display, thumbnail) in enumerate(photos, 1):
        photo = _variant_reference(version_uuid, index, "photo", display)
        thumb = _variant_reference(version_uuid, index, "thumbnail", thumbnail)
        if photo["final_key"].rsplit("/", 2)[0] != thumb["final_key"].rsplit("/", 2)[0]:
            raise APIError("INVALID_ROUTE_PHOTO", status_code=422)
        assets.extend((photo, thumb))
        item = {"file_id": str(photo["uuid"]), "thumbnail_file_id": str(thumb["uuid"]), "sort_order": index}
        photo_descriptors[item["file_id"]] = {
            "thumbnail_size": thumb["size"], "thumbnail_sha256": thumb["sha256"],
            "display_size": photo["size"], "display_sha256": photo["sha256"],
        }
        if waypoint:
            by_waypoint[waypoint]["photos"].append(item)
        else:
            gallery.append(item)
    waypoints = list(by_waypoint.values())
    # Keep large digest fields out of list rows. Newly written offline packages and
    # online details share a projection, without changing older package bytes.
    details = _with_photo_details(
        {"waypoints": waypoints, "photos": gallery},
        lambda item: {**item, **photo_descriptors[item["file_id"]]},
    )
    segments = route["geometry"]["coordinates"]
    geojson = {
        "type": "FeatureCollection",
        "features": [{
            "type": "Feature", "id": str(index),
            "properties": {"kind": "track_segment", "sequence": index, "name": route["title"]},
            "geometry": {"type": "LineString", "coordinates": segment},
        } for index, segment in enumerate(segments, 1)],
    }
    assets.extend([
        _write(route_uuid, version_uuid, "track.geojson", "track", True, _json(geojson), "application/geo+json"),
        _write(route_uuid, version_uuid, "waypoints.json", "waypoints", True, _json({
            "route_id": str(route_uuid), "version_no": version_no,
            **details,
        })),
    ])
    lons, lats = zip(*(point for segment in segments for point in segment))
    manifest = {
        "schema_version": 1, "route_id": str(route_uuid), "version_id": str(version_uuid), "version_no": version_no,
        "route": {**route, **details},
        "bbox": [min(lons), min(lats), max(lons), max(lats)],
        "total_bytes": sum(asset["size"] for asset in assets),
        "files": [_public_file(asset) for asset in assets],
    }
    assets.append(_write(route_uuid, version_uuid, "offline/manifest.json", "manifest", True, _json(manifest)))
    return assets, waypoints, gallery


def _copy_content(version):
    source = version.content_source
    if source is None:
        return [], []
    while source.content_source_id and not source.offline_files.filter(role="manifest").exists():
        source = source.content_source
    files = {str(asset.uuid): asset for asset in source.offline_files.filter(role__in=["photo", "thumbnail"])}
    points = []
    photos = []
    for item in [*source.public_waypoints, {"photos": source.public_photos}]:
        waypoint = item.get("id")
        if waypoint:
            points.append({key: value for key, value in item.items() if key != "photos"})
        for photo in item.get("photos", []):
            display = files[photo["file_id"]]
            thumbnail = files[photo["thumbnail_file_id"]]
            photos.append((photo["sort_order"], waypoint, display, thumbnail))

    def descriptor(asset):
        return {key: getattr(asset, key) for key in ("bucket", "final_key", "size", "sha256")}

    photos.sort(key=lambda row: row[0])
    return points, [(point, descriptor(image), descriptor(thumb)) for _, point, image, thumb in photos]


def get_manifest_file(version):
    manifest = version.offline_files.filter(role="manifest").first()
    if manifest:
        return manifest
    # Operator-published versions are packaged on demand. Concurrent readers
    # can build descriptors, but only one transaction commits the index.
    points, photos = _copy_content(version)
    assets, public_waypoints, public_photos = create_package(
        route_data(version, include_elevation=True), version.uuid, version.route.uuid, version.version_no, points, photos,
    )
    with transaction.atomic():
        locked = RouteVersion.objects.select_for_update().get(pk=version.pk)
        manifest = locked.offline_files.filter(role="manifest").first()
        if manifest:
            return manifest
        RouteVersionFile.objects.bulk_create(RouteVersionFile(version=locked, **asset) for asset in assets)
        if public_waypoints or public_photos:
            locked.public_waypoints = public_waypoints
            locked.public_photos = public_photos
            locked.save(update_fields=["public_waypoints", "public_photos"])
        return locked.offline_files.get(role="manifest")


def _validate_reference(asset, version):
    # A database reference alone must never allow an original or staging key
    # to be delivered in a public package.
    expected_paths = {"track": "track.geojson", "waypoints": "waypoints.json", "manifest": "offline/manifest.json"}
    if (asset.version_id != version.pk or asset.uuid != uuid5(version.uuid, asset.path)
            or asset.size <= 0 or asset.bucket != settings.ALIYUN_OSS_BUCKET
            or not re.fullmatch("[0-9a-f]{64}", asset.sha256)):
        raise APIError("FILE_NOT_FOUND", status_code=404)
    if asset.role in ("photo", "thumbnail"):
        match = re.fullmatch(r"photos/([1-9][0-9]{0,8})/(?:display|thumb)\.jpg", asset.path)
        if not match:
            raise APIError("FILE_NOT_FOUND", status_code=404)
        try:
            variant = _variant_reference(version.uuid, int(match[1]), asset.role, vars(asset))
        except APIError:
            raise APIError("FILE_NOT_FOUND", status_code=404) from None
        if variant["path"] != asset.path:
            raise APIError("FILE_NOT_FOUND", status_code=404)
    else:
        expected = expected_paths.get(asset.role)
        prefix = f"hiking/{settings.HIKING_OSS_ENV}/routes/{version.route.uuid}/versions/{version.uuid}"
        if not expected or asset.path != expected or asset.final_key != f"{prefix}/{asset.sha256}/{expected}":
            raise APIError("FILE_NOT_FOUND", status_code=404)


def public_detail(version):
    """Attach only validated, immutable display descriptors to an authorized detail.

    Do not rewrite stored manifests, expose source identities or sign on a cache hit.
    """
    data = route_data(version, include_elevation=True)
    if not (data["photos"] or any(point.get("photos") for point in data["waypoints"])):
        return data
    assets = {}
    for asset in version.offline_files.filter(role__in=("photo", "thumbnail")):
        try:
            _validate_reference(asset, version)
        except APIError:
            continue
        assets[str(asset.uuid)] = asset

    def describe(photo):
        display = assets.get(photo.get("file_id"))
        thumb = assets.get(photo.get("thumbnail_file_id"))
        if not (display and thumb and display.role == "photo" and thumb.role == "thumbnail"
                and display.path.rsplit("/", 1)[0] == thumb.path.rsplit("/", 1)[0]
                and display.final_key.rsplit("/", 2)[0] == thumb.final_key.rsplit("/", 2)[0]):
            return photo
        return {
            **photo, "thumbnail_size": thumb.size, "thumbnail_sha256": thumb.sha256,
            "display_size": display.size, "display_sha256": display.sha256,
        }

    return _with_photo_details(data, describe)


def _with_photo_details(data, describe):
    data["photos"] = [describe(photo) for photo in data["photos"]]
    data["waypoints"] = [
        {**point, "photos": [describe(photo) for photo in point["photos"]]} if point.get("photos") else point
        for point in data["waypoints"]
    ]
    return data


def _issue_link(asset):
    return {
        "file_id": str(asset.uuid), "url": sign_get(asset),
        "expires_at": timezone.now() + timedelta(seconds=SIGNED_URL_SECONDS),
        "size": asset.size, "sha256": asset.sha256,
    }


def sign_file(asset, version):
    _validate_reference(asset, version)
    return _issue_link(asset)


def version_links(version, ids):
    assets = {asset.uuid: asset for asset in version.offline_files.filter(uuid__in=ids)}
    if assets.keys() != set(ids):
        raise APIError("FILE_NOT_FOUND", status_code=404)
    # Reject the entire batch before requesting even the first signature.
    for asset in assets.values():
        _validate_reference(asset, version)
    if not visible_versions().filter(pk=version.pk).exists():
        raise APIError("FILE_NOT_FOUND", status_code=404)
    links = [_issue_link(assets[uid]) for uid in ids]
    if not visible_versions().filter(pk=version.pk).exists():
        raise APIError("FILE_NOT_FOUND", status_code=404)
    return links


GPX_TTL = 900
GPX_SALT = "hiking.route.preview.gpx"


def sign_gpx(owner, size_bytes, sha256):
    from uuid import uuid4

    from django.core import signing
    key = f"hiking/{settings.HIKING_OSS_ENV}/uploads/{owner.pk}/{uuid4()}/source.gpx"
    token = signing.dumps([owner.pk, key, size_bytes, sha256], salt=GPX_SALT)
    url, headers = sign_put(bucket_for_upload(settings.ALIYUN_OSS_BUCKET), key, GPX_TTL,
                            "application/gpx+xml", size=size_bytes)
    return {"url": url, "token": token, "headers": headers}


def gpx_source(owner, token):
    from django.core import signing
    try:
        user_id, key, size, digest = signing.loads(token, salt=GPX_SALT, max_age=GPX_TTL)
    except signing.BadSignature as exc:
        raise APIError("INVALID_GPX_UPLOAD", status_code=422) from exc
    if user_id != owner.pk or not key.startswith(f"hiking/{settings.HIKING_OSS_ENV}/uploads/{owner.pk}/"):
        raise APIError("INVALID_GPX_UPLOAD", status_code=403)
    return key, size, digest


def consume_gpx(owner, token):
    key, size, digest = gpx_source(owner, token)
    raw = read_checked(worker_bucket(), key, size=size, sha256=digest, mime="application/gpx+xml")
    try:
        return raw.decode("utf-8-sig")
    except UnicodeError as exc:
        raise APIError("INVALID_GPX", status_code=422) from exc


def cleanup_gpx(owner, token):
    try:
        key, _, _ = gpx_source(owner, token)
        worker_bucket().delete_object(key)
    except (APIError, oss2.exceptions.OssError):
        pass  # A lifecycle rule handles expired uploads and interrupted cleanup.
