"""Public map windows. Only indexed route starts and place centers enter the grid."""

from collections import defaultdict
from math import floor, log2

from django.core.cache.backends.locmem import LocMemCache
from django.db.models import Avg, Count, F, FloatField, Value, Window
from django.db.models.functions import Coalesce, Floor, RowNumber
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
            by_id = s.summary_routes().in_bulk(ids)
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
                "guide": {"photos": (p.guide or {}).get("photos", [])[:1]},
            }
            for p in [*parents, *extras]
        ]
        return success_response(
            {
                **markers,
                "items": [s.route_summary(r) for r in rows],
                "destinations": destinations,
                "next_cursor": cursor or more,
            }
        )
