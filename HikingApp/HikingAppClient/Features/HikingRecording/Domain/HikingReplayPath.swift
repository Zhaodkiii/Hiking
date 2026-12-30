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
    struct ProfilePoint: Sendable {
        let fraction: Double
        let height: Double
        let startsLine: Bool
    }
    let profile: [ProfilePoint]
    let parts: [[Vertex]]
    let length: Double
    let peak: Peak?
    let trimmed: Bool
    // Total at 1x, including the summit and the closing shot.
    var duration: Double { min(45, max(8, 6 + 4.15 * sqrt(length / 1000))) }
    var replayWalkDuration: Double { min(10.5, max(8, duration * 0.51)) }
    var summitFraction: Double? {
        guard let peak else { return nil }
        let fraction = peak.distance / length
        return (0.05...0.95).contains(fraction) ? fraction : nil
    }
    var summitHold: Double { summitFraction == nil ? 0 : 0.8 }
    var closingDuration: Double { 2.25 }
    private var motionDuration: Double { duration - closingDuration - summitHold }
    private(set) var timeFractions: [Double] = []

    // The automatic recap crosses the summit continuously. Preserve the original
    // scrub/hold semantics for callers using position(at:) and seconds(at:).
    func walkingProgress(at fraction: Double) -> Double {
        let time = min(1, max(0, fraction)) * motionDuration
        let cross = summitFraction.map { time >= seconds(at: $0) } ?? false
        return position(at: time + (cross ? summitHold : 0)).progress
    }

    func walkingFraction(at progress: Double) -> Double {
        let hold = progress > (summitFraction ?? 1) ? summitHold : 0
        return (seconds(at: progress) - hold) / motionDuration
    }

    // Invert the same time table for scrubbing so resuming never skips a section.
    func seconds(at progress: Double) -> Double {
        let index = min(1, max(0, progress)) * Double(timeFractions.count - 1)
        let lower = min(Int(index), timeFractions.count - 2)
        let fraction = timeFractions[lower] + (index - Double(lower)) * (timeFractions[lower + 1] - timeFractions[lower])
        let hold = progress > (summitFraction ?? 1) ? summitHold : 0
        return fraction * motionDuration + hold
    }

    func position(at seconds: Double) -> (progress: Double, summit: Bool) {
        var moving = seconds
        if let peak = summitFraction {
            let arrival = self.seconds(at: peak)
            if seconds >= arrival {
                if seconds < arrival + summitHold { return (peak, true) }
                moving -= summitHold
            }
        }
        if moving >= motionDuration { return (1, false) }
        let time = max(0, moving / motionDuration)
        var low = 0, high = timeFractions.count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if timeFractions[middle] <= time { low = middle } else { high = middle }
        }
        let t = (time - timeFractions[low]) / (timeFractions[high] - timeFractions[low])
        return ((Double(low) + t) / Double(timeFractions.count - 1), false)
    }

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
                if i.isMultiple(of: 1024), Task.isCancelled { return nil }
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
        var chart = [ProfilePoint]()
        let floor = pieces.lazy.flatMap { $0 }.compactMap(\.altitude).min() ?? 0
        let range = max(1, (highest?.altitude ?? floor) - floor)
        for line in pieces {
            var gap = true
            for (index, vertex) in line.enumerated() {
                guard let height = vertex.altitude else { gap = true; continue }
                let t = vertex.distance / distance
                // Preserve breaks, extrema and end points while bounding per-frame chart work.
                if !gap && index + 1 < line.count && line[index + 1].altitude != nil,
                   t - (chart.last?.fraction ?? 0) < 0.0015, height != highest?.altitude, height != floor { continue }
                chart.append(.init(fraction: t, height: (height - floor) / range, startsLine: gap))
                gap = false
            }
        }
        profile = chart
        parts = pieces
        length = distance
        peak = highest
        trimmed = start > 0 || end > 0

        // Allocate the fixed running time across climbs, the summit and easing at both ends.
        var times = [0.0]
        var total = 0.0
        let summit = summitFraction
        for i in 0..<320 {
            let fraction = (Double(i) + 0.5) / 320
            let slope = grade(at: fraction) ?? 0
            let climb = min(0.35, abs(slope) * (slope > 0 ? 0.009 : 0.004))
            let edge = min(fraction, 1 - fraction)
            let peakEase = summit.map { max(0, 1 - abs(fraction - $0) / 0.045) } ?? 0
            // Reserve time on both sides of bends, excluding discontinuous GPS segments.
            let a = frame(at: max(0, fraction - 0.012))
            let b = frame(at: min(1, fraction + 0.012))
            let bend = a.part == b.part ? (1 - cos((b.bearing - a.bearing) * .pi / 180)) * 0.42 : 0
            total += 1 + climb + 1.8 * exp(-edge * 45) + peakEase + bend
            times.append(total)
        }
        timeFractions = times.map { $0 / total }
    }

    /// Local grade over up to 60 m. Do not infer a slope across a recording break.
    /// Imported KMZ points have coordinates but no recorded odometer. Project
    /// onto a real segment, never across a GPS gap or onto a remote trail.
    func photoDistance(at coordinate: CLLocationCoordinate2D) -> Double? {
        let point = MKMapPoint(coordinate)
        var limit = pow(150 * MKMapPointsPerMeterAtLatitude(coordinate.latitude), 2)
        var result: Double?
        for part in parts {
            for (a, b) in zip(part, part.dropFirst()) {
                let start = MKMapPoint(a.coordinate), end = MKMapPoint(b.coordinate)
                let dx = end.x - start.x, dy = end.y - start.y
                let lengthSquared = dx * dx + dy * dy
                guard lengthSquared > 0 else { continue }
                let x = point.x - start.x, y = point.y - start.y
                let t = min(1, max(0, (x * dx + y * dy) / lengthSquared))
                let rx = x - t * dx, ry = y - t * dy
                let squared = rx * rx + ry * ry
                if squared < limit {
                    limit = squared
                    result = a.distance + (b.distance - a.distance) * t
                }
            }
        }
        return result
    }

    func grade(at progress: Double) -> Double? {
        let here = frame(at: progress)
        let line = parts[here.part]
        guard let start = line.first, let end = line.last, here.altitude != nil else { return nil }
        let a = max(start.distance + 0.0001, progress * length - 30)
        let b = min(end.distance - 0.0001, progress * length + 30)
        guard b - a >= 24, let low = frame(at: a / length).altitude,
              let high = frame(at: b / length).altitude else { return nil }
        let percent = 100 * (high - low) / (b - a)
        return abs(percent) <= 100 ? percent : nil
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
