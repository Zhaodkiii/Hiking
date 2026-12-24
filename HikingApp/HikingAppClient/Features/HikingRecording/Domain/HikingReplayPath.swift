import MapKit

/// Only visible edges leave the builder. Each part has its own MapKit stroke.
nonisolated struct HikingReplayPath: Sendable {
    struct Frame {
        let part: Int
        let coordinate: CLLocationCoordinate2D
        let bearing: Double
        let stroke: Double
        let altitude: Double?
    }
    struct Vertex: Sendable {
        let coordinate: CLLocationCoordinate2D
        let distance: Double
        let projected: Double
        let altitude: Double?
    }
    struct Peak: Sendable {
        let coordinate: CLLocationCoordinate2D
        let altitude: Double
        let distance: Double
    }
    let parts: [[Vertex]]
    let length: Double
    let peak: Peak?
    let trimmed: Bool
    var duration: Double { min(100, max(16, 12 + sqrt(length) * 0.55)) }

    init?(lines: [[CLLocationCoordinate2D]], heights: [[Double?]], start: Int = 0, end: Int = 0) {
        let low = Double(max(0, start))
        let high = end > 0 ? PublicationPath(lines).length - Double(end) : Double.infinity
        guard high > low else { return nil }
        var sourceDistance = 0.0, distance = 0.0
        var pieces = [[Vertex]]()
        var highest: Peak?
        for (lineIndex, line) in lines.enumerated() where line.count >= 2 {
            let samples = heights.indices.contains(lineIndex) && heights[lineIndex].count == line.count ? heights[lineIndex] : []
            var vertices = [Vertex]()
            for i in 1..<line.count {
                let a = line[i - 1], b = line[i]
                guard CLLocationCoordinate2DIsValid(a), CLLocationCoordinate2DIsValid(b),
                      abs(a.longitude - b.longitude) <= 180 else {
                    if vertices.count > 1 { pieces.append(vertices) }
                    vertices = []
                    continue
                }
                let meters = PublicationPath.meters(a, b)
                let from = sourceDistance
                sourceDistance += meters
                let left = max(low, from), right = min(high, sourceDistance)
                guard right > left, meters > 0 else { continue }
                func append(_ offset: Double) {
                    let t = (offset - from) / meters
                    let raw = CLLocationCoordinate2D(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                                     longitude: a.longitude + (b.longitude - a.longitude) * t)
                    let point = HikingCoordinates.mapPoint(raw)
                    var projected = 0.0
                    if let last = vertices.last {
                        let p = MKMapPoint(last.coordinate), q = MKMapPoint(point)
                        projected = last.projected + hypot(p.x - q.x, p.y - q.y)
                    }
                    // Cut boundaries have no measured elevation. Do not reuse a hidden summit.
                    let z = samples.isEmpty ? nil : offset == from ? samples[i-1] : offset == sourceDistance ? samples[i] : nil
                    let valid = z?.isFinite == true ? z : nil
                    vertices.append(Vertex(coordinate: point, distance: distance, projected: projected, altitude: valid))
                    if let valid, valid > (highest?.altitude ?? -.infinity) {
                        highest = Peak(coordinate: point, altitude: valid, distance: distance)
                    }
                }
                if vertices.isEmpty { append(left) }
                distance += right - left
                append(right)
            }
            if vertices.count > 1 { pieces.append(vertices) }
        }
        guard distance > 0, !pieces.isEmpty else { return nil }
        parts = pieces
        length = distance
        peak = highest
        trimmed = start > 0 || end > 0
    }

    func frame(at fraction: Double) -> Frame {
        let target = length * min(1, max(0, fraction))
        var lo = 0, hi = parts.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if parts[mid].last!.distance <= target { lo = mid + 1 } else { hi = mid }
        }
        let part = lo, line = parts[part]
        lo = 1
        hi = line.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if line[mid].distance < target { lo = mid + 1 } else { hi = mid }
        }
        let a = line[lo-1], b = line[lo]
        let t = (target - a.distance) / (b.distance - a.distance)
        let p = MKMapPoint(a.coordinate), q = MKMapPoint(b.coordinate)
        let position = MKMapPoint(x: p.x + (q.x-p.x)*t, y: p.y + (q.y-p.y)*t)
        let stroke = (a.projected + (b.projected-a.projected)*t) / max(1e-12, line.last!.projected)
        var altitude: Double?
        if let l = a.altitude, let r = b.altitude { altitude = l + t * (r - l) }
        else if t == 0 { altitude = a.altitude }
        else if t == 1 { altitude = b.altitude }
        return Frame(part: part, coordinate: position.coordinate, bearing: atan2(q.x-p.x,p.y-q.y)*180 / .pi,
                     stroke: stroke, altitude: altitude)
    }
}

extension HikingSavedRecord {
    func formattedPace(_ seconds: Int?) -> String {
        guard let seconds, seconds > 0, distanceMeters > 0 else { return "—" }
        return Duration.seconds(Int((Double(seconds) * 1000 / distanceMeters).rounded())).formatted(.time(pattern: .minuteSecond))
    }
}
