"""Public map windows. Only indexed route starts and place centers enter the grid."""

from collections import defaultdict
from math import floor, log2
from random import Random
from uuid import UUID

from django.core.cache.backends.locmem import LocMemCache
from django.db.models import Avg, Count, F, FloatField, Value, Window
from django.db.models.functions import Coalesce, Floor, RowNumber
from django.utils.timezone import now
from rest_framework import serializers

from common.response import success_response

from . import services as s
from .models import CatalogStreamPartition
from .views import PublicJSONView, page, validated

# Bounded, process-local and anonymous. Never store route rows or arbitrary viewports.
_overviews = LocMemCache("hiking-world-v1", {"MAX_ENTRIES": 32})


def overview_key(f):
    if f["region"] or (f["west"], f["east"], f["south"], f["north"]) != (
        -180000,
        180000,
        -90000,
        90000,
    ):
        return None
    heads = list(
        CatalogStreamPartition.objects.order_by("id").values_list("id", "head")
    )
    return s.fingerprint([heads, f["distance"], f["layer"]])


class WindowInput(serializers.Serializer):
    west = serializers.IntegerField(min_value=-180000, max_value=180000)
    east = serializers.IntegerField(min_value=-180000, max_value=180000)
    south = serializers.IntegerField(min_value=-90000, max_value=90000)
    north = serializers.IntegerField(min_value=-90000, max_value=90000)
    region = serializers.CharField(max_length=40, default="", allow_blank=True)
    cursor = serializers.CharField(max_length=1024, required=False)
    distance = serializers.ChoiceField(
        choices=["all", "short", "medium", "long"], default="all"
    )
    layer = serializers.ChoiceField(
        choices=["mixed", "places", "routes"], default="mixed"
    )
    markers = serializers.ChoiceField(choices=["direct"], required=False)
    overview = serializers.BooleanField(default=False)

    def validate(self, data):
        if data["west"] >= data["east"] or data["south"] >= data["north"]:
            raise serializers.ValidationError("Invalid map bounds")
        return data


def grid(query, step):
    # Keep rounding keys in the database, including for negative coordinates.
    return (
        query.order_by()
        .values(gx=Floor(F("mx") / Value(step)), gy=Floor(F("my") / Value(step)))
        .annotate(n=Count("pk"), x=Avg("mx"), y=Avg("my"))
        .order_by("gx", "gy")
    )


def place_markers(places, west, south, east, north):
    """Distribute real, tappable destinations across the viewport independently of list paging."""
    # Keep the best locations in each cell, never synthetic centroids. The
    # client resolves final label collisions using the actual screen scale.
    # Anchor cells to the world, so a small pan does not reshuffle the sample.
    def cell_size(span, divisions):
        return min(3.0, 2.0 ** floor(log2(span / divisions)))

    ranked = places.annotate(
        cell_rank=Window(
            expression=RowNumber(),
            partition_by=[
                Floor(F("center_lon") / cell_size(east - west, 10)),
                Floor(F("center_lat") / cell_size(north - south, 16)),
            ],
            order_by=[F("published_count").desc(), F("id").asc()],
        )
    ).filter(cell_rank__lte=3).order_by("cell_rank", "-published_count", "id")
    rows = ranked.values(
        "uuid", "name", "region_code", "center_lon", "center_lat",
        "status", "revision", published_route_count=F("published_count"),
    )[:300]
    for row in rows:
        row["id"] = str(row.pop("uuid"))
        row["aliases"] = []
    return list(rows)


PHOTO_LIMIT = 9


def route_photos(version, album, waypoints, day):
    # Stable for the day so revalidation and pagination don't reshuffle visible cards.
    photos = []
    originals, thumbnails = set(), set()
    for group in [album, *(w.get("photos") for w in waypoints or [] if isinstance(w, dict))]:
        for photo in group or []:
            if not isinstance(photo, dict):
                continue
            try:
                original = str(UUID(str(photo.get("file_id"))))
                thumbnail = str(UUID(str(photo.get("thumbnail_file_id"))))
            except ValueError:
                continue
            if original in originals or thumbnail in thumbnails:
                continue
            originals.add(original)
            thumbnails.add(thumbnail)
            photos.append({"file_id": original, "thumbnail_file_id": thumbnail})
    return Random(f"{version}:{day}").sample(photos, min(PHOTO_LIMIT, len(photos)))


def destination_gallery(items, destination_id):
    """Sample across published albums and waypoints without returning waypoint payloads."""
    today = now().date()
    owners = {item["version_id"]: item for item in items}
    for item in items:
        item["photos"] = []
    sources = s.published_routes().filter(published_version__uuid__in=owners.keys()).values_list(
        "published_version__uuid", "published_version__public_photos", "published_version__public_waypoints"
    ).order_by("pk")
    candidates = []
    for version, album, points in sources.iterator(chunk_size=10):
        for photo in route_photos(version, album, points, today):
            candidates.append((str(version), photo))
    Random(f"{destination_id}:{today}").shuffle(candidates)
    files, thumbs = set(), set()
    for version, photo in candidates:
        if photo["file_id"] in files or photo["thumbnail_file_id"] in thumbs:
            continue
        owners[version]["photos"].append(photo)
        files.add(photo["file_id"])
        thumbs.add(photo["thumbnail_file_id"])
        if len(files) == PHOTO_LIMIT:
            break


def place_photos(place):
    guide = place.guide or {}
    urls = [*(guide.get("photos") or []),
            *(point.get("photo_url") for point in guide.get("sights") or [])]
    return list(dict.fromkeys(url for url in urls if isinstance(url, str)
                              and url.lower().startswith("https://")))[:PHOTO_LIMIT]


def home_galleries(rows, places, *, supplement=True):
    """Supplement incomplete pages without adding off-window routes to search results."""
    day = now().date()
    items = []
    seen = defaultdict(set)
    counts = defaultdict(int)
    for row in rows:
        version = row.published_version
        item = s.route_data(version, compact=True, summary=True)
        item["photos"] = route_photos(version.uuid, version.public_photos, version.public_waypoints, day)
        items.append(item)
        counts[row.destination_id] += 1
        seen[row.destination_id].update(p["file_id"] for p in item["photos"])

    own = {p.pk: place_photos(p) for p in places}
    missing = {p.pk for p in places if p.published_count > counts[p.pk]
               and (not counts[p.pk] or len(own[p.pk]) + len(seen[p.pk]) < PHOTO_LIMIT)}
    previews = defaultdict(list)
    if supplement and missing:
        # One batched read for other published versions, then only fetch geometry
        # for routes contributing to a card. No per-card queries or media URLs.
        others = s.published_routes().filter(destination_id__in=missing).exclude(
            pk__in=[r.pk for r in rows]
        ).values_list("destination_id", "pk", "published_version__uuid",
                      "published_version__public_photos", "published_version__public_waypoints")
        selected = {}
        for place, pk, version, album, points in others.iterator(chunk_size=50):
            remaining = PHOTO_LIMIT - len(own[place]) - len(seen[place])
            if remaining <= 0 and counts[place]:
                continue
            photos = [p for p in route_photos(version, album, points, day)
                      if p["file_id"] not in seen[place]][:remaining]
            if photos or (not counts[place] and own[place]):
                selected[pk] = (version, photos)
                seen[place].update(p["file_id"] for p in photos)
                counts[place] += 1
        for row in s.summary_routes().filter(pk__in=selected):
            version, photos = selected[row.pk]
            if row.published_version.uuid == version:
                item = s.route_data(row.published_version, compact=True, summary=True)
                item["photos"] = photos
                previews[row.destination_id].append(item)
    return items, own, previews


class MapWindow(PublicJSONView):
    cache_projection = "routes"

    def get(self, request):
        f = validated(WindowInput, request.query_params)
        west, east, south, north = [
            f[k] / 1000 for k in ("west", "east", "south", "north")
        ]
        span = max(east - west, north - south)
        bounds = {"mx__gte": west, "mx__lte": east, "my__gte": south, "my__lte": north}
        coords = {
            "mx": Coalesce(
                "published_version__trackindex__start_lon",
                "destination__center_lon",
                output_field=FloatField(),
            ),
            "my": Coalesce(
                "published_version__trackindex__start_lat",
                "destination__center_lat",
                output_field=FloatField(),
            ),
        }
        routes = s.published_routes().annotate(**coords).filter(**bounds)
        places = (
            s.destination_query()
            .filter(status="published")
            .annotate(mx=F("center_lon"), my=F("center_lat"))
            .filter(**bounds)
        )
        if f["region"]:
            routes = routes.filter(destination__region_code=f["region"])
            places = places.filter(region_code=f["region"])
        if f["distance"] != "all":
            if f["distance"] == "short":
                routes = routes.filter(published_version__distance_m__lte=5000)
            elif f["distance"] == "medium":
                routes = routes.filter(
                    published_version__distance_m__gt=5000,
                    published_version__distance_m__lte=10000,
                )
            else:
                routes = routes.filter(published_version__distance_m__gt=10000)
            places = places.filter(pk__in=routes.order_by().values("destination_id"))
        direct = f.get("markers") == "direct"
        if not direct and (f["overview"] or span > 3):
            key = overview_key(f)
            if key:
                cached = _overviews.get(key)
                if cached is not None:
                    return success_response(cached)
            step = min(6.0, span / 9)
            cells = defaultdict(lambda: [0, 0, 0.0, 0.0])
            for index, query in enumerate((routes, places)):
                if (index == 0 and f["layer"] == "places") or (
                    index == 1 and f["layer"] == "routes"
                ):
                    continue
                for row in grid(query, step):
                    cell = cells[row["gx"], row["gy"]]
                    cell[index] += row["n"]
                    cell[2] += float(row["x"]) * row["n"]
                    cell[3] += float(row["y"]) * row["n"]
            # Keep a continental overview useful even for a world-sized viewport.
            while len(cells) > 100:
                coarse = defaultdict(lambda: [0, 0, 0.0, 0.0])
                for (gx, gy), totals in cells.items():
                    parent = coarse[gx // 2, gy // 2]
                    for i, value in enumerate(totals):
                        parent[i] += value
                cells = coarse
            clusters = [
                {
                    "lon": round(x / (r + p), 5),
                    "lat": round(y / (r + p), 5),
                    "routes": r,
                    "places": p,
                }
                for r, p, x, y in cells.values()
            ]
            result = {
                "items": [],
                "destinations": [],
                "clusters": clusters,
                "next_cursor": None,
            }
            if key:
                _overviews.set(key, result, timeout=30)
            return success_response(result)

        markers = {}
        if direct and f["layer"] != "routes" and not f.get("cursor"):
            markers["markers"] = place_markers(places, west, south, east, north)
        f["limit"] = 20

        # Rank by distance from the window center without fetching geometry.
        def nearest(q):
            x = F("mx") - Value((west + east) / 2)
            y = F("my") - Value((south + north) / 2)
            return q.order_by(x * x + y * y, "pk")

        rows, cursor = [], None
        if f["layer"] != "places":
            # Use the existing start-coordinate indexes. Keep incomplete or absent
            # TrackIndex rows in disjoint branches with the original fallback.
            def candidates(q):
                x = F("mx") - Value((west + east) / 2)
                y = F("my") - Value((south + north) / 2)
                return q.order_by().values(
                    "id", "published_version_id", rank=x * x + y * y
                )

            indexed = routes.filter(
                published_version__trackindex__start_lon__range=(west, east),
                published_version__trackindex__start_lat__range=(south, north),
            )
            no_lon = routes.filter(
                published_version__trackindex__start_lon__isnull=True,
                destination__center_lon__range=(west, east),
            )
            no_lat = routes.filter(
                published_version__trackindex__start_lon__range=(west, east),
                published_version__trackindex__start_lat__isnull=True,
            )
            ranked = candidates(indexed).union(
                candidates(no_lon), candidates(no_lat), all=True
            )
            keys, cursor = page(request, ranked.order_by("rank", "id"), f)
            ids = [key["id"] for key in keys]
            by_id = s.route_queryset().defer(
                "published_version__elevation_profile", "published_version__source_trim",
                "destination__draft", "destination__guide", "published_version__primary_destination__draft",
                "published_version__primary_destination__guide",
            ).in_bulk(ids)
            rows = [
                by_id[k["id"]]
                for k in keys
                if k["id"] in by_id
                and by_id[k["id"]].published_version_id == k["published_version_id"]
            ]
        extras, more = [], None
        if f["layer"] != "routes":
            extras, more = page(
                request,
                nearest(
                    places
                    if f["layer"] == "places"
                    else places.filter(published_count=0)
                ),
                f,
            )
        parents = (
            s.destination_query()
            .filter(pk__in={r.destination_id for r in rows if r.destination_id})
            .order_by("pk")
        )
        cards = [*parents, *extras]
        items, own, previews = home_galleries(rows, cards, supplement=f["layer"] != "routes")
        destinations = [
            {
                "id": str(p.uuid),
                "name": p.name,
                "region_code": p.region_code,
                "center_lon": p.center_lon,
                "center_lat": p.center_lat,
                "status": p.status,
                "revision": p.revision,
                "summary": p.summary,
                "aliases": [a.alias for a in p.aliases.all()],
                "published_route_count": p.published_count,
                "boundary_object": s.boundary_object(p.active_boundary),
                "guide": {"photos": own[p.pk]},
                **({"preview_routes": previews[p.pk]} if previews[p.pk] else {}),
            }
            for p in cards
        ]
        return success_response(
            {
                **markers,
                "items": items,
                "destinations": destinations,
                "next_cursor": cursor or more,
            }
        )
