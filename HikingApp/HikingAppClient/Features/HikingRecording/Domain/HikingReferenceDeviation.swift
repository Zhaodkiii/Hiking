import CoreLocation
import MapKit

struct HikingReferenceDeviation {
    enum Status: Equatable {
        case waiting, weakSignal, approaching(meters: Int), onRoute, offRoute(meters: Int)
    }

    private struct Edge {
        let start: MKMapPoint
        let dx: Double
        let dy: Double

        init(_ first: CLLocationCoordinate2D, _ second: CLLocationCoordinate2D) {
            start = MKMapPoint(first)
            let end = MKMapPoint(second)
            dx = HikingReferenceDeviation.wrapped(end.x - start.x)
            dy = end.y - start.y
        }

        func projection(of point: MKMapPoint) -> (squared: Double, point: MKMapPoint) {
            let x = HikingReferenceDeviation.wrapped(point.x - start.x)
            let y = point.y - start.y
            let lengthSquared = dx * dx + dy * dy
            let fraction = lengthSquared > 0 ? min(1, max(0, (x * dx + y * dy) / lengthSquared)) : 0
            let offsetX = x - fraction * dx
            let offsetY = y - fraction * dy
            return (offsetX * offsetX + offsetY * offsetY,
                    MKMapPoint(x: point.x - offsetX, y: point.y - offsetY))
        }
    }

    private let edges: [Edge]
    private var latest: Date?
    private var firstCandidate: Date?
    private var candidateCount = 0
    // Preserve arrival across pauses and signal gaps. Replacing the route creates a new monitor.
    static let arrivalRadius: Double = 35
    private(set) var nearest: CLLocationCoordinate2D?
    private var arrived = false
    private var outside = false
    private(set) var status: Status = .waiting

    init(segments: [[CLLocationCoordinate2D]] = []) {
        edges = segments.flatMap { line in zip(line, line.dropFirst()).map { Edge($0.0, $0.1) } }
    }

    var hasReference: Bool { !edges.isEmpty }

    mutating func resetObservations() {
        latest = nil
        resetCandidate()
        outside = false
        status = .waiting
    }

    mutating func observe(_ fix: CLLocation, now: Date, precise: Bool) {
        guard hasReference, now.timeIntervalSince(fix.timestamp) <= 12,
              fix.timestamp.timeIntervalSince(now) <= 2,
              latest.map({ fix.timestamp > $0 }) ?? true else { return }
        if let latest, fix.timestamp.timeIntervalSince(latest) > 12 { resetObservations() }
        latest = fix.timestamp
        guard precise, (0...30).contains(fix.horizontalAccuracy),
              CLLocationCoordinate2DIsValid(fix.coordinate) else {
            resetCandidate()
            status = .weakSignal
            return
        }

        let projection = closest(to: fix.coordinate)
        nearest = projection?.point.coordinate
        let meters = projection?.meters ?? .infinity
        guard meters.isFinite else { status = .weakSignal; return }
        if !arrived {
            guard meters <= Self.arrivalRadius else {
                status = .approaching(meters: Int(meters.rounded()))
                return
            }
            arrived = true
        }
        let candidate = outside ? meters <= Self.arrivalRadius : meters - fix.horizontalAccuracy >= 50
        if candidate {
            if firstCandidate == nil { firstCandidate = fix.timestamp }
            candidateCount += 1
            let time = fix.timestamp.timeIntervalSince(firstCandidate ?? fix.timestamp)
            if outside ? candidateCount >= 2 && time >= 4 : candidateCount >= 3 && time >= 8 {
                outside.toggle()
                resetCandidate()
            }
        } else {
            resetCandidate()
        }
        status = outside ? .offRoute(meters: Int((meters / 5).rounded()) * 5) : .onRoute
    }

    func distance(to coordinate: CLLocationCoordinate2D) -> CLLocationDistance {
        closest(to: coordinate)?.meters ?? .infinity
    }

    private func closest(to coordinate: CLLocationCoordinate2D) -> (meters: Double, point: MKMapPoint)? {
        let point = MKMapPoint(coordinate)
        guard let best = edges.lazy.map({ $0.projection(of: point) }).min(by: { $0.squared < $1.squared }) else { return nil }
        return (best.squared.squareRoot() * MKMetersPerMapPointAtLatitude(coordinate.latitude), best.point)
    }

    private mutating func resetCandidate() {
        firstCandidate = nil
        candidateCount = 0
    }

    private static func wrapped(_ difference: Double) -> Double {
        let width = MKMapSize.world.width
        if difference > width / 2 { return difference - width }
        if difference < -width / 2 { return difference + width }
        return difference
    }
}
