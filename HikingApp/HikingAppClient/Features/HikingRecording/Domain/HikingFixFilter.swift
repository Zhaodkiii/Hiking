import CoreLocation
import Foundation

/// Per-segment decisions depend on sample timestamps, never on the callback rate.
/// The session commits a copy together with the row batch so retries are deterministic.
struct HikingFixFilter {
    struct Batch {
        var fixes: [(Int, CLLocation)] = []
        var reasons: [Int: String] = [:]
        var counts: [Int: [String: Int]] = [:]
        var decisions: [Double: String] = [:]

        mutating func note(_ point: CLLocation, _ reason: String, segment: Int) {
            decisions[point.timestamp.timeIntervalSince1970] = reason
            counts[segment, default: [:]][reason, default: 0] += 1
        }
    }

    private let firstReason: String
    private var seen: Date?
    private var trusted: Date?
    private var fast: [CLLocation] = []
    private var fastConfirmed = false
    private var corner: CLLocation?
    private(set) var previous: CLLocation?
    // Cumulative position in the exported segment, independent of the activity's
    // Core Location distance statistic. Only committed samples enter this filter.
    private(set) var photoOffsetMeters = 0.0
    private var altitude = HikingHeightAccumulator()
    private(set) var pendingCounts: [Int: [String: Int]] = [:]

    init(firstReason: String = "start") {
        self.firstReason = firstReason
    }

    mutating func ingest(_ points: [CLLocation], from start: Date, now: Date,
                         header: inout HikingTrackHeader) -> Batch {
        var batch = Batch()
        for point in points.sorted(by: { $0.timestamp < $1.timestamp }) {
            guard CLLocationCoordinate2DIsValid(point.coordinate),
                  (0...50).contains(point.horizontalAccuracy) else {
                batch.note(point, "accuracy", segment: header.segment)
                continue
            }
            guard point.timestamp >= start, point.timestamp.timeIntervalSince(now) <= 2,
                  seen.map({ point.timestamp > $0 }) ?? true else {
                batch.note(point, "timestamp", segment: header.segment)
                continue
            }
            seen = point.timestamp
            consider(point, header: &header, batch: &batch)
        }
        for (segment, counts) in batch.counts {
            for (key, count) in counts {
                pendingCounts[segment, default: [:]][key, default: 0] += count
            }
        }
        return batch
    }

    mutating func acknowledgeCounts() {
        pendingCounts.removeAll()
    }

    mutating func stop(segment: Int) {
        if corner != nil { pendingCounts[segment, default: [:]]["noise", default: 0] += 1 }
        corner = nil
        if !fast.isEmpty {
            pendingCounts[segment, default: [:]]["unconfirmed", default: 0] += fast.count
        }
        fast.removeAll()
    }

    private mutating func consider(_ point: CLLocation, header: inout HikingTrackHeader, batch: inout Batch) {
        guard let anchor = previous, let trusted else {
            batch.reasons[header.segment] = firstReason
            accept(point, header: &header, batch: &batch)
            return
        }
        let gap = point.timestamp.timeIntervalSince(trusted)
        let elapsed = point.timestamp.timeIntervalSince(anchor.timestamp)
        let distance = point.distance(from: anchor)
        let noise = max(3, min(12, min(anchor.horizontalAccuracy, point.horizontalAccuracy) / 2))
        if gap > 120 || (gap > 30 && distance > max(100, gap * 2)) {
            if let corner { batch.note(corner, "noise", segment: header.segment) }
            rejectCandidates(header.segment, batch: &batch)
            openSegment(point, header: &header, batch: &batch)
            return
        }

        // A long stationary period must not disguise a jump as a slow walk.
        let speed = distance / max(gap, min(5, elapsed))
        if speed >= 15 || !fast.isEmpty {
            if let corner { batch.note(corner, "noise", segment: header.segment) }
            corner = nil
            if fastConfirmed, gap <= 5, speed < 100, distance >= noise {
                accept(point, header: &header, batch: &batch)
                return
            }
            if let first = fast.first, let tail = fast.last {
                let step = point.distance(from: tail)
                let seconds = point.timestamp.timeIntervalSince(tail.timestamp)
                let returnsToAnchor = distance <= max(noise, elapsed * 4) && step > distance * 2
                if returnsToAnchor || seconds > 5 || step / seconds > 100 {
                    rejectCandidates(header.segment, batch: &batch)
                } else {
                    fast.append(point)
                    if fast.count == 3 || point.timestamp.timeIntervalSince(first.timestamp) >= 5 {
                        let path = fast
                        fast.removeAll()
                        let firstSpeed = first.distance(from: anchor) / first.timestamp.timeIntervalSince(anchor.timestamp)
                        let followingSpeed = point.distance(from: first) / point.timestamp.timeIntervalSince(first.timestamp)
                        if firstSpeed > 100 || firstSpeed > max(35, followingSpeed * 4) {
                            openSegment(first, header: &header, batch: &batch)
                        } else {
                            accept(first, header: &header, batch: &batch)
                        }
                        for fix in path.dropFirst() {
                            if fix.distance(from: previous ?? first) >= noise {
                                accept(fix, header: &header, batch: &batch)
                            } else {
                                batch.note(fix, "noise", segment: header.segment)
                            }
                        }
                        fastConfirmed = followingSpeed >= 12
                    } else {
                        batch.decisions[point.timestamp.timeIntervalSince1970] = "pending"
                    }
                    return
                }
            }
            if speed >= 15 {
                fastConfirmed = false
                fast = [point]
                batch.decisions[point.timestamp.timeIntervalSince1970] = "pending"
                return
            }
        }

        fastConfirmed = false
        self.trusted = point.timestamp
        if let bend = corner, bend.horizontalAccuracy <= 5,
           point.timestamp.timeIntervalSince(bend.timestamp) <= 5 {
            let incoming = bend.distance(from: anchor)
            let outgoing = point.distance(from: bend)
            // Preserve a supported turn or reversal below the ordinary sampling threshold.
            if incoming >= 2, outgoing >= 2, incoming + outgoing > distance * 1.3,
               bend.speed >= 0.5 || point.speed >= 0.5 {
                accept(bend, header: &header, batch: &batch)
                self.trusted = point.timestamp
            }
        }
        if let corner { batch.note(corner, "noise", segment: header.segment) }
        corner = nil
        let displacement = point.distance(from: previous ?? anchor)
        if displacement >= noise {
            accept(point, header: &header, batch: &batch)
        } else if displacement >= 2 && point.horizontalAccuracy <= 5 {
            corner = point
            batch.decisions[point.timestamp.timeIntervalSince1970] = "pending"
        } else {
            batch.note(point, "noise", segment: header.segment)
        }
    }

    private mutating func rejectCandidates(_ segment: Int, batch: inout Batch) {
        for fix in fast { batch.note(fix, "jump", segment: segment) }
        fast.removeAll()
        fastConfirmed = false
    }

    private mutating func openSegment(_ point: CLLocation, header: inout HikingTrackHeader, batch: inout Batch) {
        header.segment += 1
        batch.reasons[header.segment] = "signal_recovered"
        previous = nil
        altitude = HikingHeightAccumulator()
        accept(point, header: &header, batch: &batch)
    }

    private mutating func accept(_ point: CLLocation, header: inout HikingTrackHeader, batch: inout Batch) {
        if let previous {
            let radians = Double.pi / 180
            let a = previous.coordinate.latitude * radians
            let b = point.coordinate.latitude * radians
            let x = sin((b - a) / 2)
            let y = sin((point.coordinate.longitude * radians - previous.coordinate.longitude * radians) / 2)
            let chord = x * x + cos(a) * cos(b) * y * y
            photoOffsetMeters += 2 * 6_371_008.8 * asin(sqrt(min(1, chord)))
        } else {
            photoOffsetMeters = 0
        }
        HikingTrackMetrics.accumulate(point, previous: previous, height: &altitude, header: &header)
        previous = point
        trusted = point.timestamp
        corner = nil
        batch.fixes.append((header.segment, point))
        batch.note(point, "accepted", segment: header.segment)
    }
}

enum HikingTrackMetrics {
    static func accumulate(_ point: CLLocation, previous: CLLocation?, height: inout HikingHeightAccumulator,
                           header: inout HikingTrackHeader) {
        if let previous {
            let meters = point.distance(from: previous)
            header.distance += meters
            let seconds = point.timestamp.timeIntervalSince(previous.timestamp)
            if seconds >= 0.001, seconds <= 30, meters / seconds >= 0.3 {
                header.movingSeconds? += seconds
            }
        }
        height.add(point, header: &header)
    }
}

/// Apply a three-sample median before counting the confirmed portion of a slope.
/// Preserve two-point climbs provisionally, then replace them once a third point arrives.
struct HikingHeightAccumulator {
    private var older: Double?
    private var prior: Double?
    private var reference: Double?
    private var provisional = 0.0
    private var trend = 0

    mutating func add(_ point: CLLocation, header: inout HikingTrackHeader) {
        guard point.altitude.isFinite, (0...15).contains(point.verticalAccuracy) else {
            self = Self()
            return
        }
        let value = point.altitude
        defer { older = prior; prior = value }
        guard let prior, let reference else {
            self.reference = value
            return
        }
        header.ascent -= max(0, provisional)
        header.descent -= max(0, -provisional)
        provisional = 0
        let filtered: Double
        if let older {
            let reversing = trend == 1 ? prior > older && prior > value : prior < older && prior < value
            if reversing, abs(prior - older) <= 2, abs(value - prior) <= 2 {
                filtered = prior
            } else {
                filtered = [older, prior, value].sorted()[1]
            }
        } else {
            filtered = reference
        }
        var anchor = reference
        if abs(filtered - reference) >= 3 {
            header.ascent += max(0, filtered - reference)
            header.descent += max(0, reference - filtered)
            trend = filtered > reference ? 1 : -1
            anchor = filtered
        }
        self.reference = anchor
        if abs(value - anchor) >= 3 || (trend == 1 && value > anchor) || (trend == -1 && value < anchor) {
            provisional = value - anchor
            header.ascent += max(0, provisional)
            header.descent += max(0, -provisional)
        }
    }
}
