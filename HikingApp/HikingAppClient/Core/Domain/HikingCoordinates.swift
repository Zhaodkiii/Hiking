import CoreLocation
import Foundation

nonisolated enum CoordinateSystem: String, Codable, Sendable {
    case wgs84
    case gcj02
}

/// MapKit's mainland road layer uses GCJ-02. Files, calculations and WGS84 tile overlays
/// always use the source coordinates. Never pass a display coordinate through this twice.
nonisolated enum HikingCoordinates {
    private static let boundary = Boundary()
    private static let converter = WGS84Convert()

    static func display(_ point: CLLocationCoordinate2D, mapInput: CoordinateSystem = .gcj02) -> CLLocationCoordinate2D {
        guard mapInput == .gcj02, boundary.contains(point) else { return point }
        return converter.wgs84ToGCJ02(wgs84Coordinate: point)
    }

    static func wgs84(_ point: CLLocationCoordinate2D, from source: CoordinateSystem) -> CLLocationCoordinate2D {
        guard source == .gcj02, boundary.contains(point) else { return point }
        // Correct the forward residual; a single offset subtraction can miss by several metres.
        var candidate = point
        for _ in 0..<5 {
            let mapped = converter.wgs84ToGCJ02(wgs84Coordinate: candidate)
            let dx = mapped.longitude - point.longitude
            let dy = mapped.latitude - point.latitude
            candidate.longitude -= dx
            candidate.latitude -= dy
            if max(abs(dx), abs(dy)) < 1e-9 { break }
        }
        return candidate
    }

    static func mapPoint(_ point: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        display(point)
    }

    static func fromMap(_ point: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        wgs84(point, from: .gcj02)
    }

    static func project(_ lines: [[CLLocationCoordinate2D]]) -> [[CLLocationCoordinate2D]] {
        var result: [[CLLocationCoordinate2D]] = []
        for line in lines where !line.isEmpty {
            var current: [CLLocationCoordinate2D] = []
            var previousInside: Bool?
            for point in line {
                let inside = boundary.contains(point)
                if let previousInside, previousInside != inside {
                    // Split the display copy only, avoiding a spurious jump at the datum change.
                    result.append(current)
                    current = []
                }
                current.append(inside ? converter.wgs84ToGCJ02(wgs84Coordinate: point) : point)
                previousInside = inside
            }
            result.append(current)
        }
        return result
    }

    /// DreamHua's GCJ02.json is [latitude, longitude]. Index its edges by latitude so
    /// each ray test only visits the small group of edges that could intersect it.
    private struct Boundary: Sendable {
        struct Edge: Sendable {
            let a: CLLocationCoordinate2D
            let b: CLLocationCoordinate2D
        }
        let buckets: [Int: [Edge]]
        init() {
            guard let url = Bundle.main.url(forResource: "GCJ02", withExtension: "json"),
                  let data = try? Data(contentsOf: url),
                  let rows = try? JSONDecoder().decode([[Double]].self, from: data),
                  rows.count >= 3, rows.allSatisfy({ $0.count == 2 && (-90...90).contains($0[0]) && (-180...180).contains($0[1]) })
            else { buckets = [:]; return }
            let points = rows.map { CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) }
            var index: [Int: [Edge]] = [:]
            for (i, a) in points.enumerated() {
                let b = points[(i + 1) % points.count]
                let low = Int(floor(min(a.latitude, b.latitude) * 10))
                let high = Int(floor(max(a.latitude, b.latitude) * 10))
                for band in low...high { index[band, default: []].append(Edge(a: a, b: b)) }
            }
            buckets = index
        }

        func contains(_ point: CLLocationCoordinate2D) -> Bool {
            guard CLLocationCoordinate2DIsValid(point),
                  let edges = buckets[Int(floor(point.latitude * 10))] else { return false }
            var inside = false
            for edge in edges {
                let a = edge.a, b = edge.b
                if a.latitude == point.latitude && a.longitude == point.longitude { return true }
                if a.latitude == b.latitude && a.latitude == point.latitude &&
                    (min(a.longitude, b.longitude)...max(a.longitude, b.longitude)).contains(point.longitude) { return true }
                guard (a.latitude < point.latitude) != (b.latitude < point.latitude) else { continue }
                let x = b.longitude + (point.latitude - b.latitude) * (a.longitude - b.longitude) / (a.latitude - b.latitude)
                if x == point.longitude { return true }
                if x > point.longitude { inside.toggle() }
            }
            return inside
        }
    }
}

/// Per-map cache. Array copy-on-write retains the exact input so an edit that keeps
/// the same length and endpoints invalidates the display copy too.
struct HikingProjectedLines {
    private var source: [[CLLocationCoordinate2D]] = []
    private(set) var lines: [[CLLocationCoordinate2D]] = []

    private var isRaw = false

    @discardableResult
    mutating func update(_ input: [[CLLocationCoordinate2D]], useWGS84: Bool = false) -> Bool {
        guard isRaw != useWGS84 || !source.elementsEqual(input, by: { a, b in
            a.elementsEqual(b, by: { $0.latitude == $1.latitude && $0.longitude == $1.longitude })
        }) else { return false }
        source = input
        isRaw = useWGS84
        lines = useWGS84 ? input : HikingCoordinates.project(input)
        return true
    }
}
