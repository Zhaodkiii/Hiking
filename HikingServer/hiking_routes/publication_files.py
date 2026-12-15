"""Build immutable route files and issue strictly version-scoped OSS links."""

import hashlib
import hmac
import json
import logging
import re
from datetime import timedelta
from io import BytesIO
from uuid import uuid5

import oss2
from django.conf import settings
from django.db import transaction
from django.shortcuts import get_object_or_404
from django.utils import timezone
from PIL import Image, ImageOps

from common.exceptions import APIError
from hiking_records.content import PHOTO_PIXEL_LIMIT
from hiking_records.storage import SIGNED_URL_SECONDS, bucket_for_upload, sign_get

from .models import Destination, RouteVersion, RouteVersionFile
from .services import published_routes, route_data


logger = logging.getLogger(__name__)


def visible_versions():
    return RouteVersion.objects.filter(
        route_id__in=published_routes().values("id"),
        primary_destination__status=Destination.Status.PUBLISHED,
    ).select_related("route", "primary_destination")


def version_for_download(route_uuid, version_no):
    return get_object_or_404(visible_versions(), route__uuid=route_uuid, version_no=version_no)


def read_original(upload):
    return _read_verified(upload.bucket, upload.final_key, upload.size_bytes, upload.sha256)


def _read_verified(bucket_name, key, expected_size, expected_sha256):
    bucket = bucket_for_upload(bucket_name)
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


def image_derivatives(content):
    """Create fresh RGB images so EXIF, thumbnails, ICC and XMP never carry over."""
    try:
        with Image.open(BytesIO(content)) as image:
            if image.width * image.height > PHOTO_PIXEL_LIMIT:
                raise ValueError
            oriented = ImageOps.exif_transpose(image).convert("RGB")
            display = _jpeg(oriented, (1920, 1920), 85)
            thumbnail = _jpeg(oriented, (450, 450), 78)
            return display, thumbnail
    except (OSError, ValueError, TypeError, Image.DecompressionBombError) as exc:
        raise APIError("INVALID_ROUTE_PHOTO", status_code=422) from exc


def _jpeg(image, size, quality):
    image = image.copy()
    image.thumbnail(size, Image.Resampling.LANCZOS)
    clean = Image.new("RGB", image.size)
    clean.paste(image)
    stream = BytesIO()
    clean.save(stream, format="JPEG", quality=quality, optimize=True)
    return stream.getvalue()


def _json(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode("utf-8")


def _write(route_uuid, version_uuid, path, role, required, content, mime="application/json"):
    bucket_name = settings.ALIYUN_OSS_BUCKET
    bucket = bucket_for_upload(bucket_name)
    sha256 = hashlib.sha256(content).hexdigest()
    key = f"hiking/{settings.HIKING_OSS_ENV}/routes/{route_uuid}/versions/{version_uuid}/{sha256}/{path}"
    try:
        bucket.put_object(key, content, headers={
            "Content-Type": mime, "x-oss-object-acl": "private",
            "x-oss-forbid-overwrite": "true",
        })
    except oss2.exceptions.OssError as exc:
        # Some SDK versions decode 409/FileAlreadyExists as a plain ServerError.
        if ((exc.status == 409 and exc.code in {"FileAlreadyExists", "ObjectAlreadyExists"})
                or isinstance(exc, oss2.exceptions.ObjectAlreadyExists)):
            _read_verified(bucket_name, key, len(content), sha256)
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
    by_waypoint = {point["id"]: {**point, "photos": []} for point in points}
    for index, (waypoint, display, thumbnail) in enumerate(photos, 1):
        photo = _variant_reference(version_uuid, index, "photo", display)
        thumb = _variant_reference(version_uuid, index, "thumbnail", thumbnail)
        if photo["final_key"].rsplit("/", 2)[0] != thumb["final_key"].rsplit("/", 2)[0]:
            raise APIError("INVALID_ROUTE_PHOTO", status_code=422)
        assets.extend((photo, thumb))
        item = {"file_id": str(photo["uuid"]), "thumbnail_file_id": str(thumb["uuid"]), "sort_order": index}
        if waypoint:
            by_waypoint[waypoint]["photos"].append(item)
        else:
            gallery.append(item)
    waypoints = list(by_waypoint.values())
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
            "waypoints": waypoints, "photos": gallery,
        })),
    ])
    lons, lats = zip(*(point for segment in segments for point in segment))
    manifest = {
        "schema_version": 1, "route_id": str(route_uuid), "version_id": str(version_uuid), "version_no": version_no,
        "route": {**route, "waypoints": waypoints, "photos": gallery},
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
    # Existing operator versions have geometry before the S4 migration. Build
    # their package on first request, then commit just one file index.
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


def sign_file(asset):
    return {
        "file_id": str(asset.uuid), "url": sign_get(asset),
        "expires_at": timezone.now() + timedelta(seconds=SIGNED_URL_SECONDS),
        "size": asset.size, "sha256": asset.sha256,
    }


def file_links(route_uuid, version_no, ids):
    version = version_for_download(route_uuid, version_no)
    assets = {asset.uuid: asset for asset in version.offline_files.filter(uuid__in=ids)}
    if assets.keys() != set(ids):
        raise APIError("FILE_NOT_FOUND", status_code=404)
    return [sign_file(assets[uid]) for uid in ids]


GPX_TTL = 900
GPX_SALT = "hiking.route.preview.gpx"


def sign_gpx(owner, size_bytes, sha256):
    from django.core import signing
    from uuid import uuid4
    key = f"hiking/{settings.HIKING_OSS_ENV}/uploads/{owner.pk}/{uuid4()}/source.gpx"
    token = signing.dumps([owner.pk, key, size_bytes, sha256], salt=GPX_SALT)
    headers = {"Content-Type": "application/gpx+xml", "Content-Length": str(size_bytes),
               "x-oss-object-acl": "private", "x-oss-forbid-overwrite": "true"}
    url = bucket_for_upload(settings.ALIYUN_OSS_BUCKET).sign_url(
        "PUT", key, GPX_TTL, headers=headers, slash_safe=True, additional_headers=["content-length"])
    return {"url": url, "token": token, "headers": headers}


def consume_gpx(owner, token):
    from django.core import signing
    try:
        user_id, key, size, digest = signing.loads(token, salt=GPX_SALT, max_age=GPX_TTL)
    except signing.BadSignature as exc:
        raise APIError("INVALID_GPX_UPLOAD", status_code=422) from exc
    if user_id != owner.pk or not key.startswith(f"hiking/{settings.HIKING_OSS_ENV}/uploads/{owner.pk}/"):
        raise APIError("INVALID_GPX_UPLOAD", status_code=403)
    bucket = settings.ALIYUN_OSS_BUCKET
    raw = _read_verified(bucket, key, size, digest)
    try:
        bucket_for_upload(bucket).delete_object(key)
    except oss2.exceptions.OssError:
        pass  # Staging lifecycle handles interrupted or abandoned uploads.
    try:
        return raw.decode("utf-8-sig")
    except UnicodeError as exc:
        raise APIError("INVALID_GPX", status_code=422) from exc
