"""Sign direct uploads and issue version-scoped links, with no file content I/O."""
import re
from datetime import timedelta
from uuid import UUID, uuid5
from django.conf import settings
from django.core import signing
from django.db.models import Q
from django.shortcuts import get_object_or_404
from django.utils import timezone

from common.exceptions import APIError
from common.oss_direct import bucket_for_upload, sign_put
from hiking_records.storage import SIGNED_URL_SECONDS, sign_get

from .geo_store import catalog_validation_key, boundary_reference, mobile_object_key, route_reference
from .models import Destination, RouteVersion
from .services import published_routes, route_data


def visible_versions():
    return RouteVersion.objects.filter(
        Q(primary_destination__status=Destination.Status.PUBLISHED) | Q(primary_destination__isnull=True),
        route_id__in=published_routes().values("id"),
    ).select_related("route", "primary_destination")


def version_for_download(route_uuid, version_no):
    return get_object_or_404(visible_versions(), route__uuid=route_uuid, version_no=version_no)


def get_manifest_file(version):
    return get_object_or_404(version.offline_files, role="manifest")


def geometry_links(*, version_ids, destination_ids):
    """Authorize by public IDs only. Never accept object keys or return private paths."""
    refs = []
    if version_ids:
        versions = visible_versions().select_related(None).select_related("route").only(
            "uuid", "geometry", "content_source_id", "route__uuid", "route__owner_id"
        ).in_bulk(version_ids, field_name="uuid")
        for uid in version_ids:
            if uid in versions and (ref := route_reference(versions[uid])):
                refs.append(("version_id", uid, ref))
    if destination_ids:
        places = Destination.objects.filter(status=Destination.Status.PUBLISHED).select_related(
            "active_boundary"
        ).only("uuid", "active_boundary__geometry").in_bulk(destination_ids, field_name="uuid")
        for uid in destination_ids:
            if uid in places and (ref := boundary_reference(places[uid].active_boundary)):
                refs.append(("destination_id", uid, ref))
    if not refs:
        return []

    signer = bucket_for_upload(settings.ALIYUN_OSS_BUCKET)
    expires_at = timezone.now() + timedelta(seconds=SIGNED_URL_SECONDS)
    items = []
    for field, uid, ref in refs:
        url = signer.sign_url(
            "GET", ref["key"], SIGNED_URL_SECONDS, slash_safe=True,
            params={"response-cache-control": "private, no-store"},
        )
        items.append({field: str(uid), "size": ref["size"], "sha256": ref["sha256"],
                      "url": url, "expires_at": expires_at})
    return items


def public_detail(version):
    """Attach only validated, immutable display descriptors to an authorized detail.

    Do not rewrite stored manifests, expose source identities or sign on a cache hit.
    """
    data = route_data(version, include_elevation=True, compact=True)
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
                and display.path.rsplit("/", 1)[0] == thumb.path.rsplit("/", 1)[0]):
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


SALT = "hiking.route.direct.v1"
CORE_FILES = {
    "track.geojson": ("track", "application/geo+json"),
    "waypoints.json": ("waypoints", "application/json"),
    "offline/manifest.json": ("manifest", "application/json"),
}


def _file_type(path):
    if path in CORE_FILES:
        return CORE_FILES[path]
    match = re.fullmatch(r"photos/([1-9][0-9]{0,2}|1000)/(display|thumb)\.jpg", path)
    if not match:
        raise APIError("INVALID_ROUTE_FILE", status_code=422)
    return ("photo" if match[2] == "display" else "thumbnail"), "image/jpeg"


def grants(user, values):
    from .models import Route
    route_id, version_id = values["route_id"], values["version_id"]
    if Route.objects.filter(uuid=route_id).exclude(owner=user).exists():
        raise APIError("ROUTE_NOT_FOUND", status_code=404)
    if RouteVersion.objects.filter(uuid=version_id).exists():
        raise APIError("REVISION_CONFLICT", status_code=409)
    signer = bucket_for_upload(settings.ALIYUN_OSS_BUCKET)
    items = []
    for row in values["files"]:
        path, uid, digest = row["path"], row["file_id"], row["sha256"]
        _, mime = _file_type(path)
        key = mobile_object_key(user.pk, route_id, version_id, uid, digest, path)
        url, headers = sign_put(signer, key, 900, mime, md5=row["content_md5"], size=row["size"])
        token = signing.dumps([user.pk, str(route_id), str(version_id), str(uid), path, digest, row["size"]],
                              salt=SALT)
        items.append({"file_id": str(uid), "url": url, "headers": headers, "token": token})
    return {"items": items}


def descriptors(user, values):
    """The token authorizes a file identity. It is not proof of its presence or content."""
    assets = {}
    ids = set()
    for token in values["files"]:
        try:
            owner, route, version, uid, path, digest, size = signing.loads(token, salt=SALT, max_age=7 * 86400)
        except (signing.BadSignature, ValueError, TypeError):
            raise APIError("INVALID_ROUTE_FILE_TOKEN", status_code=422) from None
        if (owner, route, version) != (user.pk, str(values["route_id"]), str(values["version_id"])):
            raise APIError("INVALID_FILE_CONTEXT", status_code=403)
        if uid in ids or path in assets:
            raise APIError("DUPLICATE_ROUTE_FILE", status_code=422)
        ids.add(uid)
        role, _ = _file_type(path)
        assets[path] = dict(uuid=UUID(uid), path=path, size=size, sha256=digest,
                            role=role, required=role != "photo", bucket=settings.ALIYUN_OSS_BUCKET,
                            final_key=mobile_object_key(owner, route, version, uid, digest, path))
    photos = [*values["photos"], *(photo for point in values["waypoints"] for photo in point["photos"])]
    if (not CORE_FILES.keys() <= assets.keys() or len(assets) != len(CORE_FILES) + 2 * len(photos)
            or len({photo["sort_order"] for photo in photos}) != len(photos)):
        raise APIError("INVALID_ROUTE_PACKAGE", status_code=422)
    for photo in photos:
        for field, name in (("file_id", "display"), ("thumbnail_file_id", "thumb")):
            path = f"photos/{photo['sort_order']}/{name}.jpg"
            if assets.get(path, {}).get("uuid") != photo[field]:
                raise APIError("INVALID_ROUTE_PHOTO", status_code=422)
    return list(assets.values())


def _validate_reference(asset, version):
    if (asset.version_id != version.pk or asset.size <= 0 or asset.bucket != settings.ALIYUN_OSS_BUCKET
            or not re.fullmatch("[0-9a-f]{64}", asset.sha256)):
        raise APIError("FILE_NOT_FOUND", status_code=404)
    try:
        role, _ = _file_type(asset.path)
    except APIError:
        raise APIError("FILE_NOT_FOUND", status_code=404) from None
    if asset.role != role:
        raise APIError("FILE_NOT_FOUND", status_code=404)
    route = version.route
    if route.owner_id and catalog_validation_key(asset.final_key) == mobile_object_key(
        route.owner_id, route.uuid, version.uuid, asset.uuid, asset.sha256, asset.path
    ):
        return
    # The operator's local KMZ importer creates deterministic UUIDs and a
    # separate immutable catalog namespace. Never accept private activity keys.
    if asset.uuid == uuid5(version.uuid, asset.path):
        prefix = f"hiking/{settings.HIKING_OSS_ENV}/routes/{route.uuid}/versions/{version.uuid}"
        if role not in ("photo", "thumbnail") and catalog_validation_key(asset.final_key) == f"{prefix}/{asset.sha256}/{asset.path}":
            return
        name = asset.path.rsplit("/", 1)[-1]
        if role in ("photo", "thumbnail") and re.fullmatch(
                re.escape(f"hiking/{settings.HIKING_OSS_ENV}/media/") + r"[0-9]+/[0-9a-fA-F-]{36}/v1/"
                + re.escape(f"{asset.sha256}/{name}"), catalog_validation_key(asset.final_key)):
            return
    raise APIError("FILE_NOT_FOUND", status_code=404)
