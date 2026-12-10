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

    @MainActor func testMapLocationAndPersistedTrackUseSameCoordinates() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = TestLocations()
        let session = HikingRecordingSession(locationManager: manager, storeDirectory: directory)
        session.start()

        let now = Date()
        let start = CLLocation(coordinate: .init(latitude: 27.456, longitude: 114.17), altitude: 800,
                               horizontalAccuracy: 3, verticalAccuracy: 4, timestamp: now)
        let end = CLLocation(coordinate: .init(latitude: 27.45604, longitude: 114.17003), altitude: 802,
                             horizontalAccuracy: 3, verticalAccuracy: 4, timestamp: now.addingTimeInterval(1))
        session.locationManager(manager, didUpdateLocations: [start, end])
        session.locationManager(manager, didUpdateLocations: [start])

        XCTAssertEqual(session.segments.first?.count, 2)
        let visibleFix = try HikingWaypointFix.validated(session.location, at: end.timestamp)
        XCTAssertEqual(visibleFix.coordinate.latitude, end.coordinate.latitude)
        XCTAssertEqual(visibleFix.coordinate.longitude, end.coordinate.longitude)
        try session.addWaypoint(title: "路口", note: "", symbol: "mappin", location: visibleFix, photo: nil)

        session.pause()
        let record = try XCTUnwrap(session.finish())
        let reopened = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory)
        let endpoint = try XCTUnwrap(reopened.segments(for: record).last?.last)
        let waypoint = try XCTUnwrap(reopened.waypoints(for: record).first)
        XCTAssertEqual(endpoint.latitude, end.coordinate.latitude)
        XCTAssertEqual(endpoint.longitude, end.coordinate.longitude)
        XCTAssertEqual(waypoint.coordinate.latitude, endpoint.latitude)
        XCTAssertEqual(waypoint.coordinate.longitude, endpoint.longitude)
    }

    func testWaypointFixRejectsStaleOrInaccurateMapLocations() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let coordinate = CLLocationCoordinate2D(latitude: 27.46, longitude: 114.18)
        func fix(age: TimeInterval, accuracy: Double) -> CLLocation {
            CLLocation(coordinate: coordinate, altitude: 800, horizontalAccuracy: accuracy,
                       verticalAccuracy: 4, timestamp: now.addingTimeInterval(-age))
        }

        let mapLocation = fix(age: 5, accuracy: 20)
        XCTAssertTrue(try HikingWaypointFix.validated(mapLocation, at: now) === mapLocation)
        XCTAssertThrowsError(try HikingWaypointFix.validated(nil, at: now))
        XCTAssertThrowsError(try HikingWaypointFix.validated(fix(age: 6, accuracy: 3), at: now))
        XCTAssertThrowsError(try HikingWaypointFix.validated(fix(age: -2, accuracy: 3), at: now))
        XCTAssertThrowsError(try HikingWaypointFix.validated(fix(age: 0, accuracy: 21), at: now))
        XCTAssertThrowsError(try HikingWaypointFix.validated(fix(age: 0, accuracy: -1), at: now))
    }

    @MainActor func testWaypointRecoveryPhotosAndDeletion() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory)
        let coordinate = CLLocationCoordinate2D(latitude: 27.46, longitude: 114.18)
        let location = CLLocation(coordinate: coordinate, altitude: 800, horizontalAccuracy: 3, verticalAccuracy: 4,
                                  timestamp: .now.addingTimeInterval(-180))
        let photo = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jAWQAAAAASUVORK5CYII="))
        XCTAssertThrowsError(try session.addWaypoint(title: "山脊", note: "", symbol: "flag", location: location, photo: nil))
        session.start()
        XCTAssertThrowsError(try session.addWaypoint(title: "坏照片", note: "", symbol: "", location: location, photo: Data([0])))
        XCTAssertTrue(session.waypoints.isEmpty)
        try session.addWaypoint(title: " 山脊 ", note: "西侧岔口", symbol: "flag.fill", location: location, photo: photo)
        session.pause()
        try session.addWaypoint(title: "水源", note: "", symbol: "drop", location: location, photo: nil)
        let restored = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory)
        XCTAssertEqual(restored.waypoints.map(\.title), ["山脊", "水源"])
        let marker = try XCTUnwrap(restored.waypoints.first)
        XCTAssertEqual(marker.coordinate.longitude, coordinate.longitude)
        XCTAssertEqual(marker.note, "西侧岔口")
        XCTAssertEqual(marker.symbol, "flag.fill")
        let url = try XCTUnwrap(marker.photoURL)
        XCTAssertEqual(try Data(contentsOf: url), photo)
        let record = try XCTUnwrap(restored.finish())
        XCTAssertTrue(restored.waypoints.isEmpty)
        XCTAssertEqual(restored.waypoints(for: record).map(\.id), session.waypoints.map(\.id))
        XCTAssertTrue(restored.delete(record))
        XCTAssertTrue(restored.waypoints(for: record).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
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
    @MainActor func testFinishFailureRetryAndDiscardEmptyRecording() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: root)
        session.start()
        session.pause()
        let store = try XCTUnwrap(session.store)
        try store.execute("CREATE TRIGGER fail_finish BEFORE UPDATE OF ended ON hike WHEN NEW.ended IS NOT NULL BEGIN SELECT RAISE(ABORT,'disk full'); END")
        XCTAssertNil(session.finish())
        XCTAssertEqual(session.phase, .paused)
        XCTAssertTrue(session.records.isEmpty)
        try store.execute("DROP TRIGGER fail_finish")
        let restored = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: root)
        let checkpoint = try XCTUnwrap(restored.recoveredCheckpoint)
        let saved = try XCTUnwrap(restored.finish(atLastCheckpoint: true))
        XCTAssertEqual(saved.endedAt, checkpoint)
        XCTAssertNil(saved.movingSeconds)
        XCTAssertFalse(saved.hasElevation)
        restored.start()
        restored.pause()
        XCTAssertTrue(restored.discardUntrackedActivity())
        XCTAssertEqual(restored.records.map(\.id), [saved.id])
        XCTAssertNil(try store.unfinished())
    }
    @MainActor func testActivityDestinationPersistsAndManualChoicesSurviveSuggestions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory)
        session.start()
        session.pause()
        let record = try XCTUnwrap(session.finish())
        let store = try XCTUnwrap(session.store)
        let suggestion = HikingActivityDestination(id: UUID().uuidString, name: "武功山", assignment: .auto)
        let manual = HikingActivityDestination(id: UUID().uuidString, name: "另一目的地")
        XCTAssertNil(try store.destination(for: record.id))
        try store.saveDestination(suggestion, for: record.id)
        try store.saveDestination(manual, for: record.id)
        let reopened = try HikingTrackStore(directory: directory)
        try reopened.saveDestination(suggestion, for: record.id)
        XCTAssertEqual(try reopened.destination(for: record.id), manual)
        try reopened.saveDestination(.skipped, for: record.id)
        try reopened.saveDestination(suggestion, for: record.id)
        XCTAssertEqual(try reopened.destination(for: record.id), .skipped)
        XCTAssertTrue(session.delete(record))
        XCTAssertNil(try reopened.destination(for: record.id))
    }

}
