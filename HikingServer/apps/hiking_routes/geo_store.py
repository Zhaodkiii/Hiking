"""Immutable GeoJSON objects. Mobile publications store bounded public traces inline."""
import hashlib
import json
import re
from uuid import UUID

import oss2
from django.conf import settings
from django.core.cache import cache, caches
from django.db import models
from django.db.models.query_utils import DeferredAttribute

from common.exceptions import APIError
from common.oss_acl import require_private_reuse
from .catalog_sampling import profile

from .geometry import distance


def _bucket():
    from common.oss_direct import worker_bucket
    return worker_bucket(settings.ALIYUN_OSS_BUCKET)


def route_profile(version):
    geometry = version.__dict__["geometry"]
    if _valid_ref(geometry, "route"):
        return geometry["profile"]
    # The index only needs the mobile preview, never the full upload.
    samples = geometry["coordinates"]
    xs, ys = zip(*(point for segment in samples for point in segment))
    return {"samples": samples, "bounds": [min(xs), min(ys), max(xs), max(ys)],
            "start": samples[0][0], "end": samples[-1][-1]}


def mobile_object_key(owner_id, route_id, version_id, file_id, digest, path):
    return (f"hiking/{settings.HIKING_OSS_ENV}/mobile-routes/{owner_id}/"
            f"{route_id}/{version_id}/{file_id}/{digest}/{path}")


def catalog_validation_key(key):
    """Normalize a stored key for validation only. Never rewrite the signed key."""
    if (isinstance(key, str) and getattr(settings, "HIKING_READ_SHARED_CATALOG", False)
            and settings.HIKING_OSS_ENV == "prod" and key.startswith("hiking/dev/")):
        return "hiking/prod/" + key[len("hiking/dev/"):]
    return key


def _valid_mobile_track(version, track):
    if (not isinstance(track, dict) or track.get("bucket") != settings.ALIYUN_OSS_BUCKET
            or type(track.get("size")) is not int or track["size"] <= 0
            or not isinstance(track.get("sha256"), str) or not re.fullmatch("[a-f0-9]{64}", track["sha256"])):
        return False
    # Reassignment creates a new version referencing the original upload.
    try:
        _, source, file_id, _, _ = str(track.get("key", "")).rsplit("/", 4)
        source, file_id = UUID(source), UUID(file_id)
    except ValueError:
        return False
    if not version.content_source_id and source != version.uuid:
        return False
    route = version.route
    return bool(route.owner_id) and catalog_validation_key(track["key"]) == mobile_object_key(
        route.owner_id, route.uuid, source, file_id, track["sha256"], "track.geojson"
    )


def route_reference(version):
    """Never use the resolving descriptor when issuing a direct-read grant."""
    ref = version.__dict__["geometry"]
    if isinstance(ref, PublicTrace):
        if ref.track is None:
            return None
        if not _valid_mobile_track(version, ref.track):
            raise APIError("GEO_OBJECT_UNAVAILABLE", status_code=503)
        return ref.track
    if (not _valid_ref(ref, "route") or type(ref.get("size")) is not int
            or ref["size"] <= 0 or not ref.get("profile", {}).get("samples")):
        raise APIError("GEO_OBJECT_UNAVAILABLE", status_code=503)
    return ref


def preview_geometry(version):
    stored = version.__dict__["geometry"]
    if not _valid_ref(stored, "route"):
        return stored
    return {"type": "MultiLineString", "coordinates": stored["profile"].get("samples", [])}


def boundary_reference(boundary):
    if not boundary:
        return None
    ref = boundary.__dict__["geometry"]
    if ref is None:
        return None
    if not _valid_ref(ref, "boundary") or type(ref.get("size")) is not int or ref["size"] <= 0:
        raise APIError("GEO_OBJECT_UNAVAILABLE", status_code=503)
    return ref


def boundary_object(boundary):
    ref = boundary_reference(boundary)
    if not ref:
        return None
    bounds = [boundary.min_lon, boundary.min_lat, boundary.max_lon, boundary.max_lat]
    return {"size": ref["size"], "sha256": ref["sha256"], "bounds": None if None in bounds else bounds}


def _key(kind, digest):
    return f"hiking/{settings.HIKING_OSS_ENV}/geodata/{kind}/{digest}.geojson"


def _valid_ref(value, kind):
    return (isinstance(value, dict) and value.get("_geo") == 1
            and re.fullmatch("[a-f0-9]{64}", str(value.get("sha256", "")))
            and catalog_validation_key(value.get("key")) == _key(kind, value["sha256"]))


def _cache_key(ref):
    return "hiking:geo:" + ref["key"]


def _remember(ref, raw):
    cache.set(_cache_key(ref), raw, 3600)
    if "/boundary/" in ref["key"]:
        try:
            caches["map_chat"].set(_cache_key(ref), raw, 86400)
        except Exception:
            pass  # Redis is only an optional second level.


def _fetch(ref):
    if getattr(settings, "HIKING_TEST_GEO_STORE", None) is not None:
        return settings.HIKING_TEST_GEO_STORE[ref["key"]]
    result = _bucket().get_object(ref["key"])
    try:
        return result.read(ref["size"] + 1)
    finally:
        result.close()


def load(ref):
    try:
        raw = cache.get(_cache_key(ref))
        if raw is None and "/boundary/" in ref["key"]:
            try:
                raw = caches["map_chat"].get(_cache_key(ref))
            except Exception:
                raw = None
        if raw is None or hashlib.sha256(raw).hexdigest() != ref["sha256"]:
            raw = _fetch(ref)
            if len(raw) != ref["size"] or hashlib.sha256(raw).hexdigest() != ref["sha256"]:
                raise ValueError("GeoJSON checksum mismatch")
            _remember(ref, raw)
        else:
            cache.set(_cache_key(ref), raw, 3600)
        return json.loads(raw)
    except (oss2.exceptions.OssError, ValueError, KeyError) as exc:
        raise APIError("GEO_OBJECT_UNAVAILABLE", status_code=503) from exc


def _valid_route(geometry):
    # A loop can have identical start and end. Check for movement within each segment.
    return geometry.get("type") == "MultiLineString" and any(
        any(point[:2] != segment[0][:2] for point in segment[1:]) for segment in geometry["coordinates"]
    )


def store(kind, geometry):
    raw = json.dumps(geometry, sort_keys=True, separators=(",", ":"), allow_nan=False).encode()
    digest = hashlib.sha256(raw).hexdigest()
    ref = {"_geo": 1, "key": _key(kind, digest), "sha256": digest, "size": len(raw)}
    if kind == "route":
        segments = geometry["coordinates"]
        ref["profile"] = profile(segments, distance)
        ref["valid_route"] = _valid_route(geometry)
    if cache.get(_cache_key(ref)) == raw:
        if getattr(settings, "HIKING_TEST_GEO_STORE", None) is None:
            require_private_reuse(_bucket(), ref["key"])
        return ref
    if getattr(settings, "HIKING_TEST_GEO_STORE", None) is not None:
        settings.HIKING_TEST_GEO_STORE[ref["key"]] = raw
    else:
        bucket = _bucket()
        try:
            bucket.put_object(
                ref["key"], raw, headers={"Content-Type": "application/geo+json",
                                          "x-oss-object-acl": "private", "x-oss-forbid-overwrite": "true"})
        except oss2.exceptions.OssError as exc:
            if exc.status != 409 or exc.code not in ("FileAlreadyExists", "ObjectAlreadyExists"):
                raise APIError("GEO_OBJECT_UNAVAILABLE", status_code=503) from exc
            require_private_reuse(bucket, ref["key"])
            # Successful conditional PUTs are already CRC-checked by the OSS SDK.
            # Only collisions require proving existing contents and private ACL.
            try:
                verified = _fetch(ref)
            except oss2.exceptions.OssError as exc:
                raise APIError("GEO_OBJECT_UNAVAILABLE", status_code=503) from exc
            if verified != raw:
                raise APIError("GEO_OBJECT_UNAVAILABLE", status_code=503)
    _remember(ref, raw)
    return ref


class GeoAttribute(DeferredAttribute):
    """Resolve only on geometry access, never when merely selecting the model."""
    def __set__(self, instance, value):
        instance.__dict__.pop("_resolved_" + self.field.attname, None)
        instance.__dict__[self.field.attname] = value

    def __get__(self, instance, cls=None):
        value = super().__get__(instance, cls)
        if instance is None or not isinstance(value, dict):
            return value
        geometry = value.get("geometry") if self.field.nested else value
        if _valid_ref(geometry, self.field.kind):
            name = "_resolved_" + self.field.attname
            if name not in instance.__dict__:
                result = load(geometry)
                instance.__dict__[name] = {**value, "geometry": result} if self.field.nested else result
            return instance.__dict__[name]
        return value


class PublicTrace(dict):
    """Only preview coordinates serialize as GeoJSON. The track is DB metadata."""

    def __init__(self, coordinates, *, track):
        super().__init__(type="MultiLineString", coordinates=coordinates)
        self.track = track


class GeoJSONField(models.JSONField):
    descriptor_class = GeoAttribute

    def __init__(self, *args, kind, nested=False, **kwargs):
        self.kind = kind
        self.nested = nested
        super().__init__(*args, **kwargs)

    def deconstruct(self):
        name, path, args, kwargs = super().deconstruct()
        kwargs.update(kind=self.kind, nested=self.nested)
        return name, path, args, kwargs

    def from_db_value(self, value, expression, connection):
        result = super().from_db_value(value, expression, connection)
        if result is not None and getattr(expression, "target", None) is self:
            geo = result.get("geometry") if self.nested else result
            if self.kind == "route" and isinstance(geo, dict) and geo.get("type") == "MultiLineString":
                return PublicTrace(geo["coordinates"], track=geo.get("_track"))
            if geo is not None and not _valid_ref(geo, self.kind):
                raise APIError("INVALID_GEO_REFERENCE", status_code=503)
        return result

    def get_db_prep_save(self, value, connection):
        if isinstance(value, dict):
            geometry = value.get("geometry") if self.nested else value
            if geometry is not None:
                if not isinstance(geometry, dict) or "coordinates" not in geometry:
                    raise ValueError("Expected GeoJSON geometry")
                if self.kind == "route" and isinstance(geometry, PublicTrace):
                    value = {**geometry, "_track": geometry.track,
                             "valid_route": bool(geometry.track) and _valid_route(geometry)}
                else:
                    ref = store(self.kind, geometry)
                    value = {**value, "geometry": ref} if self.nested else ref
        return super().get_db_prep_save(value, connection)


def repair_route_validity(version):
    """Verify a legacy geometry once. Never overwrite a newer reference or a known false."""
    from django.db.models import F, Func, JSONField, Value
    from .models import RouteVersion

    raw = version.__dict__["geometry"]
    valid = (not isinstance(raw, PublicTrace) or route_reference(version) is not None) and _valid_route(version.geometry)
    # JSON_EXTRACT returns an integer on SQLite. JSON() keeps the literal boolean there.
    from django.db import connection
    literal = Value(json.dumps(valid))
    flag = (Func(literal, function="JSON", output_field=JSONField()) if connection.vendor == "sqlite"
            else Func(literal, Value("$"), function="JSON_EXTRACT", output_field=JSONField()))
    rows = RouteVersion.objects.filter(pk=version.pk, geometry__valid_route__isnull=True)
    if isinstance(raw, PublicTrace):
        rows = rows.filter(geometry__type="MultiLineString")
    else:
        rows = rows.filter(geometry__sha256=raw["sha256"])
    rows.update(geometry=Func(F("geometry"), Value("$.valid_route"), flag, function="JSON_SET",
                              output_field=JSONField()))
    return valid
