"""Decode accepted private originals and extract server-observed metadata."""

import gzip
import json
import math
from datetime import datetime, timedelta
from uuid import UUID

from PIL import Image
from pillow_heif import register_heif_opener


register_heif_opener(thumbnails=False)

TRACK_EXPANDED_LIMIT = 160 * 1024 * 1024
TRACK_POINT_LIMIT = 500_000
TRACK_SEGMENT_LIMIT = 4096
PHOTO_PIXEL_LIMIT = 40_000_000
EARTH_RADIUS_M = 6_371_008.8

_TRACK_SOURCES = {"phone_gps", "gpx_import"}
_SEGMENT_REASONS = {"start", "resume", "signal_recovered", "app_recovered", "imported", "legacy_unknown"}
_EVENT_TYPES = {"start", "pause", "resume", "finish"}
_PHOTO_FORMATS = {
    "image/jpeg": "JPEG",
    "image/png": "PNG",
    "image/webp": "WEBP",
    "image/heic": "HEIF",
    "image/heif": "HEIF",
}


def _number(value, lower=None, upper=None):
    if (
        type(value) not in (int, float)
        or not math.isfinite(value)
        or (lower is not None and value < lower)
        or (upper is not None and value > upper)
    ):
        raise ValueError("Invalid track measurement")
    return value


def _utc_timestamp(value):
    if not isinstance(value, str) or "T" not in value:
        raise ValueError("Invalid track time")
    timestamp = datetime.fromisoformat(value)
    if timestamp.utcoffset() != timedelta(0):
        raise ValueError("Track time must use UTC")
    return timestamp


def _distance(first, second):
    lat1, lon1 = map(math.radians, first)
    lat2, lon2 = map(math.radians, second)
    half_chord = math.sin((lat2 - lat1) / 2) ** 2
    half_chord += math.cos(lat1) * math.cos(lat2) * math.sin((lon2 - lon1) / 2) ** 2
    return 2 * EARTH_RADIUS_M * math.asin(math.sqrt(min(1.0, half_chord)))


def _segment_summary(segment, require_time):
    if not isinstance(segment, dict):
        raise ValueError("Invalid track segment")
    segment_id = segment.get("id")
    reason = segment.get("start_reason")
    points = segment.get("points")
    if (
        not isinstance(segment_id, str) or not 1 <= len(segment_id) <= 128
        or not isinstance(reason, str) or reason not in _SEGMENT_REASONS
        or not isinstance(points, list) or not points or len(points) > TRACK_POINT_LIMIT
    ):
        raise ValueError("Invalid track segment")

    previous_coordinate = previous_time = first_time = None
    distance = 0.0
    for index, point in enumerate(points):
        if not isinstance(point, dict) or type(point.get("seq")) is not int or point["seq"] != index:
            raise ValueError("Invalid track sequence")
        coordinate = _number(point.get("lat"), -90, 90), _number(point.get("lon"), -180, 180)
        for field in ("altitude_m", "horizontal_accuracy_m", "vertical_accuracy_m"):
            if point.get(field) is not None:
                _number(point[field], None if field == "altitude_m" else 0)
        if require_time or point.get("time") is not None:
            timestamp = _utc_timestamp(point.get("time"))
            if previous_time is not None and timestamp < previous_time:
                raise ValueError("Track time goes backwards within a segment")
            first_time = first_time or timestamp
            previous_time = timestamp
        if previous_coordinate is not None:
            distance += _distance(previous_coordinate, coordinate)
        previous_coordinate = coordinate
    return segment_id, len(points), distance, first_time, previous_time


def _validate_events(events):
    if not isinstance(events, list):
        raise ValueError("Invalid track events")
    previous = None
    for event in events:
        if not isinstance(event, dict) or not isinstance(event.get("type"), str) or event["type"] not in _EVENT_TYPES:
            raise ValueError("Invalid track event")
        timestamp = _utc_timestamp(event.get("time"))
        if previous is not None and timestamp < previous:
            raise ValueError("Track events go backwards")
        previous = timestamp


def process_track(stream, activity_id):
    with gzip.GzipFile(fileobj=stream, mode="rb") as compressed:
        payload = compressed.read(TRACK_EXPANDED_LIMIT + 1)
    if len(payload) > TRACK_EXPANDED_LIMIT:
        raise ValueError("Expanded track exceeds byte limit")
    track = json.loads(payload.decode("utf-8"))
    if (
        not isinstance(track, dict)
        or type(track.get("schema_version")) is not int or track["schema_version"] != 1
        or UUID(track.get("activity_id", "")) != activity_id
        or type(track.get("revision")) is not int or track["revision"] < 1
        or track.get("source") not in ("phone_gps", "gpx_import")
        or track.get("coordinate_system") not in (None, "WGS84")
        or not isinstance(track.get("segments"), list) or len(track["segments"]) > TRACK_SEGMENT_LIMIT
    ):
        raise ValueError("Invalid track header")

    from .spatial import profile
    _validate_events(track.get("events", []))
    total_points = 0
    total_distance = 0.0
    first_time = last_time = None
    segment_summaries = {}
    for segment in track["segments"]:
        segment_id, count, distance, first, last = _segment_summary(segment, track["source"] == "phone_gps")
        total_points += count
        if segment_id in segment_summaries or total_points > TRACK_POINT_LIMIT:
            raise ValueError("Duplicate segment or track exceeds point limit")
        segment_summaries[segment_id] = round(distance, 3)
        total_distance += distance
        if first is not None:
            first_time = first if first_time is None else min(first_time, first)
            last_time = last if last_time is None else max(last_time, last)
    return {
        "schema_version": 1,
        "source": track["source"],
        "track_revision": track["revision"],
        "place_profile": profile(
            [[[p["lon"], p["lat"]] for p in s["points"]] for s in track["segments"]],
            lambda a, b: _distance(a[::-1], b[::-1]),
        ),
        "segment_count": len(segment_summaries),
        "point_count": total_points,
        "distance_m": round(total_distance, 3),
        "segment_lengths_m": segment_summaries,
        "first_sample_at": first_time.isoformat().replace("+00:00", "Z") if first_time else None,
        "last_sample_at": last_time.isoformat().replace("+00:00", "Z") if last_time else None,
    }


def process_photo(stream, mime_type):
    with Image.open(stream) as photo:
        width, height = photo.size
        if (
            photo.format != _PHOTO_FORMATS[mime_type]
            or width < 1 or height < 1 or width * height > PHOTO_PIXEL_LIMIT
        ):
            raise ValueError("Invalid photo format or dimensions")
        # Verify structural data, then decode the image to catch truncated originals.
        photo.verify()
    stream.seek(0)
    with Image.open(stream) as photo:
        photo.load()
    return {"width": width, "height": height}
