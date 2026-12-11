"""Derive a public trace and point locations from a frozen private source."""

import bisect
import gzip
import json
import re
from io import BytesIO
from uuid import NAMESPACE_URL, uuid5
from xml.etree import ElementTree

from shapely.geometry import LineString, Point

from common.exceptions import APIError
from hiking_records.content import TRACK_EXPANDED_LIMIT

from .geometry import coordinate, distance, MAX_TRACK_POINTS, normalize_segments

_GPX_MAX_BYTES = 2 * 1024 * 1024
_GPX_MAX_WAYPOINTS = 100


def activity_segments(content):
    try:
        with gzip.GzipFile(fileobj=BytesIO(content)) as stream:
            payload = stream.read(TRACK_EXPANDED_LIMIT + 1)
        if len(payload) > TRACK_EXPANDED_LIMIT:
            raise ValueError
        return [
            (segment["id"], [(point["lon"], point["lat"]) for point in segment["points"]])
            for segment in json.loads(payload)["segments"]
        ]
    except (ValueError, OSError, EOFError, KeyError, TypeError, RecursionError) as exc:
        raise APIError("INVALID_ROUTE_SOURCE", status_code=422) from exc


def parse_publication_gpx(content, *, include_waypoints=True):
    if len(content.encode("utf-8")) > _GPX_MAX_BYTES:
        raise APIError("GPX_TOO_LARGE", status_code=413)
    # DTDs and custom entities have no place in a local import. Reject their
    # declarations before the parser sees them, even inside unused extensions.
    if re.search(r"<!\s*(?:DOCTYPE|ENTITY)", content, flags=re.IGNORECASE):
        raise APIError("INVALID_GPX", status_code=422)
    try:
        root = ElementTree.fromstring(content)
        if root.tag not in ("gpx", "{http://www.topografix.com/GPX/1/1}gpx", "{http://www.topografix.com/GPX/1/0}gpx"):
            raise ValueError
        namespace = root.tag.removesuffix("gpx")
        segments = []
        total_points = 0
        tracks = [segment.findall(f"{namespace}trkpt") for segment in root.findall(f"{namespace}trk/{namespace}trkseg")]
        routes = [route.findall(f"{namespace}rtept") for route in root.findall(f"{namespace}rte")]
        for group in tracks if any(tracks) else routes:
            points = []
            for point in group:
                total_points += 1
                if total_points > MAX_TRACK_POINTS:
                    raise APIError("ROUTE_TOO_MANY_POINTS", status_code=422)
                points.append(coordinate((float(point.attrib["lon"]), float(point.attrib["lat"]))))
            if points:
                segments.append((str(len(segments) + 1), points))
        waypoints = []
        if include_waypoints:
            elements = root.findall(f"{namespace}wpt")
            if len(elements) > _GPX_MAX_WAYPOINTS:
                raise APIError("GPX_TOO_MANY_WAYPOINTS", status_code=422,
                               details={"message": "一条线路最多可公开 100 个 GPX 航点。可关闭公开航点，或精简文件后重试。"})
            for index, element in enumerate(elements, 1):
                lon, lat = coordinate((float(element.attrib["lon"]), float(element.attrib["lat"])))
                name = (element.findtext(f"{namespace}name") or "").strip() or f"航点 {index}"
                description = (element.findtext(f"{namespace}desc") or "").strip()
                waypoints.append({
                    "id": str(uuid5(NAMESPACE_URL, f"hiking/gpx/waypoint/{index}")),
                    "name": name[:160], "description": description[:4000],
                    "lon": lon, "lat": lat, "category": "note", "geometry_kind": "point",
                })
        return segments, waypoints
    except (ElementTree.ParseError, KeyError, ValueError, OverflowError, UnicodeError) as exc:
        raise APIError("INVALID_GPX", status_code=422) from exc


def _point_at(segment, offsets, along):
    index = bisect.bisect_right(offsets, along) - 1
    if index >= len(segment) - 1 or offsets[index] == along:
        return segment[index]
    ratio = (along - offsets[index]) / (offsets[index + 1] - offsets[index])
    return tuple(first + (second - first) * ratio for first, second in zip(segment[index], segment[index + 1]))


def crop_track(source, trim_start, trim_end):
    """Clip along traveled meters without creating edges across breaks."""
    raw = [segment for _, segment in source]
    # Retain source IDs across normalization and its date-line splits.
    normalized_segments = normalize_segments(raw)
    source_ids = []
    for segment_id, points in source:
        part_count = 1 + sum(abs(a[0] - b[0]) > 180 for a, b in zip(points, points[1:]))
        source_ids.extend([segment_id] * part_count)
    prepared = []
    total = 0.0
    segment_offsets = {}
    for segment_id, segment in zip(source_ids, normalized_segments):
        offsets = [0.0]
        for first, second in zip(segment, segment[1:]):
            offsets.append(offsets[-1] + distance(first, second))
        if offsets[-1] > 0:
            segment_offset = segment_offsets.get(segment_id, 0)
            prepared.append((segment_id, segment, offsets, total, segment_offset))
            segment_offsets[segment_id] = segment_offset + offsets[-1]
            total += offsets[-1]
    end = total - trim_end
    kept = []
    if end <= trim_start:
        raise APIError("TRIM_REMOVES_ROUTE", status_code=422)
    for segment_id, segment, offsets, start, segment_offset in prepared:
        segment_start = max(trim_start - start, 0)
        segment_end = min(end - start, offsets[-1])
        if segment_end <= segment_start:
            continue
        middle = [point for point, offset in zip(segment, offsets) if segment_start < offset < segment_end]
        points = [_point_at(segment, offsets, segment_start), *middle, _point_at(segment, offsets, segment_end)]
        kept.append({
            "source_segment_id": segment_id, "source_start_m": segment_start + segment_offset,
            "source_end_m": segment_end + segment_offset,
            "points": points,
        })
    return kept


def public_waypoint(item, retained, original):
    coordinates = (item["lon"], item["lat"])
    point = Point(coordinates)
    association = {}
    # Offsets in the published route are relative to the occupied public segment.
    if item["geometry_kind"] == "track_segment":
        matched = next((
            (index, part) for index, part in enumerate(retained, 1)
            if part["source_segment_id"] == item["segment_id"]
            and part["source_start_m"] <= item["start_offset_m"]
            and item["end_offset_m"] <= part["source_end_m"] + 0.001
        ), None)
        if matched is None:
            return None
        index, part = matched
        association = {
            "segment_id": str(index), "start_offset_m": item["start_offset_m"] - part["source_start_m"],
            "end_offset_m": min(item["end_offset_m"], part["source_end_m"]) - part["source_start_m"],
        }
        # Do not expose a stale marker coordinate from outside the retained section.
        if _track_distance(point, [part]) > 150:
            return None
    else:
        retained_distance = _track_distance(point, retained)
        original_distance = _track_distance(point, original) if original is not retained else retained_distance
        if retained_distance > 150 or retained_distance > original_distance + 0.5:
            return None
    return {
        "id": item["waypoint_id"], "name": item["name"], "description": item.get("description") or "",
        "lon": item["lon"], "lat": item["lat"], "category": item["category"],
        "geometry_kind": item["geometry_kind"], **association,
    }


def gpx_waypoints_after_trim(waypoints, retained, original):
    """Keep independent GPX waypoints unless the closest part of the track was removed."""
    included, warnings = [], []
    for waypoint in waypoints:
        point = Point(waypoint["lon"], waypoint["lat"])
        if _track_distance(point, retained) > _track_distance(point, original) + 0.5:
            warnings.append(f"GPX 航点「{waypoint['name']}」对应的轨迹已裁剪，未纳入公开预览")
        else:
            included.append(waypoint)
    return included, warnings


def _track_distance(point, parts):
    best = float("inf")
    for part in parts:
        line = LineString(part["points"])
        near = line.interpolate(line.project(point))
        best = min(best, distance((point.x, point.y), (near.x, near.y)))
    return best
