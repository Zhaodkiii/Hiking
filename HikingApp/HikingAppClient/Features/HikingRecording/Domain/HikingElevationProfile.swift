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
