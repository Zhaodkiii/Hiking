from bisect import bisect_right
from itertools import accumulate, pairwise
from math import sin
from random import uniform
from uuid import uuid4

from hiking_routes.geometry import distance
from shapely.geometry import LineString, shape


class Trail:
    def __init__(self, title, line):
        self.title = title
        self.coords = list(line.coords)
        self.steps = list(accumulate((distance(a, b) for a, b in pairwise(self.coords)), initial=0))
        self.length = self.steps[-1]

    def nearest(self, point):
        """Project a WGS84 fix onto each leg using local metre scales."""
        from math import cos, radians

        x, y = point["lon"], point["lat"]
        scale = cos(radians(y))
        best, offset = float("inf"), 0
        for i, ((a, b), (c, d)) in enumerate(pairwise(self.coords)):
            dx, dy = (c - a) * scale, d - b
            vx, vy = (x - a) * scale, y - b
            t = min(1, max(0, (vx * dx + vy * dy) / max(dx * dx + dy * dy, 1e-24)))
            gap = (vx - t * dx) ** 2 + (vy - t * dy) ** 2
            if gap < best:
                best = gap
                offset = self.steps[i] + t * (self.steps[i + 1] - self.steps[i])
        return offset

    def point(self, offset):
        # Reverse at the endpoints, never teleport between disconnected legs.
        offset = self.length - abs(offset % (2 * self.length) - self.length)
        i = min(bisect_right(self.steps, offset), len(self.steps) - 1)
        ratio = (offset - self.steps[i - 1]) / max(1e-8, self.steps[i] - self.steps[i - 1])
        return dict(
            zip(("lon", "lat"), (a + (b - a) * ratio for a, b in zip(self.coords[i - 1], self.coords[i])))
        )


def trails(destination):
    area = shape(destination.active_boundary.geometry)
    result = []
    routes = (
        destination.routes.filter(status="published", published_version__isnull=False)
        .select_related("published_version")
        .order_by("pk")[:12]
    )
    for route in routes:
        version = route.published_version
        for segment in version.geometry["coordinates"]:
            if len(segment) < 2:
                continue
            line = LineString([p[:2] for p in segment]).intersection(area)
            for leg in getattr(line, "geoms", [line]):
                if leg.geom_type == "LineString" and not leg.is_empty:
                    trail = Trail(version.title, leg)
                    if trail.length >= 80:
                        result.append(trail)
    if result:
        return sorted(result, key=lambda t: -t.length)[:12]
    # An unpublished trail is never invented. Use a short local walk in the polygon.
    center = area.representative_point()
    radius = min(center.distance(area.boundary) * 0.8, 0.004)
    if not radius:
        raise ValueError("empty boundary")
    return [Trail("", LineString([(center.x - radius, center.y), (center.x + radius, center.y)]))]


class Walker:
    def __init__(self, actor, kind, trail, offset, pace, phase, team=None, rank=0):
        self.actor, self.kind, self.trail = actor, kind, trail
        self.offset, self.pace, self.phase = offset, pace, phase
        self.team, self.rank = team, rank
        self.activity = str(uuid4())
        self.points = []
        self.elapsed = self.metres = self.progress = self.next_update = 0
        self.paused = False
        self.leases = {}
        self.offline_at = uniform(180, 1700)
        self.resume = 0

    def advance(self, elapsed):
        dt = max(0, elapsed - self.elapsed)
        self.elapsed = elapsed
        self.paused = (elapsed + self.phase) % 750 < 80
        speed = self.pace * (1 + 0.16 * sin((elapsed + self.phase) / 110))
        if not self.paused:
            self.progress += dt * speed
            self.metres += dt * abs(speed)

    def move(self, elapsed, stamp):
        self.advance(elapsed)
        offset = self.offset + self.progress + self.rank * (9 + 3 * sin(elapsed / 140))
        if self.kind in ("visitor", "anonymous"):
            offset = self.offset + 12 * sin((elapsed + self.phase) / 70)
        point = self.trail.point(offset)
        if self.kind in ("hiker", "team"):
            self.points.append(dict(seq=len(self.points), time=stamp, horizontal_accuracy_m=6, **point))
        return point
