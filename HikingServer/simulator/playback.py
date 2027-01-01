"""Walk the current team route using live positions or independent walking speeds."""

from bisect import bisect_right
from datetime import datetime, timedelta
from itertools import accumulate
from math import ceil, sin
from random import uniform

from django.utils.timezone import now
from hiking_routes.geometry import distance

from .events import STOPS, ident


class PlaybackTrail:
    """Keep disconnected legs separate in the saved activity."""

    def __init__(self, legs, profile=None):
        self.legs = legs
        self.title = legs[0].title
        self.starts = list(accumulate((leg.length for leg in self.legs), initial=0))
        self.length = self.starts[-1]
        self.heights = [
            ([p["distance_m"] for p in run], [p["altitude_m"] for p in run])
            for run in profile or [] if run
        ]
        end = self.heights[-1][0][-1] if self.heights else 0
        self.scale = end / self.length if self.length and abs(end - self.length) < self.length * 0.01 else 1

    def track_point(self, m):
        point = self.point(m)
        offset = m * self.scale
        for distances, heights in reversed(self.heights):
            if not distances[0] <= offset <= distances[-1]:
                continue
            i = bisect_right(distances, offset) - 1
            value = heights[i]
            if i + 1 < len(distances):
                ratio = (offset - distances[i]) / (distances[i + 1] - distances[i])
                value += ratio * (heights[i + 1] - value)
            point.update(altitude_m=value, vertical_accuracy_m=1)
            break
        return point

    def segment(self, m):
        return min(len(self.legs) - 1, max(0, bisect_right(self.starts, m) - 1))

    def point(self, m):
        i = self.segment(m)
        leg = self.legs[i]
        offset = m - self.starts[i]
        return leg.point(offset)

    def nearest(self, point, progress=None):
        # Use the normal sharing hint to disambiguate overlapping outbound and return legs.
        def gap(m):
            p = self.point(m)
            return distance((point["lon"], point["lat"]), (p["lon"], p["lat"]))

        if progress is not None and gap(progress * self.length) < 50:
            return progress * self.length
        offset = min((self.starts[i] + leg.nearest(point) for i, leg in enumerate(self.legs)), key=gap)
        return offset if gap(offset) < 150 else None


def prepare(w, scene):
    w.events = []
    w.uploaded = {}
    w.crew_cursor = {}
    w.finished = False
    version = scene.config.plan.route_version
    w.version = str(version.uuid) if version else None
    w.look = w.actor.user.hikingprofile.plaza_look
    w.milestones = [
        (i, (f + uniform(-0.025, 0.025), title, note, photo))
        for i, (f, rank, title, note, photo) in enumerate(STOPS)
        if scene.walkers[rank % len(scene.walkers)] is w
    ]


def advance(scene, w, elapsed):
    if not hasattr(w, "events"):
        prepare(w, scene)
    if w.uploaded.get("finished"):
        w.next_update = float("inf")
        return
    if w.finished:
        scene.api.broadcast(w, w.leases["team"]["session_id"])
        w.next_update = elapsed + 5
        return
    length = w.trail.length
    if scene.config.mode == "auto":
        dt = max(0, elapsed - w.elapsed)
        target = w.metres + dt * w.pace * (1 + 0.16 * sin((elapsed + w.phase) / 110))
        final = target >= length
    else:
        f = scene.leader / length
        final = scene.leader_finished or f >= 1
        gap = max(-length * 0.06, min(length * 0.06, w.offset))
        target = scene.leader + gap * min(1, f * 12, (1 - f) * 12)
        if final:
            target = length if f > 0.95 else scene.leader
    w.elapsed = elapsed
    if scene.config.dropout and not final:
        if w.rank % 6 == 5 and elapsed >= w.offline_at:
            if w.leases:
                scene.api.call(w.actor, "DELETE", w.leases["team"]["path"])
                w.leases.clear()
            w.resume = elapsed + uniform(25, 45)
            w.offline_at = w.resume + uniform(160, 300)
            return
        if w.rank % 6 == 4 and (elapsed + w.phase) % 480 < 60:
            target = w.metres
    target = min(length, max(w.metres, target))
    w.progress = target
    stamp = now()
    last = datetime.fromisoformat(w.points[-1]["time"]) if w.points else None
    w.paused = target == w.metres
    w.route_fraction = target / length
    point = w.trail.point
    segment = w.trail.segment
    start = w.metres
    if not w.points:
        last = max(scene.started, stamp - timedelta(milliseconds=100))
        w.points.append(dict(seq=0, leg=0, time=last.isoformat(), horizontal_accuracy_m=6, **w.trail.track_point(0)))
    if target > start:
        steps = min(1000, max(1, ceil((target - start) / max(12, length / 15000))))
        for i in range(1, steps + 1):
            m = start + (target - start) * i / steps
            leg = segment(m)
            seq = w.points[-1]["seq"] + 1 if leg == w.points[-1]["leg"] else 0
            w.points.append(
                dict(
                    seq=seq,
                    leg=leg,
                    time=(last + (stamp - last) * (i / steps)).isoformat(),
                    horizontal_accuracy_m=6,
                    **w.trail.track_point(m),
                )
            )
    w.metres = target
    for i, (fraction, title, note, photo) in w.milestones:
        if target + 1e-6 < fraction * length or any(e["index"] == i for e in w.events):
            continue
        t = max(0, min(1, (fraction * length - start) / max(0.0001, target - start)))
        w.events.append(
            dict(
                index=i,
                id=ident(w, f"mark-{i}"),
                title=title,
                note=note,
                photo=ident(w, f"photo-{i}") if photo else None,
                time=(last + (stamp - last) * t).isoformat(),
                **point(fraction * length),
            )
        )
    lease = scene.share(w, "team", point(target), stamp.isoformat())
    w.finished = final
    scene.remember(w.actor, f"activities/{w.activity}/live/")
    scene.api.broadcast(w, lease["session_id"])
    w.next_update = elapsed + (5 if final else lease["interval_seconds"])
