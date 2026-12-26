import CoreLocation
import Foundation

/// WGS84 throughout. Keep distances and clipping consistent with geo-clip-v1.
private nonisolated struct Point: Equatable, Sendable {
    let x: Double
    let y: Double
    static let radius = 6_371_008.8
    static let radians = Double.pi / 180
    init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    init?(_ p: [Double]) {
        guard let c = HikingGeometry.coordinate(p) else { return nil }
        self.init(c.longitude, c.latitude)
    }
    static func - (a: Self, b: Self) -> Self { Self(a.x - b.x, a.y - b.y) }
    func cross(_ b: Self) -> Double { x * b.y - y * b.x }
    func moved(_ vector: Self, _ t: Double) -> Self { Self(x + t * vector.x, y + t * vector.y) }
    func distance(_ b: Self) -> Double {
        let lat = sin((b.y - y) * Self.radians / 2)
        let lon = sin((b.x - x) * Self.radians / 2)
        let a = lat * lat + cos(y * Self.radians) * cos(b.y * Self.radians) * lon * lon
        return 2 * Self.radius * asin(sqrt(min(1, a)))
    }
}

nonisolated struct SpatialBounds: Sendable {
    let west, east, south, north: Double

    fileprivate init(_ w: Double, _ e: Double, _ s: Double, _ n: Double) {
        west = w; east = e; south = s; north = n
    }

    fileprivate init?<Points: Sequence>(points: Points) where Points.Element == Point {
        var w = 180.0, s = 90.0, e = -180.0, n = -90.0
        for p in points {
            w = min(w, p.x); e = max(e, p.x); s = min(s, p.y); n = max(n, p.y)
        }
        guard w <= e else { return nil }
        self.init(w, e, s, n)
    }

    fileprivate init?(descriptor: HikingBoundaryObject) {
        guard let box = descriptor.bounds, box.count == 4, let a = Point(box), let b = Point(Array(box.suffix(2))),
              a.x <= b.x, a.y <= b.y else { return nil }
        self.init(a.x, b.x, a.y, b.y)
    }

    fileprivate func approximateDistance(_ p: Point) -> Double {
        let y = max(south, min(north, p.y))
        return [p.x, p.x-360, p.x+360].map { x in
            p.distance(Point(max(west, min(east, x)), y))
        }.min() ?? .infinity
    }

    init?(_ item: HikingDestination) throws {
        if let geo = item.geometry {
            let polygons = geo.polygons
            guard !polygons.isEmpty, polygons.allSatisfy({ !$0.isEmpty }),
                  polygons.joined().allSatisfy({ ring in
                      ring.count >= 4 && ring.first == ring.last && ring.allSatisfy { Point($0) != nil }
                  }), let box = Self(points: polygons.joined().joined().lazy.compactMap(Point.init)) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            self = box
        } else if let descriptor = item.boundaryObject {
            self = Self(descriptor: descriptor) ?? Self(-180, 180, -90, 90)
        } else if let center = item.center {
            self.init(center.longitude, center.longitude, center.latitude, center.latitude)
        } else { return nil }
    }

    fileprivate var center: Point { Point((west + east) / 2, (south + north) / 2) }
    fileprivate func covers(_ p: Point, strict: Bool = false) -> Bool {
        strict ? west < p.x && p.x < east && south < p.y && p.y < north
            : west <= p.x && p.x <= east && south <= p.y && p.y <= north
    }
}

private nonisolated struct Edge {
    let a, b, v: Point
    init(_ a: Point, _ b: Point) { self.a = a; self.b = b; v = b - a }
    func nearest(_ p: Point, cosLat: Double) -> Point {
        let d = p - a
        let factor = cosLat * cosLat
        let length = v.x * v.x * factor + v.y * v.y
        guard length > 0 else { return a }
        let t = (d.x * v.x * factor + d.y * v.y) / length
        return a.moved(v, max(0, min(1, t)))
    }

    // Parametric split positions, including overlap on a shared boundary.
    func split(on e: Edge, into values: inout [Double]) {
        guard max(a.x, b.x) >= min(e.a.x, e.b.x), min(a.x, b.x) <= max(e.a.x, e.b.x),
              max(a.y, b.y) >= min(e.a.y, e.b.y), min(a.y, b.y) <= max(e.a.y, e.b.y) else { return }
        let d = e.a - a
        let denominator = v.cross(e.v)
        if denominator == 0 {
            guard d.cross(v) == 0 else { return }
            for p in [e.a - a, e.b - a] {
                let t = abs(v.x) > abs(v.y) ? p.x / v.x : p.y / v.y
                if t >= 0 && t <= 1 { values.append(t) }
            }
        } else {
            let t = d.cross(e.v) / denominator, u = d.cross(v) / denominator
            if t >= 0 && t <= 1 && u >= 0 && u <= 1 { values.append(t) }
        }
    }
}

private nonisolated struct Area {
    let edges: [Edge]
    init(_ geometry: HikingGeometry) {
        edges = geometry.polygons.joined().flatMap { ring -> [Edge] in
            let points = ring.compactMap(Point.init)
            return zip(points, points.dropFirst()).compactMap { $0 == $1 ? nil : Edge($0, $1) }
        }
    }

    // Even-odd crossings include holes and disjoint multipolygons.
    func contains(_ p: Point, strict: Bool = false) -> Bool {
        var inside = false
        for edge in edges {
            let a = edge.a, b = edge.b
            guard min(a.y,b.y) <= p.y, p.y <= max(a.y,b.y) else { continue }
            if min(a.x,b.x) <= p.x, p.x <= max(a.x,b.x),
               abs((p - a).cross(edge.v)) <= 1e-12 * max(abs(edge.v.x), abs(edge.v.y)) { return !strict }
            if (a.y > p.y) != (b.y > p.y), p.x < a.x + (p.y - a.y) * edge.v.x / edge.v.y {
                inside.toggle()
            }
        }
        return inside
    }

    func distance(_ p: Point) -> Double {
        let factor = max(1e-9, cos(p.y * Point.radians))
        var nearest = Double.infinity
        for x in [p.x, p.x - 360, p.x + 360] {
            if abs(x) > 182 && abs(p.y) < 80 { continue }
            let q = Point(x, p.y)
            for edge in edges { nearest = min(nearest, q.distance(edge.nearest(q, cosLat: factor))) }
        }
        return nearest
    }

    func boxMatch(_ b: SpatialBounds) -> String? {
        let corners = [Point(b.west,b.south), Point(b.east,b.south), Point(b.east,b.north), Point(b.west,b.north)]
        if contains(b.center, strict: true) || corners.contains(where: { contains($0, strict: true) }) {
            return "intersects"
        }
        let sides = (0..<4).map { Edge(corners[$0], corners[($0+1)%4]) }
        var touch = false
        for edge in edges {
            if b.covers(edge.a, strict: true) { return "intersects" }
            var ts = [Double]()
            for side in sides { edge.split(on: side, into: &ts) }
            if !ts.isEmpty {
                touch = true
                let t = (ts.min()! + ts.max()!) / 2
                if b.covers(edge.a.moved(edge.v, t), strict: true) { return "intersects" }
            }
        }
        return touch ? "touch" : nil
    }

    func clippedMeters(_ edge: Edge) -> Double {
        var ts = [0.0, 1.0]
        for side in edges { edge.split(on: side, into: &ts) }
        ts.sort()
        var meters = 0.0
        for (lo, hi) in zip(ts, ts.dropFirst()) where hi > lo {
            if contains(edge.a.moved(edge.v, (lo + hi) / 2)) {
                meters += edge.a.moved(edge.v, lo).distance(edge.a.moved(edge.v, hi))
            }
        }
        return meters
    }
}

nonisolated struct SpatialRoomFilter {
    let bounds: SpatialBounds?
    private var point: Point?
    private var accuracy = 0.0
    private let field: String

    init?(_ query: [String:String]) {
        guard let key = ["near","bbox","q","destination_id"].first(where: { query[$0] != nil }),
              let raw = query[key] else { return nil }
        field = key
        let values = raw.split(separator: ",").compactMap { Double($0) }
        if key == "near" {
            guard values.count == 3, let p = Point(values), values[2].isFinite, values[2] > 0 else { return nil }
            point = p; accuracy = values[2]
            let dy = 20_000 / Point.radius / Point.radians
            let dx = dy / max(1e-9, cos((abs(p.y) + dy) * Point.radians))
            let wrap = abs(p.x) + dx >= 180
            bounds = SpatialBounds(wrap ? -180 : p.x - dx, wrap ? 180 : p.x + dx, p.y - dy, p.y + dy)
        } else if key == "bbox" {
            guard values.count == 4, let a = Point(values), let b = Point(Array(values.suffix(2))),
                  a.x < b.x, a.y < b.y else { return nil }
            bounds = SpatialBounds(a.x, b.x, a.y, b.y)
        } else { bounds = nil }
    }

    func match(_ item: HikingDestination) -> (kind: String, priority: Int, order: Double, distance: Double?)? {
        guard let bounds else { return (field, 0, 0, nil) }
        let area = item.geometry.map(Area.init)
        let approximate = item.boundaryObject.flatMap { SpatialBounds(descriptor: $0) }
        let center = item.center.map { Point($0.longitude, $0.latitude) }
        if let point {
            let contains = area?.contains(point) == true
            guard let distance = area?.distance(point) ?? approximate?.approximateDistance(point) ?? center?.distance(point), distance.isFinite,
                  contains || distance <= 20_000 else { return nil }
            let inside = contains && item.quality == "verified" && distance > accuracy + 8
            return (inside ? "inside" : "nearby", inside ? 0 : 1, distance, (distance * 10).rounded() / 10)
        }
        let order = center?.distance(bounds.center) ?? .infinity
        if let area {
            guard let kind = area.boxMatch(bounds) else { return nil }
            return (kind, kind == "touch" ? 1 : 0, order, nil)
        }
        if let b = approximate {
            guard b.west <= bounds.east, b.east >= bounds.west,
                  b.south <= bounds.north, b.north >= bounds.south else { return nil }
            return ("center", 2, order, nil)
        }
        guard let center, bounds.covers(center) else { return nil }
        return ("center", 2, order, nil)
    }
}

nonisolated struct SpatialTrack: Sendable {
    let bounds: SpatialBounds
    private let segments: [[Point]]

    init?(_ raw: [[[Double]]]) {
        let lines = raw.filter { !$0.isEmpty }
        let points = lines.map { $0.compactMap(Point.init) }
        guard zip(lines, points).allSatisfy({ $0.count == $1.count }),
              let box = SpatialBounds(points: points.joined()) else { return nil }
        bounds = box
        segments = points
    }

    @concurrent func match(_ items: [HikingDestination]) async -> HikingDestinationCandidates? {
        guard let start = segments.first?.first, let end = segments.last?.last else { return nil }
        var matches = [HikingDestinationCandidates.Match]()
        let edges = segments.flatMap { line -> [Edge] in
            zip(line, line.dropFirst()).compactMap { $0 == $1 ? nil : Edge($0, $1) }
        }
        let singletons = segments.compactMap { line in line.allSatisfy { $0 == line.first } ? line.first : nil }
        let total = edges.reduce(0.0) { $0 + $1.a.distance($1.b) }
        for item in items {
            guard let geo = item.geometry, item.activeBoundaryId != nil else { continue }
            let area = Area(geo)
            let startHit = area.contains(start), endHit = area.contains(end)
            var inside = 0.0
            for edge in edges {
                if Task.isCancelled { return nil }
                inside += area.clippedMeters(edge)
            }
            guard startHit || endHit || inside > 0 || singletons.contains(where: { area.contains($0) }) else { continue }
            let ratio = total > 0 ? min(1, inside / total) : nil
            matches.append(.init(destination: item, startHit: startHit, endHit: endHit,
                                 insideM: (inside*100).rounded()/100, coverageRatio: ratio))
        }
        matches.sort { lhs, rhs in
            if lhs.insideM != rhs.insideM { return lhs.insideM > rhs.insideM }
            let left = (lhs.startHit ? 1 : 0) + (lhs.endHit ? 1 : 0)
            let right = (rhs.startHit ? 1 : 0) + (rhs.endHit ? 1 : 0)
            return left == right ? lhs.id < rhs.id : left > right
        }
        var suggested: String?
        if let best = matches.first, best.destination.quality == "verified", total >= 500,
           (best.coverageRatio ?? 0) >= 0.6,
           (best.coverageRatio ?? 0) - (matches.dropFirst().first?.coverageRatio ?? 0) >= 0.2 { suggested = best.id }
        return .init(items: matches, suggestedDestinationId: suggested)
    }
}
