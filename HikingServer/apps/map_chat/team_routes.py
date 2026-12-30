"""One team override, independent of the plan and the public catalog."""
import base64
from io import BytesIO
from uuid import uuid4

from PIL import Image

from django.conf import settings

from hiking_routes.geo_store import repair_route_validity
from hiking_routes.geometry import coordinate, line_distance
from hiking_routes.models import RouteVersion
from hiking_routes.services import published_routes
from push_core.sources import trail as notify_trail

from .core import fail
from .models import TeamRecommendation


def catalog():
    return RouteVersion.objects.filter(
        pk__in=published_routes().order_by().values("published_version_id"),
        coverage__in=("complete", "partial"), distance_m__gt=0, demo=False,
    )


def available_routes():
    return catalog().filter(geometry__valid_route=True).only("uuid", "title", "route_id", "primary_destination_id")


def resolve(**lookup):
    if not any(lookup.values()):
        return None
    route = available_routes().filter(**lookup).first()
    if route:
        return route
    legacy = catalog().filter(**lookup, geometry__valid_route__isnull=True).first()
    if legacy and repair_route_validity(legacy):
        return available_routes().filter(**lookup).first()
    return None


def recommendation(plan):
    return TeamRecommendation.objects.defer("snapshot").filter(plan=plan).first()


def public_id(plan, choice):
    return choice.version_id if choice else plan.route_version_id


def public_version(plan):
    return resolve(pk=public_id(plan, recommendation(plan)))


def clean_photo(encoded):
    try:
        raw = base64.b64decode(encoded, validate=True)
        with Image.open(BytesIO(raw), formats=["JPEG"]) as image:
            if max(image.size) > 512:
                fail("INVALID_TEAM_PHOTO", 422)
            output = BytesIO()
            pixels = image.convert("RGB")
            pixels.info.clear()
            pixels.save(output, "JPEG", quality=85)
            return base64.b64encode(output.getvalue()).decode("ascii")
    except (OSError, ValueError, Image.DecompressionBombError):
        fail("INVALID_TEAM_PHOTO", 422)


def private_snapshot(source):
    # Whitelist navigation data. Never copy source IDs, timestamps, media URLs or file metadata.
    title = source["title"].strip()
    lines = source["geometry"]["coordinates"]
    if not title or sum(map(len, lines)) > 30000:
        fail("INVALID_TEAM_TRACK", 422)
    length = sum(line_distance([coordinate(point) for point in line]) for line in lines)
    if length <= 0:
        fail("INVALID_TEAM_TRACK", 422)
    points = []
    for point in source.get("waypoints", []):
        lon, lat = coordinate([point["lon"], point["lat"]])
        points.append(dict(id=str(uuid4()), name=point["name"], lon=lon, lat=lat, category="other", photos=[]))
    key = uuid4()
    data = dict(id=str(key), version_id=str(key), version_no=1, title=title, difficulty="",
                distance_m=length, coverage="complete" if len(lines) == 1 else "partial",
                geometry=dict(type="MultiLineString", coordinates=lines), waypoints=points, team_only=True)
    if source.get("team_photos"):
        if not settings.IM_IMAGES:
            fail("IMAGES_DISABLED", 403)
        data["team_photos"] = [clean_photo(photo) for photo in source["team_photos"]]
    if "ascent_m" in source:
        data["ascent_m"] = source["ascent_m"]
    return key, data


def change_route(plan, user, rows, body):
    action = body["action"]
    if not settings.IM_TRAIL_ROUTES and action != "clear":
        fail("TEAM_ROUTES_DISABLED", 409)
    if body.get("route_revision") != plan.route_revision:
        fail("ROUTE_CHANGED", 409)
    choice = recommendation(plan)
    old_id = public_id(plan, choice)
    if action == "adopt":
        if not (choice and choice.private_id) and not resolve(pk=old_id):
            fail("ROUTE_UNAVAILABLE", 409)
        key = str(rows.get(user=user).public_uuid)
        if key not in plan.adopted:
            plan.adopted.append(key)
        return
    route = private_id = payload = None
    if action == "publish":
        if ("private_route" in body) == ("route_version_id" in body):
            fail("INVALID_ARGUMENT")
        if "private_route" in body:
            private_id, payload = private_snapshot(body["private_route"])
        else:
            route = resolve(uuid=body["route_version_id"])
            if not route:
                if catalog().filter(uuid=body["route_version_id"]).exists():
                    fail("INVALID_TEAM_TRACK", 409)
                fail("ROUTE_UNAVAILABLE", 409)
    if not private_id and not (choice and choice.private_id) and old_id == (route.pk if route else None):
        return
    TeamRecommendation.objects.update_or_create(plan=plan, defaults=dict(
        version=route, private_id=private_id, title=payload["title"] if payload else "", snapshot=payload))
    plan.route_revision += 1
    plan.adopted = []
    notify_trail(plan, "route_changed", rows.exclude(user=user).values_list("user_id", flat=True))


def owned_track(user, version_id):
    """A withdrawn route may only be opened by its owner, never via public geometry grants."""
    from django.db.models import F, Q
    from hiking_routes.geo_store import load, route_reference

    route = RouteVersion.objects.filter(
        Q(source_activity__isnull=True) | Q(source_activity__owner=user, source_activity__deleted_at=None),
        uuid=version_id, route__owner=user, route__published_version_id=F("pk"), route__status="withdrawn",
        route__withdrawal_requires_operator=False, demo=False,
    ).select_related("route").first()
    if not route or not settings.IM_TRAIL_ROUTES:
        fail("ROUTE_UNAVAILABLE", 404)
    ref = route_reference(route)
    if not ref or ref["size"] > 2 * 1024 * 1024:
        fail("INVALID_TEAM_TRACK", 422)
    geometry = load(ref)
    if geometry.get("type") != "MultiLineString":
        fail("INVALID_TEAM_TRACK", 422)
    points = [dict(name=p["name"], lat=p["lat"], lon=p["lon"]) for p in route.public_waypoints if p.get("name")]
    _, data = private_snapshot(dict(title=route.title, geometry=geometry, waypoints=points))
    if route.ascent_m is not None:
        data["ascent_m"] = route.ascent_m
    return data
