"""Hefei development catalog. Dry run by default, immutable private OSS objects."""

import hashlib
import io
import json
import re
import zipfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from uuid import NAMESPACE_URL, uuid5
from xml.etree import ElementTree as ET

import oss2
from django.conf import settings
from django.contrib.auth.models import User
from django.core.management.base import BaseCommand, CommandError
from django.db import transaction
from PIL import Image, ImageOps
from shapely.geometry import MultiLineString, mapping

from accounts.models import AccountProfile
from common.oss_acl import require_private_reuse
from hiking_routes.geometry import distance, normalize_geometry
from hiking_routes.models import (
    Destination,
    DestinationBoundary,
    Route,
    RouteVersion,
    RouteVersionFile,
)
from hiking_routes.management.catalog_package import (
    already_exists,
    worker_bucket,
    create_package,
    read_verified,
)
from hiking_routes.management.kmz_elevation import crop_track, published_elevation_profile
from hiking_routes.services import lock_catalog, route_data

ROOT = (
    Path(settings.BASE_DIR).parent.parent / "两步路导出/徒步线路导出/GDP前30城/19 合肥"
)
REGION = "CN-AH-HF"
PREFIX = "hiking/dev"
ACCOUNT = "hiking_explorer"
BOXES = {
    "大蜀山": (117.14, 31.82, 117.21, 31.88),
    "紫蓬山": (116.94, 31.66, 117.06, 31.76),
    "滨湖森林公园": (117.33, 31.67, 117.43, 31.77),
}


def put(key, data, mime):
    bucket = worker_bucket(settings.ALIYUN_OSS_BUCKET)
    digest = hashlib.sha256(data).hexdigest()
    created = False
    try:
        if not bucket.object_exists(key):
            bucket.put_object(
                key,
                data,
                headers={
                    "Content-Type": mime,
                    "x-oss-object-acl": "private",
                    "x-oss-forbid-overwrite": "true",
                },
            )
            created = True
    except oss2.exceptions.OssError as exc:
        if not already_exists(exc):
            raise
    if not created:
        require_private_reuse(bucket, key)
        # Existing, multipart and copied objects may have opaque provider ETags.
        read_verified(bucket, key, len(data), digest)
    return {
        "bucket": settings.ALIYUN_OSS_BUCKET,
        "final_key": key,
        "size": len(data),
        "sha256": digest,
    }


def parse(path):
    raw = path.read_bytes()
    sha = hashlib.sha256(raw).hexdigest()
    with zipfile.ZipFile(io.BytesIO(raw)) as z:
        if sum(i.file_size for i in z.infolist()) > 500_000_000 or len(
            z.namelist()
        ) != len(set(z.namelist())):
            raise CommandError("Unexpected archive size or duplicate members")
        xml = z.read("doc.kml")
        if b"<!DOCTYPE" in xml.upper() or z.testzip():
            raise CommandError("Invalid KMZ")
        root = ET.fromstring(xml)
        tracks = []
        for i, track in enumerate(root.findall(".//{*}Track")):
            coords = [
                tuple(map(float, n.text.split())) for n in track.findall("{*}coord")
            ]
            if len(coords) < 2 or len(coords) != len(track.findall("{*}when")):
                raise CommandError("Unexpected track or timestamp count")
            tracks.append((str(i), coords))
        parts = crop_track(tracks, 0, 0)
        lines = [part["points"] for part in parts]
        left, bottom, right, top = BOXES[path.parent.name]
        if not lines or any(
            not (left < x < right and bottom < y < top)
            for line in lines
            for x, y in line
        ):
            raise CommandError("Outside Hefei place bounds")
        points, images = [], {}
        for pm in root.findall(".//{*}Placemark"):
            value = pm.findtext("{*}Point/{*}coordinates")
            if not value:
                continue
            x, y = map(float, value.strip().split(",")[:2])
            if not (left < x < right and bottom < y < top):
                raise CommandError("Waypoint out of bounds")
            uid = str(uuid5(NAMESPACE_URL, sha + "/point/" + str(len(points))))
            points.append(
                {
                    "id": uid,
                    "name": (pm.findtext("{*}name") or "标注点")[:160],
                    "description": "",
                    "lon": x,
                    "lat": y,
                    "category": "note",
                    "geometry_kind": "point",
                }
            )
            for src in re.findall(
                r'src=["\x27]([^"\x27]+)', pm.findtext("{*}description") or ""
            ):
                if src in z.namelist():
                    images[src] = uid
        for n in z.namelist():
            if n.lower().endswith((".png", ".jpg", ".jpeg")):
                images.setdefault(n, None)
    return sha, parts, points, images


def source(path, sha):
    return put(
        f"{PREFIX}/imports/2bulu/{REGION}/{sha}/source.kmz",
        path.read_bytes(),
        "application/vnd.google-earth.kmz",
    )


class Command(BaseCommand):
    help = "Import the 8 Hefei KMZs into hiking_local. Default: validate only."

    def add_arguments(self, parser):
        parser.add_argument("--verify", action="store_true")
        parser.add_argument("--archive", action="store_true")
        parser.add_argument("--publish", action="store_true")

    def handle(self, *args, **opts):
        db = settings.DATABASES["default"]
        if (
            db["NAME"] != "hiking_local"
            or db["HOST"] not in ("127.0.0.1", "localhost")
            or settings.HIKING_OSS_ENV != "dev"
            or settings.ALIYUN_OSS_BUCKET != "zhaodkdream"
        ):
            raise CommandError("Development environment only")
        batch = {}
        for path in sorted(ROOT.glob("*/*.kmz")):
            sha, parts, points, images = parse(path)
            batch[path] = (sha, parts, points, images)
            print(
                path.stem,
                len(parts),
                len(points),
                len(images),
                sum(bool(v) for v in images.values()),
                flush=True,
            )
        if len(batch) != 8 or len({v[0] for v in batch.values()}) != 8:
            raise CommandError("Expected 8 unique KMZs")
        if opts["archive"] or opts["publish"]:
            for path, (sha, *_) in batch.items():
                source(path, sha)
                print("verified source", path.name, flush=True)
        if opts["publish"]:
            publish(batch)
        if opts["verify"]:
            verify(batch)


def photo(path, owner_id, vid, item):
    name, point = item
    media = uuid5(vid, name)
    with zipfile.ZipFile(path) as z, Image.open(io.BytesIO(z.read(name))) as im:
        if im.width * im.height > 50_000_000:
            raise CommandError("Image too large")
        rgb = ImageOps.exif_transpose(im).convert("RGB")
    rgb.info.clear()
    variants = []
    for filename, edge in [("display.jpg", 1600), ("thumb.jpg", 320)]:
        rgb.thumbnail((edge, edge), Image.Resampling.LANCZOS)
        output = io.BytesIO()
        rgb.save(output, format="JPEG", quality=85)
        data = output.getvalue()
        sha = hashlib.sha256(data).hexdigest()
        variants.append(
            put(
                f"{PREFIX}/media/{owner_id}/{media}/v1/{sha}/{filename}",
                data,
                "image/jpeg",
            )
        )
    return point, *variants


def prepare(batch):
    with transaction.atomic():
        lock_catalog()
        owner, created = User.objects.get_or_create(
            username=ACCOUNT, defaults={"is_active": False, "first_name": "山野探索家"}
        )
        if created:
            owner.set_unusable_password()
            owner.save(update_fields=["password"])
        if (
            owner.is_active
            or owner.has_usable_password()
            or owner.is_staff
            or owner.is_superuser
            or owner.first_name != "山野探索家"
        ):
            raise CommandError("Account collision")
        AccountProfile.objects.get_or_create(user=owner)
        places = {}
        for name in BOXES:
            key = "hf-kmz-" + name
            dst = Destination.objects.filter(name=name, region_code=REGION).first()
            if dst:
                if (
                    dst.seed_key != key
                    or not dst.active_boundary_id
                    or dst.status != "published"
                ):
                    raise CommandError("Destination collision: " + name)
            else:
                lines = [
                    part["points"]
                    for path, (_, parts, *_) in batch.items()
                    if path.parent.name == name
                    for part in parts
                ]
                area = MultiLineString(lines).buffer(0.001).simplify(0.0001)
                geom = normalize_geometry(json.loads(json.dumps(mapping(area))))
                dst = Destination.objects.create(
                    name=name,
                    region_code=REGION,
                    created_by=owner,
                    center_lon=area.centroid.x,
                    center_lat=area.centroid.y,
                    seed_key=key,
                    summary="合肥徒步线路开发样本，近似线路覆盖区，非景区官方边界。",
                )
                boundary = DestinationBoundary.objects.create(
                    destination=dst,
                    revision=1,
                    geometry=geom,
                    operator=owner,
                    quality="approximate",
                    reason="开发用轨迹缓冲区，非行政或景区边界",
                    source_ref="hefei-kmz-dev",
                )
                dst.active_boundary = boundary
                dst.revision = 1
                dst.status = "published"
                dst.save()
            places[name] = dst
        return owner, places


def publish(batch):
    from hiking_routes.geometry import Track

    owner, places = prepare(batch)
    print("account", owner.pk, flush=True)
    for path, (sha, parts, points, images) in batch.items():
        key = "hf-kmz-" + sha
        dst = places[path.parent.name]
        existing = Route.objects.filter(seed_key=key).first()
        if existing:
            if (
                existing.owner_id != owner.pk
                or existing.destination_id != dst.pk
                or not existing.published_version_id
            ):
                raise CommandError("Route collision")
            print("skip", path.name, flush=True)
            continue
        rid = uuid5(NAMESPACE_URL, "hefei-dev/" + key)
        vid = uuid5(rid, "version/1")
        lines = [part["points"] for part in parts]
        meters = round(Track(lines).total_m)
        loop = distance(lines[0][0], lines[-1][-1]) <= 250
        with ThreadPoolExecutor(max_workers=4) as pool:
            photos = list(
                pool.map(
                    lambda item, path=path, vid=vid: photo(path, owner.pk, vid, item),
                    images.items(),
                )
            )
        route = Route(uuid=rid, owner=owner, destination=dst, seed_key=key)
        version = RouteVersion(
            uuid=vid,
            version_no=1,
            route=route,
            title=path.stem[:120],
            description="两步路导入 · 开发样本。难度按里程粗分，未实地核验。",
            difficulty=(
                "easy" if meters < 6000 else "moderate" if meters < 15000 else "hard"
            ),
            route_type="loop" if loop else "point_to_point",
            distance_m=meters,
            geometry={"type": "MultiLineString", "coordinates": lines},
            elevation_profile=published_elevation_profile(parts),
            primary_destination=dst,
            assignment_boundary=dst.active_boundary,
            assignment_confirmed_by=owner,
            assignment_confirmed_at=owner.date_joined,
            assignment_note=f"{PREFIX}/imports/2bulu/{REGION}/{sha}/source.kmz",
        )
        assets, waypoints, gallery = create_package(
            route_data(version, include_elevation=True), vid, rid, 1, points, photos
        )
        with transaction.atomic():
            lock_catalog()
            route.save(force_insert=True)
            version.route = route
            version.public_waypoints = waypoints
            version.public_photos = gallery
            version.save(force_insert=True)
            RouteVersionFile.objects.bulk_create(
                [RouteVersionFile(version=version, **a) for a in assets]
            )
            route.status = "published"
            route.published_version = version
            route.save(update_fields=["status", "published_version", "updated_at"])
        print("published", path.name, meters, len(assets), flush=True)


def verify(batch):
    from hiking_routes.publication_files import visible_versions

    bucket = worker_bucket(settings.ALIYUN_OSS_BUCKET)
    for path, (sha, parts, points, images) in batch.items():
        v = visible_versions().get(
            route__seed_key="hf-kmz-" + sha,
            route__owner__username=ACCOUNT,
            version_no=1,
        )
        assets = list(v.offline_files.all())
        manifest = next(a for a in assets if a.role == "manifest")
        doc = json.loads(
            read_verified(bucket, manifest.final_key, manifest.size, manifest.sha256)
        )
        files = {i["file_id"]: i["sha256"] for i in doc["files"]}
        refs = [
            item for point in v.public_waypoints for item in point["photos"]
        ] + v.public_photos
        if (
            doc["route"]["id"] != str(v.route.uuid)
            or v.primary_destination.name != path.parent.name
            or len(v.geometry["coordinates"]) != len(parts)
            or len(v.public_waypoints) != len(points)
            or len(refs) != len(images)
            or len(assets) != 3 + 2 * len(images)
            or files != {str(a.uuid): a.sha256 for a in assets if a.role != "manifest"}
            or any(
                item[k] not in files
                for item in refs
                for k in ["file_id", "thumbnail_file_id"]
            )
        ):
            raise CommandError("Catalog mismatch " + path.name)
        for a in assets:
            if a.role in ("track", "waypoints"):
                read_verified(bucket, a.final_key, a.size, a.sha256)
        print("verified package", path.name, len(assets), flush=True)
