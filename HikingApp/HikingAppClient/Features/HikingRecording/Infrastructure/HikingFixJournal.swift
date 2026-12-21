import CoreLocation
import Foundation

/// Optional, bounded local diagnostics. No path under this folder is an OSS source.
nonisolated final class HikingFixJournal {
    private static let queue = DispatchQueue(label: "Hiking.FixJournal", qos: .utility)
    private static let slots = DispatchSemaphore(value: 8)
    private static let lifetime: TimeInterval = 24 * 60 * 60
    private let url: URL
    private let started = Date()
    private var sequence = 0
    private var dropped = 0

    init(directory: URL, activity: String) {
        url = Self.file(in: directory, activity: activity)
    }

    private static func file(in directory: URL, activity: String) -> URL {
        directory.appendingPathComponent("FixDiagnostics", isDirectory: true)
            .appendingPathComponent(activity).appendingPathExtension("jsonl")
    }

    static func clear(in directory: URL, activity: String) {
        guard UUID(uuidString: activity) != nil else { return }
        let url = file(in: directory, activity: activity)
        queue.async { try? FileManager.default.removeItem(at: url) }
    }

    static func prune(in directory: URL) {
        let folder = directory.appendingPathComponent("FixDiagnostics", isDirectory: true)
        queue.async {
            let urls = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])
            for url in urls ?? [] where url.pathExtension == "jsonl" {
                let created = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
                let remaining = lifetime + (created ?? .distantPast).timeIntervalSinceNow
                if remaining <= 0 {
                    try? FileManager.default.removeItem(at: url)
                } else {
                    queue.asyncAfter(deadline: .now() + min(lifetime, remaining)) {
                        try? FileManager.default.removeItem(at: url)
                    }
                }
            }
        }
    }

    struct Summary {
        var batches = 0
        var inputs = 0
        var failed = 0
        var dropped = 0
        var maxDelay: TimeInterval = 0
        var replayDistance = 0.0
        var replayAscent = 0.0
        var replayMoving = 0.0
        var replayCount = 0
    }

    // Recreate filtering without writing points or changing waypoint offsets.
    @MainActor private final class Replay {
        private var filter = HikingFixFilter()
        private var header = HikingTrackHeader(activity: "徒步")
        private var segment: Int?
        private var runStart: Date?
        private var count = 0

        func ingest(_ batch: Batch) {
            // One callback can itself cause a signal-recovery split. Replay the
            // full batch with its original state, and reset only at a resume.
            if batch.runStart.map({ $0 != runStart }) ?? (segment != batch.segment) {
                filter = HikingFixFilter()
                runStart = batch.runStart
                segment = batch.segment
            }
            var motion: [Date: HikingMotionEvidence] = [:]
            let locations = batch.samples.compactMap { sample -> CLLocation? in
                guard sample.timestamp.isFinite, sample.result != "timestamp",
                      sample.latitude.isFinite, sample.longitude.isFinite else { return nil }
                let date = Date(timeIntervalSince1970: sample.timestamp)
                motion[date] = sample.motion
                return CLLocation(coordinate: .init(latitude: sample.latitude, longitude: sample.longitude),
                                  altitude: sample.altitude, horizontalAccuracy: sample.horizontalAccuracy,
                                  verticalAccuracy: sample.verticalAccuracy, course: sample.course,
                                  courseAccuracy: sample.courseAccuracy, speed: sample.speed, speedAccuracy: sample.speedAccuracy,
                                  timestamp: date)
            }
            let accepted = filter.ingest(locations, from: .distantPast, now: batch.received, header: &header, motion: motion)
            count += accepted.fixes.count
        }

        func finish(_ summary: Summary) -> Summary {
            var result = summary
            result.replayDistance = header.distance
            result.replayAscent = header.ascent
            result.replayMoving = header.movingSeconds ?? 0
            result.replayCount = count
            return result
        }
    }

    /// Read one batch at a time without exposing raw positions to the UI.
    @concurrent static func summary(in directory: URL, activity: String) async throws -> Summary? {
        guard UUID(uuidString: activity) != nil else { return nil }
        let url = file(in: directory, activity: activity)
        // Recording writes asynchronously. Wait for already queued writes so an
        // immediate preview after finishing also sees the last GPS callback.
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        var result = Summary()
        let replay = await Replay()
        for try await line in url.lines {
            try Task.checkCancellation()
            let batch = try decoder.decode(Batch.self, from: Data(line.utf8))
            result.dropped = max(result.dropped, batch.dropped)
            if batch.outcome == "failed" { result.failed += 1 }
            if batch.outcome == "retried" { continue }
            await replay.ingest(batch)
            result.batches += 1
            result.inputs += batch.samples.count
            for point in batch.samples {
                let delay = batch.received.timeIntervalSince1970 - point.timestamp
                if delay.isFinite { result.maxDelay = max(result.maxDelay, delay) }
            }
        }
        return await replay.finish(result)
    }

    private struct Sample: Codable {
        let timestamp: TimeInterval
        let latitude, longitude, altitude, horizontalAccuracy, verticalAccuracy: Double
        let speed, speedAccuracy, course, courseAccuracy: Double
        let result: String
        let motion: HikingMotionEvidence?
    }

    private struct Batch: Codable {
        let version: Int
        let received: Date
        let runStart: Date?
        let sequence, segment, dropped: Int
        let outcome: String
        let samples: [Sample]
        let resolved: [String: String]
    }

    func record(_ samples: [CLLocation], decisions: [Double: String], segment: Int, outcome: String,
                at now: Date, motion: [Date: HikingMotionEvidence] = [:], runStart: Date? = nil) {
        guard now.timeIntervalSince(started) < Self.lifetime else { return }
        sequence += 1
        guard Self.slots.wait(timeout: .now()) == .success else {
            dropped += 1
            return
        }
        Self.queue.async { [url, sequence, dropped] in
            defer { Self.slots.signal() }
            let values = samples.map { fix in
                Sample(timestamp: fix.timestamp.timeIntervalSince1970, latitude: fix.coordinate.latitude,
                       longitude: fix.coordinate.longitude, altitude: fix.altitude, horizontalAccuracy: fix.horizontalAccuracy,
                       verticalAccuracy: fix.verticalAccuracy, speed: fix.speed, speedAccuracy: fix.speedAccuracy,
                       course: fix.course, courseAccuracy: fix.courseAccuracy,
                       result: decisions[fix.timestamp.timeIntervalSince1970] ?? "unknown", motion: motion[fix.timestamp])
            }
            let batch = Batch(version: 3, received: now, runStart: runStart, sequence: sequence, segment: segment, dropped: dropped,
                              outcome: outcome, samples: values,
                              resolved: Dictionary(uniqueKeysWithValues: decisions.map { (String($0.key), $0.value) }))
            do {
                let encoder = JSONEncoder()
                encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
                var data = try encoder.encode(batch)
                data.append(10)
                let manager = FileManager.default
                let folder = url.deletingLastPathComponent()
                try manager.createDirectory(at: folder, withIntermediateDirectories: true)
                if !manager.fileExists(atPath: url.path) {
                    try Data().write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                    Self.queue.asyncAfter(deadline: .now() + Self.lifetime) { try? FileManager.default.removeItem(at: url) }
                }
                let stream = try FileHandle(forWritingTo: url)
                defer { try? stream.close() }
                let offset = try stream.seekToEnd()
                guard offset + UInt64(data.count) <= 20 * 1024 * 1024 else { return }
                try stream.write(contentsOf: data)
            } catch {
                // An unavailable diagnostic sink must never stop GPS recording.
            }
        }
    }
}
