import XCTest
import CoreMotion
import CoreLocation
@testable import HikingApp

nonisolated final class HikingMotionSamplerTests: XCTestCase {
    #if os(iOS) && !targetEnvironment(macCatalyst)
    @MainActor func testMotionDenialOffMainQueueDoesNotDeliverAltitude() async {
        let handler = HikingMotionSampler.altitudeHandler { _, _ in
            XCTFail("Denied motion access must not supply altitude")
        }
        await withCheckedContinuation { continuation in
            DispatchQueue(label: "test.motion.denial").async {
                handler(nil, NSError(domain: "CMErrorDomain", code: 105))
                continuation.resume()
            }
        }
        XCTAssertFalse(HikingMotionSampler.canStart(.notDetermined))
        XCTAssertFalse(HikingMotionSampler.canStart(.restricted))
        XCTAssertFalse(HikingMotionSampler.canStart(.denied))
        XCTAssertTrue(HikingMotionSampler.canStart(.authorized))
    }
    #endif

    @MainActor func testDelayedBatchUsesOnlyRecentSensorDataAtFixTime() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var timeline = HikingMotionTimeline(start: start)
        timeline.record(steps: 0, at: start)
        timeline.record(relativeAltitude: 0.4, at: start.addingTimeInterval(0.5))
        timeline.record(steps: 6, at: start.addingTimeInterval(5))
        timeline.record(relativeAltitude: 1.5, at: start.addingTimeInterval(5))
        XCTAssertNil(timeline.evidence(at: start.addingTimeInterval(-1)))
        XCTAssertNil(timeline.evidence(at: start)?.relativeAltitude)
        XCTAssertEqual(timeline.evidence(at: start)?.steps, 0)
        XCTAssertEqual(timeline.evidence(at: start.addingTimeInterval(1))?.relativeAltitude, 0.4)
        XCTAssertNil(timeline.evidence(at: start.addingTimeInterval(4)))
        XCTAssertEqual(timeline.evidence(at: start.addingTimeInterval(8))?.steps, 6)
        XCTAssertNil(timeline.evidence(at: start.addingTimeInterval(8))?.relativeAltitude)
    }

    @MainActor func testRejectsPreviousRunOutOfOrderAndUnavailableSamples() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var timeline = HikingMotionTimeline(start: start)
        timeline.record(steps: 2700, at: start.addingTimeInterval(-1))
        timeline.record(relativeAltitude: .nan, at: start)
        timeline.record(steps: -1, at: start)
        XCTAssertNil(timeline.evidence(at: start))
        timeline.record(steps: 5, at: start.addingTimeInterval(2))
        timeline.record(steps: 6, at: start.addingTimeInterval(1))
        timeline.record(steps: 2, at: start.addingTimeInterval(3))
        XCTAssertNil(timeline.evidence(at: start.addingTimeInterval(1)))
        XCTAssertEqual(timeline.evidence(at: start.addingTimeInterval(3))?.steps, 5)
        XCTAssertNil(timeline.evidence(at: start.addingTimeInterval(6)))
    }

    @MainActor func testLocalJournalReplaysBarometerEvidence() async throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID().uuidString
        let journal = HikingFixJournal(directory: dir, activity: id)
        let start = Date().addingTimeInterval(-60)
        var motion: [Date: HikingMotionEvidence] = [:]
        let samples = (0..<6).map { index -> CLLocation in
            let date = start.addingTimeInterval(Double(index * 4))
            motion[date] = HikingMotionEvidence(steps: index * 5, relativeAltitude: 0)
            return CLLocation(coordinate: .init(latitude: 0, longitude: Double(index) * 0.00004),
                              altitude: index < 3 ? 100 : 110, horizontalAccuracy: 3, verticalAccuracy: 2,
                              timestamp: date)
        }
        journal.record(samples, decisions: [:], segment: 0, outcome: "committed", at: Date(),
                       motion: motion, runStart: start)
        let result = try await HikingFixJournal.summary(in: dir, activity: id)
        XCTAssertEqual(result?.replayCount, 6)
        XCTAssertEqual(result?.replayAscent, 0)
    }
}
