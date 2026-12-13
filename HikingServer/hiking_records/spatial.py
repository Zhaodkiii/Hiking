"""Compact WGS84 summaries. Never join across a recorder pause or an imported gap."""
from math import ceil


def profile(segments, distance):
    segments = [[point[:2] for point in s] for s in segments if s]
    if not segments:
        return {}
    # Cap intermediate samples even on very long multi-day recordings.
    lengths = [sum(distance(a, b) for a, b in zip(s, s[1:])) for s in segments]
    step = max(500, ceil(sum(lengths) / 2048))
    west, south, east, north = 180, 90, -180, -90
    samples = []
    for segment in segments:
        kept = [segment[0]]
        accumulated = 0
        for i, (lon, lat) in enumerate(segment):
            west, east = min(west, lon), max(east, lon)
            south, north = min(south, lat), max(north, lat)
            if i:
                accumulated += distance(segment[i - 1], segment[i])
                if accumulated >= step or i == len(segment) - 1:
                    kept.append(segment[i])
                    accumulated = 0
        samples.append(kept)
    return {"start": segments[0][0], "end": segments[-1][-1],
            "bounds": [west, south, east, north], "samples": samples, "step_m": step}
