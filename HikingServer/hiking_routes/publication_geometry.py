"""Derive a public trace and point locations from a frozen private source."""

import bisect
import gzip
import itertools
import json
import math
import re
from io import BytesIO
from uuid import NAMESPACE_URL, uuid5
from xml.etree import ElementTree

from shapely.geometry import LineString, Point

from common.exceptions import APIError
from hiking_records.content import TRACK_EXPANDED_LIMIT, TRACK_POINT_LIMIT

from .geometry import MAX_TRACK_POINTS, coordinate, distance, normalize_segments

GPX_MAX_BYTES = 50 * 1024 * 1024
_GPX_MAX_WAYPOINTS = 100
_MAX_ELEVATION_SAMPLES = 512


def _altitude(value):
    try:
        meters = float(value)
    except (TypeError, ValueError, OverflowError):
        return None
    return meters if math.isfinite(meters) else None


def activity_segments(content):
    try:
        with gzip.GzipFile(fileobj=BytesIO(content)) as stream:
            payload = stream.read(TRACK_EXPANDED_LIMIT + 1)
        if len(payload) > TRACK_EXPANDED_LIMIT:
            raise ValueError
        return [
            (segment["id"], [(point["lon"], point["lat"], _altitude(point.get("altitude_m")))
                             for point in segment["points"]])
            for segment in json.loads(payload)["segments"]
        ]
    except (ValueError, OSError, EOFError, KeyError, TypeError, RecursionError) as exc:
        raise APIError("INVALID_ROUTE_SOURCE", status_code=422) from exc


def parse_publication_gpx(content, *, include_waypoints=True):
    raw = content.encode("utf-8")
    if len(raw) > GPX_MAX_BYTES:
        raise APIError("GPX_TOO_LARGE", status_code=413)
    # DTDs and custom entities have no place in a local import. Reject their
    # declarations before the parser sees them, even inside unused extensions.
    if "\x00" in content or re.search(r"<!\s*(?:DOCTYPE|ENTITY)", content, flags=re.IGNORECASE):
        raise APIError("INVALID_GPX", status_code=422)
    try:
        # Discard each parsed point, including extensions, before reading the
        # next block. A 50 MiB GPX can otherwise build millions of XML nodes.
        stack, path, tracks, routes, waypoints = [], [], [], [], []
        total_points = 0
        parser = ElementTree.XMLParser(encoding="utf-8")
        for event, node in ElementTree.iterparse(BytesIO(raw), events=("start", "end"), parser=parser):
            if event == "start":
                if not stack:
                    if node.tag not in ("gpx", "{http://www.topografix.com/GPX/1/1}gpx",
                                        "{http://www.topografix.com/GPX/1/0}gpx"):
                        raise ValueError
                    namespace = node.tag.removesuffix("gpx")
                if len(stack) >= 64:
                    raise ValueError
                stack.append(node)
                path.append(node.tag.removeprefix(namespace) if node.tag.startswith(namespace) else "")
                if path in (["gpx", "trk", "trkseg"], ["gpx", "rte"]):
                    points = []
                continue
            if path in (["gpx", "trk", "trkseg", "trkpt"], ["gpx", "rte", "rtept"]):
                total_points += 1
                if total_points > TRACK_POINT_LIMIT:
                    raise APIError("ROUTE_TOO_MANY_POINTS", status_code=422)
                position = coordinate((float(node.attrib["lon"]), float(node.attrib["lat"])))
                points.append((*position, _altitude(node.findtext(f"{namespace}ele"))))
            elif path in (["gpx", "trk", "trkseg"], ["gpx", "rte"]) and points:
                target = routes if path[-1] == "rte" else tracks
                target.append((str(len(target) + 1), points))
            elif path == ["gpx", "wpt"] and include_waypoints:
                index = len(waypoints) + 1
                if index > _GPX_MAX_WAYPOINTS:
                    raise APIError("GPX_TOO_MANY_WAYPOINTS", status_code=422,
                                   details={"message": "一条线路最多可公开 100 个 GPX 航点。可关闭公开航点，或精简文件后重试。"})
                lon, lat = coordinate((float(node.attrib["lon"]), float(node.attrib["lat"])))
                name = (node.findtext(f"{namespace}name") or "").strip() or f"航点 {index}"
                description = (node.findtext(f"{namespace}desc") or "").strip()
                waypoints.append({
                    "id": str(uuid5(NAMESPACE_URL, f"hiking/gpx/waypoint/{index}")),
                    "name": name[:160], "description": description[:4000],
                    "lon": lon, "lat": lat, "category": "note", "geometry_kind": "point",
                })
            stack.pop()
            tag = path.pop()
            if stack and tag not in ("ele", "name", "desc"):
                stack[-1].remove(node)
                node.clear()
        return tracks or routes, waypoints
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
    normalized = iter(normalize_segments([[point[:2] for point in points] for _, points in source], point_limit=TRACK_POINT_LIMIT))
    prepared = []
    total = 0.0
    for segment_id, samples in source:
        offset_in_source = 0.0
        start_index = 0
        # Normalization can split at the date line without inserting vertices.
        while start_index < len(samples):
            segment = next(normalized)
            end_index = start_index + len(segment)
            offsets = [0.0]
            for first, second in itertools.pairwise(segment):
                offsets.append(offsets[-1] + distance(first, second))
            if offsets[-1] > 0:
                prepared.append((segment_id, segment, offsets, total, offset_in_source, samples[start_index:end_index]))
                total += offsets[-1]
                offset_in_source += offsets[-1]
            start_index = end_index
    end = total - trim_end
    kept = []
    if end <= trim_start:
        raise APIError("TRIM_REMOVES_ROUTE", status_code=422)
    for segment_id, segment, offsets, start, segment_offset, samples in prepared:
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
            "elevation_profile": _retained_elevation(samples, offsets, segment_start, segment_end, start - trim_start),
        })
    return kept


def _retained_elevation(samples, offsets, start, end, route_offset):
    # Interpolated crop endpoints have no disclosed elevation. Publish only
    # heights from source samples actually inside the retained interval.
    runs = []
    run = []
    for sample, offset in zip(samples, offsets):
        if offset < start or offset > end:
            continue
        altitude = sample[2] if len(sample) > 2 else None
        if altitude is None:
            if run:
                runs.append(run)
                run = []
            continue
        along = round(max(0.0, route_offset + offset), 3)
        if not run or along > run[-1]["distance_m"]:
            run.append({"distance_m": along, "altitude_m": altitude})
    if run:
        runs.append(run)
    return runs


def published_elevation_profile(retained):
    """Return a bounded profile with distance, extrema and gaps retained."""
    runs = [run for part in retained for run in part["elevation_profile"]]
    sample_count = sum(map(len, runs))
    if sample_count <= _MAX_ELEVATION_SAMPLES:
        return runs

    extremes = [(min(range(len(run)), key=lambda i: run[i]["altitude_m"]),
                 max(range(len(run)), key=lambda i: run[i]["altitude_m"])) for run in runs]
    lowest = min(range(len(runs)), key=lambda i: runs[i][extremes[i][0]]["altitude_m"])
    highest = max(range(len(runs)), key=lambda i: runs[i][extremes[i][1]]["altitude_m"])
    # Reserve endpoints and extrema, keeping the longest covered distances
    # if the source is too fragmented to represent every segment.
    candidates = sorted(range(len(runs)), key=lambda i: (i in (lowest, highest),
                        runs[i][-1]["distance_m"] - runs[i][0]["distance_m"]), reverse=True)
    selected = sorted(candidates[:_MAX_ELEVATION_SAMPLES // 4])
    fixed = {i: {0, len(runs[i]) - 1, *extremes[i]} for i in selected}
    remainder = _MAX_ELEVATION_SAMPLES - sum(map(len, fixed.values()))
    variable = sum(len(runs[i]) - len(fixed[i]) for i in selected)
    profile = []
    for i in selected:
        indexes = fixed[i]
        optional = [j for j in range(len(runs[i])) if j not in indexes]
        limit = min(len(optional), remainder * len(optional) // variable) if variable else 0
        for rank in range(limit):
            indexes.add(optional[(2 * rank + 1) * len(optional) // (2 * limit)])
        profile.append([runs[i][j] for j in sorted(indexes)])
    return profile


def _projection(point, part):
    # Prepare once per track section. Map the projected position back to travelled
    # metres along the public trace, never the original uncropped mileage.
    if "_projection" not in part:
        line = LineString(part["points"])
        degrees, metres = [0.0], [0.0]
        for a, b in itertools.pairwise(part["points"]):
            degrees.append(degrees[-1] + math.dist(a, b))
            metres.append(metres[-1] + distance(a, b))
        part["_projection"] = line, degrees, metres
    line, degrees, metres = part["_projection"]
    position = line.project(point)
    near = line.interpolate(position)
    i = min(len(metres) - 1, bisect.bisect_right(degrees, position) - 1)
    along = metres[i] + distance(part["points"][i], (near.x, near.y))
    return distance((point.x, point.y), (near.x, near.y)), along


def _nearest(point, parts):
    best = (float("inf"), 0.0)
    before = 0.0
    for part in parts:
        gap, along = _projection(point, part)
        best = min(best, (gap, before + along))
        before += part["source_end_m"] - part["source_start_m"]
    return best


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
        along = sum(p["source_end_m"] - p["source_start_m"] for p in retained[:index - 1])
        along += association["start_offset_m"]
        if retained is not original:
            gap, _ = _projection(point, part)
            if gap > 150 or gap > _nearest(point, original)[0] + 0.5:
                return None
    else:
        gap, along = _nearest(point, retained)
        if retained is not original and (gap > 150 or gap > _nearest(point, original)[0] + 0.5):
            return None
    association["distance_from_start_m"] = round(along, 3)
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
        if _nearest(point, retained)[0] > _nearest(point, original)[0] + 0.5:
            warnings.append(f"GPX 航点「{waypoint['name']}」对应的轨迹已裁剪，未纳入公开预览")
        else:
            included.append(waypoint)
    return included, warnings


def retained_ascent(parts):
    gains = (max(0, b["altitude_m"] - a["altitude_m"])
             for part in parts for run in part["elevation_profile"]
             for a, b in itertools.pairwise(run))
    first = next(gains, None)
    if first is None:
        return None
    total = first + sum(gains)
    return round(total) if 0 <= total <= 2_147_483_647 else None


def display_segments(parts, budget=MAX_TRACK_POINTS):
    """Sample only after clipping and measuring. Never bridge a segment break."""
    lines = [part["points"] for part in parts]
    total = sum(map(len, lines))
    if total <= budget:
        return lines
    # Reserve endpoints, then apportion remaining vertices by source density.
    available = max(0, budget - 2 * len(lines))
    interior = total - 2 * len(lines)
    result = []
    for line in lines:
        n = len(line) - 2
        slots = n * available // interior if interior else 0
        kept = [line[0]]
        for i in range(slots):
            left = 1 + i * n // slots
            right = 1 + (i + 1) * n // slots
            x, y = kept[-1]
            dx, dy = line[right][0] - x, line[right][1] - y
            # Prefer bends over redundant points on straight sections.
            kept.append(max(line[left:right], key=lambda p: abs((p[0]-x)*dy - (p[1]-y)*dx)))
        kept.append(line[-1])
        result.append(kept)
    return result
