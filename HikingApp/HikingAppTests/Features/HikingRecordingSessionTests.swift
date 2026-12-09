import CoreLocation
import XCTest
@testable import HikingApp

nonisolated final class HikingRecordingSessionTests: XCTestCase {
    nonisolated private final class TestLocations: CLLocationManager {
        var permission = CLAuthorizationStatus.authorizedWhenInUse
        override var authorizationStatus: CLAuthorizationStatus { permission }
        override func startUpdatingLocation() {}
        override func stopUpdatingLocation() {}
    }

    @MainActor func testFilteringPausingRecoveryAndDeletion() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = TestLocations()
        let session = HikingRecordingSession(locationManager: manager, storeDirectory: directory)
        session.start()
        XCTAssertEqual(session.phase, .recording)

        let now = Date()
        func fix(_ latitude: Double, _ elevation: Double, _ offset: Double, accuracy: Double = 5) -> CLLocation {
            CLLocation(coordinate: .init(latitude: latitude, longitude: 114.17), altitude: elevation,
                       horizontalAccuracy: accuracy, verticalAccuracy: 2, timestamp: now.addingTimeInterval(offset))
        }
        session.locationManager(manager, didUpdateLocations: [
            fix(27.455, 1500, 0), fix(27.455, 1500, 0.1), fix(27.456, 1800, 0.2, accuracy: 200),
            fix(27.45508, 1505, 0.9)
        ])
        XCTAssertEqual(session.segments.map(\.count), [2])
        XCTAssertEqual(session.distanceMeters, 8.9, accuracy: 1)
        XCTAssertEqual(session.ascentMeters, 5)

        session.pause()
        session.locationManager(manager, didUpdateLocations: [fix(27.52, 999, 1.1)])
        XCTAssertEqual(session.segments.map(\.count), [2])

        let restored = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory)
        XCTAssertEqual(restored.phase, .paused)
        restored.resume()
        restored.locationManager(manager, didUpdateLocations: [fix(27.46, 1510, 1.8)])
        XCTAssertEqual(restored.segments.map(\.count), [2, 1])
        XCTAssertEqual(restored.distanceMeters, 8.9, accuracy: 1)
        restored.pause()
        restored.finish()
        let reloaded = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory)
        let saved = try XCTUnwrap(reloaded.records.first)
        XCTAssertEqual(saved.pointCount, 3)
        XCTAssertEqual(reloaded.segments(for: saved).map(\.count), [2, 1])
        reloaded.selectReference(saved)
        XCTAssertEqual(reloaded.referenceRecordID, saved.id)
        XCTAssertEqual(reloaded.referenceSegments.map(\.count), [2, 1])
        reloaded.start()
        reloaded.pause()
        let nextLaunch = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory)
        XCTAssertEqual(nextLaunch.referenceSegments.map(\.count), [2, 1])
        XCTAssertTrue(nextLaunch.delete(saved))
        XCTAssertNil(nextLaunch.referenceRecordID)
        XCTAssertTrue(nextLaunch.referenceSegments.isEmpty)
        XCTAssertTrue(nextLaunch.records.isEmpty)
        XCTAssertTrue(nextLaunch.segments(for: saved).isEmpty)
    }

    @MainActor func testPermissionDenialDoesNotCreateAnActivity() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = TestLocations()
        manager.permission = .denied
        let session = HikingRecordingSession(locationManager: manager, storeDirectory: directory)
        session.start()
        XCTAssertEqual(session.phase, .ready)
        XCTAssertNotNil(session.locationMessage)
        XCTAssertTrue(session.records.isEmpty)
    }
}
