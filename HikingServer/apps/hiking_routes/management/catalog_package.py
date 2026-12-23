"""Offline package builder used only by the local operator KMZ import command."""
import hashlib
import hmac
import json
import logging
import re
from uuid import uuid5
import oss2
from django.conf import settings

from common.exceptions import APIError
from common.oss_acl import require_private_reuse
from common.oss_direct import worker_bucket
from hiking_routes.publication_files import _with_photo_details

logger = logging.getLogger(__name__)


def read_verified(bucket, key, expected_size, expected_sha256):
    response = None
    try:
        response = bucket.get_object(key)
        contents = response.read(expected_size + 1)
    except oss2.exceptions.OssError as exc:
        raise APIError("OSS_UNAVAILABLE", status_code=503) from exc
    finally:
        if response is not None:
            response.close()
    if len(contents) != expected_size or not hmac.compare_digest(hashlib.sha256(contents).hexdigest(), expected_sha256):
        raise APIError("ROUTE_SOURCE_FILE_MISMATCH", status_code=422)
    return contents


def already_exists(exc):
    return (isinstance(exc, oss2.exceptions.ObjectAlreadyExists)
            or (exc.status == 409 and exc.code in {"FileAlreadyExists", "ObjectAlreadyExists"}))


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
