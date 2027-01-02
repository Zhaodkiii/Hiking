import MapKit

/// Only coordinates and display names are retained, never waypoints' notes or photos.
struct HikingReferenceMarker: Codable {
    let name: String
    private let latitude: Double
    private let longitude: Double

    init(_ name: String, at coordinate: CLLocationCoordinate2D) {
        self.name = name
        latitude = coordinate.latitude
        longitude = coordinate.longitude
    }

    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}

struct HikingReferencePath {
    enum Shape: String {
        case segmented = "分段", loop = "环线", open = "非环线"
    }

    static func shape(_ lines: [[CLLocationCoordinate2D]]) -> Shape {
        guard lines.count == 1, let first = lines.first?.first, let last = lines.first?.last else { return .segmented }
        return MKMapPoint(first).distance(to: MKMapPoint(last)) <= HikingReferenceDeviation.arrivalRadius ? .loop : .open
    }

    static func shapeLabel(_ lines: [[CLLocationCoordinate2D]]) -> String {
        shape(lines).rawValue
    }

    struct Progress {
        let along: Double
        let remaining: Double
        var fraction: Double { along / max(along + remaining, 0.001) }
        let marker: HikingReferenceMarker?
        let markerDistance: Double?
        let segmented: Bool
    }

    private struct Leg {
        let segment: Int
        let start: MKMapPoint
        let dx: Double
        let dy: Double
        let lengthSquared: Double
        let offset: Double
        let meters: Double
    }

    private struct Projection {
        let segment: Int
        let along: Double
        let distance: Double
    }

    // Skip entire runs outside the matching radius. A large GPX can contain
    // thousands of waypoints, so projecting every marker on every edge is too costly.
    private struct Bounds {
        let range: Range<Int>
        let rect: MKMapRect
    }
    private var bounds: [Bounds] = []
    private var legs: [Leg] = []
    private var lengths: [Int: Double] = [:]
    private var markers: [(HikingReferenceMarker, Projection)] = []

    nonisolated static func isUsable(_ lines: [[CLLocationCoordinate2D]]) -> Bool {
        lines.allSatisfy { $0.allSatisfy(CLLocationCoordinate2DIsValid) } && lines.contains { line in
            zip(line, line.dropFirst()).contains { $0.latitude != $1.latitude || $0.longitude != $1.longitude }
        }
    }

    static func oriented(_ lines: [[CLLocationCoordinate2D]], reversed: Bool) -> [[CLLocationCoordinate2D]] {
        reversed ? lines.reversed().map { Array($0.reversed()) } : lines
    }

    init(lines: [[CLLocationCoordinate2D]] = [], markers: [HikingReferenceMarker] = []) {
        for (segment, line) in lines.enumerated() {
            var offset = 0.0
            for (a, b) in zip(line, line.dropFirst()) {
                let start = MKMapPoint(a), end = MKMapPoint(b)
                let dx = Self.wrapped(end.x - start.x), dy = end.y - start.y
                let squared = dx * dx + dy * dy
                guard squared > 0 else { continue }
                let meters = start.distance(to: end)
                legs.append(Leg(segment: segment, start: start, dx: dx, dy: dy, lengthSquared: squared,
                                offset: offset, meters: meters))
                offset += meters
            }
            if offset > 0 { lengths[segment] = offset }
        }
        for first in stride(from: 0, to: legs.count, by: 64) {
            let range = first..<min(first + 64, legs.count)
            var rect = MKMapRect.null
            for edge in legs[range] {
                let x = min(edge.start.x, edge.start.x + edge.dx)
                let y = min(edge.start.y, edge.start.y + edge.dy)
                rect = rect.union(MKMapRect(x: x, y: y, width: abs(edge.dx), height: abs(edge.dy)))
            }
            bounds.append(Bounds(range: range, rect: rect))
        }
        for marker in markers where CLLocationCoordinate2DIsValid(marker.coordinate) && !marker.name.isEmpty {
            let result = match(marker.coordinate, tolerance: 4)
            if !result.ambiguous, let spot = result.closest, spot.distance <= 35 {
                self.markers.append((marker, spot))
            }
        }
        self.markers.sort { $0.1.along < $1.1.along }
    }

    private static func wrapped(_ x: Double) -> Double {
        x - (x / MKMapSize.world.width).rounded() * MKMapSize.world.width
    }

    /// Independent offsets prevent adding an imaginary connection across a recording pause.
    private func match(_ coordinate: CLLocationCoordinate2D, tolerance: Double) -> (closest: Projection?, ambiguous: Bool) {
        let point = MKMapPoint(coordinate)
        let scale = MKMetersPerMapPointAtLatitude(coordinate.latitude)
        var closest: Projection?
        var candidates = [Projection]()
        let radius = 65 / scale
        for block in bounds {
            let rect = block.rect
            guard abs(point.y - rect.midY) <= rect.height / 2 + radius,
                  abs(Self.wrapped(point.x - rect.midX)) <= rect.width / 2 + radius else { continue }
            for leg in legs[block.range] {
                let x = Self.wrapped(point.x - leg.start.x), y = point.y - leg.start.y
                let t = max(0, min(1, (x * leg.dx + y * leg.dy) / leg.lengthSquared))
                let distance = hypot(x - t * leg.dx, y - t * leg.dy) * scale
                guard distance <= 65 else { continue }
                let spot = Projection(segment: leg.segment, along: leg.offset + t * leg.meters, distance: distance)
                if distance < (closest?.distance ?? .infinity) { closest = spot }
                candidates.append(spot)
            }
        }
        guard let closest else { return (nil, false) }
        let ambiguous = candidates.contains {
            $0.distance <= closest.distance + tolerance &&
                ($0.segment != closest.segment || abs($0.along - closest.along) > max(40, tolerance * 3))
        }
        return (closest, ambiguous)
    }

    // Published marker mileage includes preceding segments, excluding gaps.
    func waypointMileage(at coordinate: CLLocationCoordinate2D) -> Double? {
        let result = match(coordinate, tolerance: 5)
        guard !result.ambiguous, let hit = result.closest else { return nil }
        return (0..<hit.segment).reduce(hit.along) { $0 + (lengths[$1] ?? 0) }
    }

    func isAmbiguous(at fix: CLLocation) -> Bool {
        match(fix.coordinate, tolerance: max(5, fix.horizontalAccuracy)).ambiguous
    }

    func progress(at fix: CLLocation) -> Progress? {
        guard (0...30).contains(fix.horizontalAccuracy) else { return nil }
        let result = match(fix.coordinate, tolerance: max(5, fix.horizontalAccuracy))
        guard !result.ambiguous, let here = result.closest, here.distance <= 35 + fix.horizontalAccuracy,
              let length = lengths[here.segment] else { return nil }
        let next = markers.first {
            $0.1.segment == here.segment && $0.1.along > here.along + max(3, fix.horizontalAccuracy)
        }
        return Progress(along: here.along, remaining: max(0, length - here.along), marker: next?.0,
                        markerDistance: next.map { $0.1.along - here.along }, segmented: lengths.count > 1)
    }
}
