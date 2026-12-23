"""Elevation profile utilities restricted to the operator's local KMZ import command."""
import bisect
import itertools

from common.exceptions import APIError
from hiking_routes.geometry import distance, normalize_segments

TRACK_POINT_LIMIT = 500_000
_MAX_ELEVATION_SAMPLES = 512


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
