import CoreLocation
import XCTest
@testable import HikingApp

nonisolated final class RecordingPermissionsTests: XCTestCase {
    nonisolated private final class Locations: CLLocationManager {
        var grant: CLAuthorizationStatus = .notDetermined
        var requested = false
        override var authorizationStatus: CLAuthorizationStatus { grant }
        override var accuracyAuthorization: CLAccuracyAuthorization { .fullAccuracy }
        override func requestWhenInUseAuthorization() { requested = true }
        override func startUpdatingLocation() {}
        override func stopUpdatingLocation() {}
    }

    @MainActor func testGrantFromSettingsRequiresExplicitStart() {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = Locations()
        let session = HikingRecordingSession(locationManager: manager, storeDirectory: directory)
        session.setMapVisible(true)
        session.requestMapLocation()
        XCTAssertTrue(manager.requested)
        manager.grant = .denied
        session.locationManagerDidChangeAuthorization(manager)
        XCTAssertFalse(session.recordingPermissions.canStart)
        manager.grant = .authorizedWhenInUse
        session.locationManagerDidChangeAuthorization(manager)
        XCTAssertTrue(session.recordingPermissions.canStart)
        XCTAssertEqual(session.phase, .ready)
        session.start()
        XCTAssertEqual(session.phase, .recording)
        session.pause()
    }

    @MainActor func testMissingLocationAlwaysRequiresAction() {
        for location in [CLAuthorizationStatus.notDetermined, .denied, .restricted] {
            let permissions = RecordingPermissions(location: location, precise: true, liveActivities: true)
            XCTAssertFalse(permissions.canStart)
            XCTAssertTrue(permissions.needsReview(noticeSeen: true))
        }
    }

    @MainActor func testBothLocationGrantsAllowRecordingWithoutLiveActivities() {
        for location in [CLAuthorizationStatus.authorizedWhenInUse, .authorizedAlways] {
            for enabled: Bool? in [true, false, nil] {
                let permissions = RecordingPermissions(location: location, precise: true, liveActivities: enabled)
                XCTAssertTrue(permissions.canStart)
                XCTAssertEqual(permissions.needsReview(noticeSeen: false), enabled == false)
                XCTAssertFalse(permissions.needsReview(noticeSeen: true))
            }
        }
    }

    @MainActor func testReducedAccuracyWarnsWithoutBlocking() {
        let permissions = RecordingPermissions(location: .authorizedWhenInUse, precise: false, liveActivities: false)
        XCTAssertTrue(permissions.canStart)
        XCTAssertTrue(permissions.needsReview(noticeSeen: true))
    }
}
