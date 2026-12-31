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
    private var drift = HikingDriftWindow()
    private var motionState = HikingMotionState()
    private var seen: Date?
    private var trusted: Date?
    private var fast: [CLLocation] = []
    private var fastConfirmed = false
    private var corner: CLLocation?
    private(set) var previous: CLLocation?
    // Cumulative position in the exported segment, independent of the activity's
    // Core Location distance statistic. Only committed samples enter this filter.
    private(set) var photoOffsetMeters = 0.0
    private var metrics = HikingSegmentMetrics()
    private(set) var pendingCounts: [Int: [String: Int]] = [:]

    init(firstReason: String = "start") {
        self.firstReason = firstReason
    }

    mutating func ingest(_ points: [CLLocation], from start: Date, now: Date,
                         header: inout HikingTrackHeader, motion: [Date: HikingMotionEvidence] = [:]) -> Batch {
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
            let (fix, moving) = motionState.update(motion[point.timestamp], at: point)
            consider(fix, moving: moving, header: &header, batch: &batch)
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

    private mutating func consider(_ point: CLLocation, moving: Bool?, header: inout HikingTrackHeader, batch: inout Batch) {
        guard let anchor = previous, let trusted else {
            _ = drift.suppress(point, moving: moving)
            batch.reasons[header.segment] = firstReason
            accept(point, header: &header, batch: &batch)
            return
        }
        let gap = point.timestamp.timeIntervalSince(trusted)
        let elapsed = point.timestamp.timeIntervalSince(anchor.timestamp)
        let distance = point.distance(from: anchor)
        let noise = max(3, min(12, min(anchor.horizontalAccuracy, point.horizontalAccuracy) / 2))
        if gap > 120 || metrics.elevation.isGap(seconds: gap, meters: distance) || (gap > 30 && distance > max(100, gap * 2)) {
            if let corner { batch.note(corner, "noise", segment: header.segment) }
            rejectCandidates(header.segment, batch: &batch)
            openSegment(point, header: &header, batch: &batch)
            return
        }

        // A long stationary period must not disguise a jump as a slow walk.
        let speed = distance / max(gap, min(5, elapsed))
        // Check shorter bursts too, but allow consistent running and cycling.
        let inconsistent = HikingTrackCleanup.conflictingSpeed(point, meters: distance, speed: speed)
        let suspect = speed >= 15 || (speed >= 4 && (distance >= 12 || inconsistent))
        if suspect || !fast.isEmpty {
            if let corner { batch.note(corner, "noise", segment: header.segment) }
            corner = nil
            if fastConfirmed, !inconsistent, gap <= 5, speed >= 12, speed < 100, distance >= noise {
                accept(point, header: &header, batch: &batch)
                return
            }
            if let first = fast.first, let tail = fast.last {
                let step = point.distance(from: tail)
                let seconds = point.timestamp.timeIntervalSince(tail.timestamp)
                let radius = first.distance(from: anchor)
                let returnsToAnchor = (distance <= max(noise, elapsed * 4) && step > distance * 2)
                    || (radius >= 12 && distance < radius * 0.65 && step >= radius * 0.4)
                if returnsToAnchor || seconds > 5 || step / seconds > 100 {
                    rejectCandidates(header.segment, batch: &batch)
                } else {
                    fast.append(point)
                    // A jump followed by a cluster or a retreat is not sustained travel.
                    let age = point.timestamp.timeIntervalSince(first.timestamp)
                    let pathLength = zip(fast, fast.dropFirst()).reduce(radius) {
                        $0 + $1.0.distance(from: $1.1)
                    }
                    let retreat = distance < pathLength * 0.75
                    let stalled = radius >= 12 && distance < radius * 1.2
                    if retreat || stalled, age < 8, fast.count < 12 {
                        batch.decisions[point.timestamp.timeIntervalSince1970] = "pending"
                        return
                    }
                    if fast.count >= 3 || age >= 5 {
                        let path = fast
                        fast.removeAll()
                        let firstSpeed = first.distance(from: anchor) / first.timestamp.timeIntervalSince(anchor.timestamp)
                        let followingSpeed = point.distance(from: first) / point.timestamp.timeIntervalSince(first.timestamp)
                        // On reacquisition a burst may contain more than one
                        // offset. Start at the last conflicting fix, avoiding a
                        // second phantom edge inside the new segment.
                        var restart: Int?
                        var prior = anchor
                        for (i, fix) in path.enumerated() {
                            let step = fix.distance(from: prior)
                            let rate = step / fix.timestamp.timeIntervalSince(prior.timestamp)
                            if HikingTrackCleanup.conflictingSpeed(fix, meters: step, speed: rate),
                               step >= 12, rate > max(8, followingSpeed * 1.5) || i > 0 {
                                restart = i
                            }
                            prior = fix
                        }
                        if let restart {
                            for fix in path.prefix(restart) { batch.note(fix, "jump", segment: header.segment) }
                            openSegment(path[restart], header: &header, batch: &batch)
                        } else if firstSpeed > 100 || firstSpeed > max(35, followingSpeed * 4) || stalled || retreat {
                            openSegment(first, header: &header, batch: &batch)
                        } else {
                            accept(first, header: &header, batch: &batch)
                        }
                        for fix in path.dropFirst((restart ?? 0) + 1) {
                            if fix.distance(from: previous ?? first) >= noise {
                                accept(fix, header: &header, batch: &batch)
                            } else {
                                batch.note(fix, "noise", segment: header.segment)
                            }
                        }
                        fastConfirmed = restart == nil && followingSpeed >= 12
                    } else {
                        batch.decisions[point.timestamp.timeIntervalSince1970] = "pending"
                    }
                    return
                }
            }
            if suspect {
                fastConfirmed = false
                fast = [point]
                batch.decisions[point.timestamp.timeIntervalSince1970] = "pending"
                return
            }
        }

        fastConfirmed = false
        self.trusted = point.timestamp
        if drift.suppress(point, moving: moving) {
            if let corner { batch.note(corner, "noise", segment: header.segment) }
            corner = nil
            batch.note(point, "noise", segment: header.segment)
            return
        }
        if let bend = corner, bend.horizontalAccuracy <= 5,
           point.timestamp.timeIntervalSince(bend.timestamp) <= 5 {
            let incoming = bend.distance(from: anchor)
            let outgoing = point.distance(from: bend)
            // Preserve a supported turn or reversal below the ordinary sampling threshold.
            if incoming >= 1.5, outgoing >= 1.5, incoming + outgoing > distance * 1.2,
               bend.speed >= 0.5 || point.speed >= 0.5 {
                accept(bend, header: &header, batch: &batch)
                self.trusted = point.timestamp
            }
        }
        if let corner { batch.note(corner, "noise", segment: header.segment) }
        corner = nil
        let displacement = point.distance(from: previous ?? anchor)
        // A slow, accurate fix supported by measured speed should not wait
        // indefinitely for three metres of horizontal progress on a steep slope.
        let slowStep = point.timestamp.timeIntervalSince(previous?.timestamp ?? anchor.timestamp)
        let supported = (6...15).contains(slowStep) && point.horizontalAccuracy <= 5
            && (0.15...0.6).contains(point.speed) && displacement >= 2
            && abs(displacement / slowStep - point.speed) <= 0.15
        if displacement >= noise || supported {
            accept(point, header: &header, batch: &batch)
        } else if displacement >= 1.5 && point.horizontalAccuracy <= 5 {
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
        metrics = HikingSegmentMetrics()
        drift = HikingDriftWindow()
        _ = drift.suppress(point)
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
        HikingTrackMetrics.accumulate(point, previous: previous, metrics: &metrics, header: &header)
        previous = point
        trusted = point.timestamp
        corner = nil
        batch.fixes.append((header.segment, point))
        batch.note(point, "accepted", segment: header.segment)
    }
}

enum HikingTrackMetrics {
    static func accumulate(_ point: CLLocation, previous: CLLocation?, metrics: inout HikingSegmentMetrics,
                           header: inout HikingTrackHeader) {
        if let previous {
            let meters = point.distance(from: previous)
            let seconds = point.timestamp.timeIntervalSince(previous.timestamp)
            if !metrics.elevation.isGap(seconds: seconds, meters: meters) {
                header.distance += meters
            }
            if metrics.isMoving(from: previous, to: point, meters: meters, seconds: seconds) {
                header.movingSeconds? += seconds
            }
        }
        let valid = (0...15).contains(point.verticalAccuracy)
        let change = metrics.elevation.add(valid ? point.altitude : nil, at: point.timestamp)
        header.ascent += change.up
        header.descent += change.down
    }
}

/// Reset at segment boundaries. Only use persisted fields so audit and recording agree.
struct HikingSegmentMetrics {
    private var earlier: CLLocation?
    var elevation = HikingHeightAccumulator()

    mutating func isMoving(from previous: CLLocation, to point: CLLocation,
                           meters: Double, seconds: Double) -> Bool {
        defer { earlier = (0.001...30).contains(seconds) ? previous : nil }
        guard (0.001...30).contains(seconds) else { return false }
        let speed = meters / seconds
        if speed >= 0.3 { return true }
        guard speed >= 0.15, let earlier else { return false }
        let window = point.timestamp.timeIntervalSince(earlier.timestamp)
        guard window > seconds, window <= 40 else { return false }
        let path = previous.distance(from: earlier) + meters
        let progress = point.distance(from: earlier)
        // A slow step needs sustained direction or a supported climb/descent.
        let slope = (0...15).contains(earlier.verticalAccuracy) && (0...15).contains(point.verticalAccuracy)
            && abs(point.altitude - earlier.altitude) >= 2
        return progress >= path * 0.75 && progress / window >= (slope ? 0.15 : 0.2)
    }
}

/// Count each slope to its extreme. Require a sustained reversal before changing direction.
nonisolated struct HikingHeightAccumulator {
    private var older: Double?
    private var prior: Double?
    private var extreme: Double?
    private var direction = 0
    private var provisional = 0.0

    private var lastTime: Date?
    private var smoothSamples = 0
    private var denseSamples = 0

    // A large gap in an otherwise continuous 1 Hz stream has no observed path.
    // Sparse trail files and short stationary displacements keep their normal geometry.
    func isGap(seconds: Double, meters: Double) -> Bool {
        denseSamples >= 15 && seconds > 30 && meters > 10
    }

    mutating func add(_ altitude: Double?, at date: Date?) -> (up: Double, down: Double) {
        if let lastTime, let date, (0.5...1.5).contains(date.timeIntervalSince(lastTime)) {
            denseSamples = min(30, denseSamples + 1)
        } else {
            denseSamples = max(0, denseSamples - 3)
        }
        guard let value = altitude, value.isFinite else {
            older = nil
            prior = nil
            extreme = nil
            direction = 0
            provisional = 0
            smoothSamples = 0
            lastTime = date
            return (0, 0)
        }
        // Discontinuous height sources (e.g. indoor positioning → GNSS)
        // can persist across several samples. Reset the local baseline without
        // crediting the vertical step as a climb or descent.
        if let lastTime, let date, let prior {
            let interval = date.timeIntervalSince(lastTime)
            if interval > 120 || (interval > 0 && interval <= 30 && abs(value - prior) >= max(12, interval * 0.8)) {
                older = nil
                self.prior = value
                extreme = value
                direction = 0
                provisional = 0
                smoothSamples = 0
                self.lastTime = date
                return (0, 0)
            }
        }
        defer { older = prior; prior = value; lastTime = date }
        guard let prior, let extreme else {
            self.extreme = value
            return (0, 0)
        }
        var up = -max(0, provisional)
        var down = -max(0, -provisional)
        provisional = 0
        if let older {
            // Only finely sampled, already smoothed barometric profiles support
            // a small reversal threshold. Noisy phone altitude needs more hysteresis.
            if let lastTime, let date, (0.5...1.5).contains(date.timeIntervalSince(lastTime)),
               abs(value - 2 * prior + older) <= 0.05 {
                smoothSamples = min(60, smoothSamples + 1)
            } else {
                smoothSamples = max(0, smoothSamples - 3)
            }
            // Preserve gradual summits, but reject isolated large vertical spikes.
            let smooth = abs(prior - older) <= 1 && abs(value - prior) <= 1
            let filtered = smooth ? prior : [older, prior, value].sorted()[1]
            let delta = filtered - extreme
            if abs(delta) >= (smoothSamples >= 15 ? 0.5 : 2.5) || delta * Double(direction) > 0 {
                up += max(0, delta)
                down += max(0, -delta)
                direction = delta > 0 ? 1 : -1
                self.extreme = filtered
            }
        }
        let tail = value - (self.extreme ?? extreme)
        if (older == nil && abs(tail) >= 3) || (tail * Double(direction) > 0 && abs(tail) <= 3) {
            provisional = tail
            up += max(0, tail)
            down += max(0, -tail)
        }
        return (up, down)
    }
}
nonisolated struct HikingMotionEvidence: Codable, Sendable {
    let steps: Int?
    let relativeAltitude: Double?
}

/// The pedometer is cumulative. A repeated value is only evidence of a stop
/// after a sustained interval. Missing or stale readings never imply a stop.
private nonisolated struct HikingMotionState {
    var steps: Int?
    var unchangedSince: Date?
    var lastSample: Date?
    var barometer: (time: Date, relative: Double, altitude: Double)?

    mutating func update(_ evidence: HikingMotionEvidence?, at point: CLLocation) -> (CLLocation, Bool?) {
        let now = point.timestamp
        guard let evidence else { self = Self(); return (point, nil) }
        if let lastSample, now.timeIntervalSince(lastSample) > 10 { self = Self() }
        lastSample = now
        var moving: Bool?
        if let count = evidence.steps, let steps, count >= steps {
            if count > steps { moving = true }
            else if let unchangedSince, now.timeIntervalSince(unchangedSince) >= 15 { moving = false }
        }
        if evidence.steps != steps { unchangedSince = now }
        steps = evidence.steps
        guard let relative = evidence.relativeAltitude, relative.isFinite,
              (0...15).contains(point.verticalAccuracy), point.altitude.isFinite else {
            barometer = nil
            return (point, moving)
        }
        var altitude = point.altitude
        if let prior = barometer {
            let delta = relative - prior.relative
            if abs(delta) <= max(2, now.timeIntervalSince(prior.time) * 1.5) {
                // Anchor pressure to GPS slowly. A multipath height jump must
                // not pull the entire barometric profile onto another floor.
                altitude = prior.altitude + delta
                let residual = point.altitude - altitude
                if abs(residual) < 8 { altitude += residual * 0.03 }
                if abs(delta) > 0.5 && moving == false { moving = nil }
            }
        }
        barometer = (now, relative, altitude)
        guard point.altitude != altitude else { return (point, moving) }
        return (CLLocation(coordinate: point.coordinate, altitude: altitude,
                           horizontalAccuracy: point.horizontalAccuracy, verticalAccuracy: point.verticalAccuracy,
                           course: point.course, courseAccuracy: point.courseAccuracy,
                           speed: point.speed, speedAccuracy: point.speedAccuracy, timestamp: now), moving)
    }
}

/// A bounded window of weak fixes. Require repeated reversals in a small area,
/// not just low speed: a slow climb or a single hairpin must remain intact.
private nonisolated struct HikingDriftWindow {
    private var samples: [CLLocation] = []
    private(set) var center: CLLocation?

    mutating func suppress(_ point: CLLocation, moving: Bool? = nil) -> Bool {
        // Missing steps alone never veto measured movement. With poor GPS
        // and a sustained zero count, require stronger speed evidence.
        let uncertain = moving == false && point.horizontalAccuracy > 10
        if moving == true || point.speed >= (uncertain ? 0.5 : 0.15) {
            self = Self()
            return false
        }
        if let center {
            if point.distance(from: center) <= 32 { return true }
            self = Self()
        }
        // A sudden switch between altitude sources starts a fresh cluster.
        if let prior = samples.last, abs(point.altitude - prior.altitude) > 10 { samples.removeAll() }
        if samples.count == 12 { samples.removeFirst() }
        samples.append(point)
        guard let first = samples.first else { return false }
        let elapsed = point.timestamp.timeIntervalSince(first.timestamp)
        if moving == false, point.distance(from: first) <= 25 { return true }
        guard samples.count >= 4, elapsed >= 12 else { return false }
        let radius = samples.map { $0.distance(from: first) }.max() ?? 0
        guard radius <= 32 else { return false }
        let path = zip(samples, samples.dropFirst()).reduce(0.0) { $0 + $1.0.distance(from: $1.1) }
        let poor = samples.allSatisfy { $0.horizontalAccuracy > 10 || $0.speed >= 0 }
        let flat = samples.allSatisfy { $0.verticalAccuracy >= 0 && abs($0.altitude - first.altitude) <= 0.2 }
        guard path >= max(15, radius * 2.2), point.distance(from: first) <= path * 0.30,
              poor || (flat && elapsed >= 30 && radius >= 6) else { return false }
        center = first
        return true
    }
}

/// Runs on already sampled, timestamp-ordered tracks. Never resample a valid
/// track. Preserve the original objects so optional GPX payloads survive.
nonisolated enum HikingTrackCleanup {
    static func conflictingSpeed(_ point: CLLocation, meters: Double, speed: Double) -> Bool {
        guard point.speed >= 0, meters >= 4 else { return false }
        return speed > max(4, point.speed + max(2, point.speedAccuracy * 2))
    }

    static func segments(_ points: [CLLocation]) throws -> [[CLLocation]] {
        guard let first = points.first else { return [] }
        var result: [[CLLocation]] = []
        var part = [first]
        var cadence = HikingHeightAccumulator()
        var drift = HikingDriftWindow()
        _ = drift.suppress(first)
        _ = cadence.add(first.altitude, at: first.timestamp)
        var index = 1
        while index < points.count {
            try Task.checkCancellation()
            let point = points[index]
            let anchor = part[part.count - 1]
            let seconds = point.timestamp.timeIntervalSince(anchor.timestamp)
            let distance = point.distance(from: anchor)
            let speed = distance / max(seconds, 0.001)
            let jump = conflictingSpeed(point, meters: distance, speed: speed)
            let interval = point.timestamp.timeIntervalSince(points[index - 1].timestamp)
            let gap = interval > 120 || cadence.isGap(seconds: interval, meters: distance)
                || (interval > 30 && distance > max(100, interval * 2))
            var split = gap
            if !gap, seconds > 0, seconds <= 5, jump || (distance >= 8 && speed > max(8, point.speed + 2)) {
                let candidates = points[(index + 1)..<min(points.count, index + 13)]
                    .prefix { $0.timestamp.timeIntervalSince(anchor.timestamp) <= 10 }
                if let returned = candidates.firstIndex(where: { $0.distance(from: anchor) <= max(3, distance * 0.55) }) {
                    index = returned
                    continue
                }
                if let next = candidates.first {
                    let nextMeters = next.distance(from: point)
                    let nextSpeed = nextMeters / max(0.001, next.timestamp.timeIntervalSince(point.timestamp))
                    if jump && conflictingSpeed(next, meters: nextMeters, speed: nextSpeed), nextMeters > distance * 2 {
                        index += 1
                        continue
                    }
                    // A persistent offset followed by ordinary walking is a
                    // reacquisition, not a sprint. Sustained travel stays intact.
                    split = distance >= 12 && speed > max(8, nextSpeed * 3)
                } else if jump && distance >= 12 { split = true }
            }
            if split {
                result.append(part)
                part = []
                drift = HikingDriftWindow()
                cadence = HikingHeightAccumulator()
            }
            let stationary = drift.suppress(point)
            if stationary, let center = drift.center {
                // The offline pass can also withdraw the lead-in to a
                // confirmed drift cluster. Keep its first observed position.
                while part.count > 1, let last = part.last, last.timestamp > center.timestamp {
                    part.removeLast()
                }
            }
            if !stationary || index == points.count - 1 {
                // Drift suppression may itself have removed several minutes
                // of samples; do not bridge that new gap on the first pass.
                if let last = part.last, point.timestamp.timeIntervalSince(last.timestamp) > 120 {
                    result.append(part)
                    part = []
                    cadence = HikingHeightAccumulator()
                }
                part.append(point)
                _ = cadence.add(point.altitude, at: point.timestamp)
            }
            index += 1
        }
        result.append(part)
        return result
    }
}

#if DEBUG
extension HikingFixFilter {
    // Accelerated fixes intentionally exceed the normal GPS speed and drift limits.
    mutating func playback(_ points: [CLLocation], breaks: Set<Int>, header: inout HikingTrackHeader) -> Batch {
        var batch = Batch()
        if previous == nil { batch.reasons[header.segment] = firstReason }
        for (index, point) in points.enumerated() {
            if breaks.contains(index) { openSegment(point, header: &header, batch: &batch) }
            else { accept(point, header: &header, batch: &batch) }
        }
        return batch
    }
}
#endif
