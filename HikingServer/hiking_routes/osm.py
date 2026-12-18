"""Only complete OSM polygons may become candidates. No bounding-box fallback."""
import json
import math
import sqlite3
from contextlib import closing
from pathlib import Path

from django.conf import settings
from shapely import get_num_coordinates, to_geojson
from shapely.geometry import shape
from shapely.errors import GEOSException

from common.exceptions import APIError
from .geometry import normalize_geometry, MAX_BOUNDARY_POINTS


def catalog_dir():
    return Path(getattr(settings, "OSM_BOUNDARY_DIR", settings.BASE_DIR / "run" / "osm"))


def category(value):
    return {
        "protected_area": "保护区", "national_park": "国家公园", "park": "公园",
        "administrative": "行政区", "nature_reserve": "自然保护区", "forest": "林地",
        "wood": "林地", "garden": "园林", "attraction": "景点", "theme_park": "主题公园",
        "water": "水域", "island": "岛屿", "village": "村庄", "recreation_ground": "休闲区",
    }.get(value)


def compact(g):
    if g.geom_type not in ("Polygon", "MultiPolygon") or g.is_empty or not g.is_valid or g.area <= 0:
        return None
    for tolerance in (0, .00001, .00003, .00005, .0001, .0002, .0005):
        candidate = g.simplify(tolerance, preserve_topology=True) if tolerance else g
        if get_num_coordinates(candidate) <= MAX_BOUNDARY_POINTS:
            if tolerance and g.symmetric_difference(candidate).area > .01 * g.area:
                return None
            return candidate
    return None


def candidate(key, name, kind, address, geometry, date=""):
    try:
        g = compact(shape(geometry))
        if g is None:
            return None
        normalized = normalize_geometry(json.loads(to_geojson(g)))
    except (GEOSException, APIError, ValueError, TypeError, KeyError, AttributeError, IndexError):
        return None
    center = max(getattr(g, "geoms", [g]), key=lambda part: part.area).representative_point()
    return dict(id=key, name=name, kind=kind, address=address, date=date,
                source_ref="https://www.openstreetmap.org/" + key, geometry=normalized,
                center_lon=center.x, center_lat=center.y, points=int(get_num_coordinates(g)),
                area_km2=round(g.area * 12364 * math.cos(math.radians(center.y)), 3))


def offline(query):
    # Keep the original name first; also handle a city prefix such as 合肥市包河区.
    terms = [query]
    for i, ch in enumerate(query[:-2]):
        if ch in "省市县区 " and i > 0:
            terms.append(query[i + 1:].strip())
    if len(query) >= 5 and query.isalpha():
        terms.append(query[2:])
    terms = list(dict.fromkeys(t for t in terms if len(t) >= 2))[:5]
    matches = {}
    for path in sorted(catalog_dir().glob("*.sqlite3")):
        with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
            for index, term in enumerate(terms):
                rows = db.execute(
                    "SELECT id,name,kind,geometry,date FROM areas WHERE instr(lower(terms),lower(?)) "
                    "ORDER BY name=? DESC,length(name),id LIMIT 10", (term, term))
                for key, name, kind, raw, date in rows:
                    score = (index, name != term, len(name), key)
                    if key not in matches or score < matches[key][0]:
                        matches[key] = score, (key, name, kind, path.stem, raw, date)
    items = []
    for _, (key, name, kind, province, raw, date) in sorted(matches.values())[:8]:
        item = candidate(key, name, kind, province, json.loads(raw), date)
        if item:
            items.append(item)
    return items


def online(query):
    import hashlib
    import httpx
    from django.core.cache import caches
    from redis.exceptions import RedisError

    url = settings.OSM_SEARCH_URL
    if not url.startswith("https://"):
        raise APIError("在线检索未启用，请使用本地数据或手绘", status_code=503)
    cache = caches["map_chat"]
    key = "osm:search:v1:" + hashlib.sha256((url + query).encode()).hexdigest()
    try:
        cached = cache.get(key)
        if cached is not None:
            return cached
        if not cache.add("osm:search:limit", 1, timeout=2):
            raise APIError("查询较频繁，请稍后重试", status_code=429)
        with httpx.stream("GET", url, timeout=8, headers={"User-Agent": "HikingDestinationEditor/1.0 (dreamwhale.top)"},
                          params={"q": query, "format": "jsonv2", "polygon_geojson": 1,
                                  "limit": 8, "accept-language": "zh-CN", "countrycodes": "cn"}) as response:
            response.raise_for_status()
            data = bytearray()
            for block in response.iter_bytes(65536):
                data.extend(block)
                if len(data) > 4_000_000:
                    raise APIError("范围数据过大，请补充更具体的地名", status_code=422)
        rows = json.loads(data)
        if not isinstance(rows, list):
            raise ValueError()
        items = []
        seen = set()
        for row in rows[:8]:
            if not isinstance(row, dict) or row.get("osm_type") not in ("way", "relation"):
                continue
            if not str(row.get("osm_id", "")).isdigit() or not row.get("name"):
                continue
            ref = f"{row['osm_type']}/{row['osm_id']}"
            if ref in seen:
                continue
            seen.add(ref)
            item = candidate(ref, row["name"], category(row.get("type")) or "地点",
                             row.get("display_name") or "", row.get("geojson"))
            if item:
                items.append(item)
        cache.set(key, items, timeout=86400 if items else 900)
        return items
    except (httpx.HTTPError, ValueError, RedisError, TypeError) as exc:
        raise APIError("在线范围暂不可用，请稍后重试或使用本地数据", status_code=503) from exc
