import MapKit

/// Distance to the nearest recorded leg. A pause between segments is never a navigable leg.
enum HikingRouteProximity {
    static func meters(from coordinate: CLLocationCoordinate2D, to segments: [[CLLocationCoordinate2D]]) -> Double? {
        let origin = MKMapPoint(coordinate)
        let world = MKMapRect.world.width
        func wrapped(_ x: Double) -> Double { x - (x / world).rounded() * world }
        var nearestSquared = Double.infinity
        for segment in segments {
            for (a, b) in zip(segment, segment.dropFirst()) {
                let start = MKMapPoint(a)
                let end = MKMapPoint(b)
                let ax = wrapped(start.x - origin.x)
                let ay = start.y - origin.y
                let dx = wrapped(end.x - start.x)
                let dy = end.y - start.y
                let lengthSquared = dx * dx + dy * dy
                let t = lengthSquared == 0 ? 0 : min(1, max(0, -(ax * dx + ay * dy) / lengthSquared))
                let x = ax + t * dx
                let y = ay + t * dy
                nearestSquared = min(nearestSquared, x * x + y * y)
            }
        }
        return nearestSquared.isFinite ? sqrt(nearestSquared) * MKMetersPerMapPointAtLatitude(coordinate.latitude) : nil
    }
}
