"""WGS84 input validation and geodesic evidence for destination matching."""

import math
import re

from shapely import get_parts, orient_polygons
from shapely.geometry import LineString, MultiPolygon, Point, Polygon, box, mapping, shape
from shapely.validation import explain_validity

from common.exceptions import APIError

EARTH_RADIUS_M = 6371008.8
ALGORITHM_VERSION = "geo-clip-v1"
MAX_BOUNDARY_POINTS = 2000
MAX_TRACK_POINTS = 12000


def invalid_geometry(message, **details):
    raise APIError("INVALID_GEOMETRY", status_code=422, details={"message": message, **details})


def coordinate(value):
    if not isinstance(value, (list, tuple)) or len(value) != 2:
        invalid_geometry("坐标应为经度和纬度组成的数组")
    if any(isinstance(item, bool) or not isinstance(item, (int, float)) for item in value):
        invalid_geometry("经纬度必须为有限数字")
    lon, lat = value
    if not (-180 <= lon <= 180 and -90 <= lat <= 90):
        invalid_geometry("经纬度超出有效范围")
    return float(lon), float(lat)


def normalize_geometry(value):
    if value is None:
        return None
    if not isinstance(value, dict) or value.get("type") not in ("Polygon", "MultiPolygon"):
        invalid_geometry("范围必须是 Polygon 或 MultiPolygon")
    parts = value.get("coordinates")
    if value["type"] == "Polygon":
        parts = [parts]
    if not isinstance(parts, list) or not parts:
        invalid_geometry("范围至少需要一个片区")
    polygons = []
    total = 0
    for polygon_index, rings in enumerate(parts):
        if not isinstance(rings, list) or not rings:
            invalid_geometry("片区缺少轮廓", polygon_index=polygon_index)
        normalized = []
        for ring_index, ring in enumerate(rings):
            if not isinstance(ring, list):
                invalid_geometry("轮廓必须是坐标数组", polygon_index=polygon_index, ring_index=ring_index)
            total += len(ring)
            if total > MAX_BOUNDARY_POINTS:
                invalid_geometry("范围最多支持 2000 个顶点")
            points = [coordinate(item) for item in ring]
            if len(set(points)) < 3:
                invalid_geometry("每个轮廓至少需要三个不同顶点", polygon_index=polygon_index, ring_index=ring_index)
            if points[0] != points[-1]:
                points.append(points[0])
            if any(abs(first[0] - second[0]) > 180 for first, second in zip(points, points[1:])):
                invalid_geometry("跨越日期变更线的轮廓需要拆成多个片区", polygon_index=polygon_index, ring_index=ring_index)
            normalized.append(points)
        polygon = Polygon(normalized[0], normalized[1:])
        if polygon.area <= 0 or not polygon.is_valid:
            issue = explain_validity(polygon)
            location = re.search(r"\[([-+\d.eE]+) ([-+\d.eE]+)\]", issue)
            edges = []
            if location:
                point = Point(float(location[1]), float(location[2]))
                for ring_index, ring in enumerate(normalized):
                    for index, (first, second) in enumerate(zip(ring, ring[1:])):
                        if LineString([first, second]).distance(point) < 1e-9:
                            edges.append({"ring_index": ring_index, "edge_index": index})
            invalid_geometry("轮廓有自相交、无面积或内孔无效",
                             polygon_index=polygon_index, issue=issue, edges=edges)
        polygons.append(polygon)
    result = MultiPolygon(polygons)
    if not result.is_valid:
        invalid_geometry("多个片区重叠或接触无效", issue=explain_validity(result))
    return mapping(orient_polygons(result))


def normalize_segments(value, *, point_limit=MAX_TRACK_POINTS):
    if not isinstance(value, list) or len(value) > point_limit:
        invalid_geometry("轨迹分段格式无效")
    total = 0
    result = []
    for segment in value:
        if not isinstance(segment, list) or not segment:
            invalid_geometry("轨迹段需要至少一个坐标")
        total += len(segment)
        if total > point_limit:
            invalid_geometry(f"轨迹最多支持 {point_limit} 个坐标")
        points = [coordinate(item) for item in segment]
        # Split at the date line. GEOS works in longitude/latitude space.
        part = [points[0]]
        for point in points[1:]:
            if abs(point[0] - part[-1][0]) > 180:
                result.append(part)
                part = [point]
            else:
                part.append(point)
        result.append(part)
    return result


def distance(first, second):
    lon_a, lat_a = map(math.radians, first)
    lon_b, lat_b = map(math.radians, second)
    haversine = math.sin((lat_b - lat_a) / 2) ** 2 + (
        math.cos(lat_a) * math.cos(lat_b) * math.sin((lon_b - lon_a) / 2) ** 2
    )
    return 2 * EARTH_RADIUS_M * math.asin(math.sqrt(min(1.0, haversine)))


def line_distance(points):
    return sum(distance(first, second) for first, second in zip(points, points[1:]))


class Track:
    def __init__(self, segments):
        segments = [[tuple(point) for point in segment] for segment in segments]
        self.start = Point(segments[0][0]) if segments else None
        self.end = Point(segments[-1][-1]) if segments else None
        self.points = [Point(segment[0]) for segment in segments if len(set(segment)) == 1]
        self.lines = [LineString(segment) for segment in segments if len(set(segment)) > 1]
        self.total_m = sum(line_distance(list(line.coords)) for line in self.lines)

    def evidence(self, boundary):
        polygon = shape(boundary.geometry)
        start_hit = self.start is not None and polygon.covers(self.start)
        end_hit = self.end is not None and polygon.covers(self.end)
        inside = 0.0
        extent = box(*polygon.bounds)
        for line in self.lines:
            if not polygon.intersects(line):
                continue
            # Clip each segment independently to retain mileage when a hiker
            # walks the same section in both directions.
            points = list(line.coords)
            for first, second in zip(points, points[1:]):
                if first == second or not extent.intersects(LineString([first, second])):
                    continue
                clipped = polygon.intersection(LineString([first, second]))
                inside += sum(line_distance(list(part.coords)) for part in get_parts(clipped) if part.geom_type == "LineString")
        ratio = min(1.0, inside / self.total_m) if self.total_m else None
        hit = start_hit or end_hit or any(polygon.covers(point) for point in self.points) or inside > 0
        return {
            "hit": hit,
            "start_hit": start_hit, "end_hit": end_hit,
            "inside_m": round(inside, 2), "valid_track_m": round(self.total_m, 2),
            "coverage_ratio": ratio,
            "confidence": "high" if boundary.quality == "verified" and self.total_m >= 500 and ratio >= 0.6
            else "medium" if inside > 0 else "low",
            "algorithm_version": ALGORITHM_VERSION,
            "boundary_revision_id": str(boundary.uuid),
        }
