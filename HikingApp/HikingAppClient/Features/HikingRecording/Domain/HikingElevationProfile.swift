import CoreLocation

struct HikingElevationProfile {
    struct Sample {
        let distance: Double
        let altitude: Double
        let startsLine: Bool
    }
    private(set) var samples: [Sample] = []
    private(set) var distance = 0.0
    private var previous: CLLocation?
    private var previousSegment: Int?
    private var gap = true

    /// Rise over horizontal distance, using a continuous window of at least 30 m.
    var recentGrade: Double? {
        guard !gap, let end = samples.last, !end.startsLine else { return nil }
        for start in samples.dropLast().reversed() {
            let span = end.distance - start.distance
            if span >= 30 { return 100 * (end.altitude - start.altitude) / span }
            if start.startsLine { break }
        }
        return nil
    }

    mutating func append(_ point: CLLocation, segment: Int) {
        if let previous, previousSegment == segment {
            distance += point.distance(from: previous)
        } else {
            gap = true
        }
        previous = point
        previousSegment = segment
        guard (0...15).contains(point.verticalAccuracy), point.altitude.isFinite else {
            gap = true
            return
        }
        samples.append(Sample(distance: distance, altitude: point.altitude, startsLine: gap))
        gap = false
    }
}
