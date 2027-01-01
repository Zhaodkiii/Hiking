import UIKit
import CoreLocation
import XCTest
import SwiftUI
import zlib
@testable import HikingApp

nonisolated final class HikingRecordingSessionTests: XCTestCase {
    nonisolated private final class TestLocations: CLLocationManager {
        var permission = CLAuthorizationStatus.authorizedAlways
        override var authorizationStatus: CLAuthorizationStatus { permission }
        override var accuracyAuthorization: CLAccuracyAuthorization { .fullAccuracy }
        override func startUpdatingLocation() {}
        override func stopUpdatingLocation() {}
    }

    @MainActor func testMapEntryPreservesCurrentRecording() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory)
        let json = """
        {"id":"a","versionId":"a1","versionNo":1,"title":"山脊线","difficulty":"easy",
         "coverage":"complete","distanceM":800,"geometry":{"type":"MultiLineString","coordinates":[[[117,31],[117.01,31.01]]]}}
        """
        let full = try JSONDecoder().decode(HikingPublishedRoute.self, from: Data(json.utf8))
        var preview = full
        preview.geometry = nil
        try await session.prepareMapRecording(route: preview) { version in
            XCTAssertEqual(version, full.versionId)
            return full
        }
        XCTAssertEqual(session.mapReferenceID, full.versionId)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertNil(try session.store?.unfinished())
        let other = try JSONDecoder().decode(HikingPublishedRoute.self, from: Data(json.replacingOccurrences(of: "a1", with: "a2").utf8))
        do {
            try await session.prepareMapRecording(route: preview) { _ in other }
            XCTFail("A different route version must not replace the selected reference")
        } catch is TrackStoreError {}
        XCTAssertEqual(session.mapReferenceID, full.versionId)
        try await session.prepareMapRecording(route: nil) { _ in throw DestinationAPIError.response }
        XCTAssertNil(session.mapReferenceID)
        XCTAssertTrue(session.referenceSegments.isEmpty)
        XCTAssertTrue(session.selectPublishedReference(full))
        session.start()
        try await session.prepareMapRecording(route: nil) { _ in throw DestinationAPIError.response }
        XCTAssertEqual(session.phase, .recording)
        XCTAssertEqual(session.mapReferenceID, full.versionId)
        session.pause()
        try await session.prepareMapRecording(route: preview) { _ in throw DestinationAPIError.response }
        XCTAssertEqual(session.phase, .paused)
        XCTAssertEqual(session.mapReferenceID, full.versionId)
    }

    @MainActor func testTeamMapEntryPreparesPlanAndProtectsRunningTrack() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory)
        let plan = UUID().uuidString.lowercased()
        let version = UUID().uuidString.lowercased()
        let json = """
        {"id":"a","versionId":"\(version)","versionNo":1,"title":"环线","difficulty":"easy",
         "coverage":"complete","distanceM":800,"geometry":{"type":"MultiLineString","coordinates":[[[117,31],[117.01,31.01]]]}}
        """
        let route = try JSONDecoder().decode(HikingPublishedRoute.self, from: Data(json.utf8))
        try await session.prepareMapRecording(route: route, planID: plan) { _ in route }
        XCTAssertEqual(session.chatPlanID, plan)
        XCTAssertEqual(session.mapReferenceID, version)
        XCTAssertEqual(session.phase, .ready)
        session.start()
        try await session.prepareMapRecording(route: nil, planID: UUID().uuidString) { _ in throw DestinationAPIError.response }
        XCTAssertEqual(session.chatPlanID, plan)
        XCTAssertEqual(session.mapReferenceID, version)
        session.pause()
    }

    @MainActor func testFinishedTeamRecordKeepsPlanLink() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory)
        let id = UUID()
        XCTAssertTrue(session.prepareForPlan(.init(planID: id, versionID: nil), route: nil))
        session.start()
        XCTAssertNotNil(session.finish())
        let reopened = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory)
        XCTAssertEqual(reopened.records.first?.planID, id)
    }

    @MainActor func testOfflineWithoutBackupOwnsDraftAcrossSignOutAndRelaunch() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cloud = HikingActivityCloudSync(preferences: defaults)
        let session = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory)
        cloud.bind(nil, recording: session, offlineOwner: 11)
        session.start()
        cloud.bind(nil, recording: session, offlineOwner: 11)
        XCTAssertEqual(session.phase, .recording)
        cloud.bind(nil, recording: session)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertNil(try session.store?.unfinished())
        XCTAssertNil(session.finish())

        let reopened = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory)
        cloud.bind(nil, recording: reopened, offlineOwner: 22)
        XCTAssertEqual(reopened.phase, .ready)
        reopened.start()
        XCTAssertEqual(reopened.phase, .recording)
        let secondID = try XCTUnwrap(reopened.store?.unfinished()?.id)
        cloud.bind(nil, recording: reopened, offlineOwner: 11)
        XCTAssertEqual(reopened.phase, .paused)
        XCTAssertNotEqual(try reopened.store?.unfinished()?.id, secondID)
        XCTAssertTrue(reopened.consumeLaunchRecovery())
        let record = try XCTUnwrap(reopened.finish())
        let store = try XCTUnwrap(reopened.store)
        XCTAssertNil(try store.syncActivityState(recordID: record.id))
        XCTAssertEqual(cloud.pendingCount, 0)
        cloud.bind(nil, recording: reopened, offlineOwner: 22)
        XCTAssertTrue(reopened.records.isEmpty)
        XCTAssertEqual(reopened.phase, .paused)
        XCTAssertEqual(reopened.finish()?.id, secondID)
        XCTAssertThrowsError(try reopened.review(for: record))
        XCTAssertThrowsError(try reopened.saveReview(.init(rating: 3), for: record))
        XCTAssertThrowsError(try store.claimActivityForSync(record.id, ownerID: 22))
        XCTAssertThrowsError(try store.delete(record.id))
        cloud.bind(nil, recording: reopened, offlineOwner: 11)
        XCTAssertEqual(reopened.records.map(\.id), [record.id])
    }

    @MainActor func testUpgradeRecoversLegacySyncOwnerAndKeepsOneDraftPerAccount() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacy = HikingTrackHeader(activity: "旧草稿")
        let guest = HikingTrackHeader(activity: "游客")
        do {
            let store = try HikingTrackStore(directory: directory)
            try store.execute("DROP INDEX one_open_hike_per_owner")
            try store.execute("CREATE UNIQUE INDEX one_open_hike ON hike ((1)) WHERE ended IS NULL")
            try store.activateSyncOwner(23, includeExisting: false)
            try store.save(legacy)
        }
        let store = try HikingTrackStore(directory: directory)
        XCTAssertNil(try store.unfinished())
        try store.save(guest)
        XCTAssertThrowsError(try store.save(HikingTrackHeader(activity: "另一次游客记录")))
        store.setCloudVisibility(owner: 23)
        XCTAssertEqual(try store.unfinished()?.id, legacy.id)
        XCTAssertThrowsError(try store.save(HikingTrackHeader(activity: "另一条记录")))
        let reopened = try HikingTrackStore(directory: directory)
        XCTAssertEqual(try reopened.unfinished()?.id, guest.id)
        reopened.setCloudVisibility(owner: 23)
        XCTAssertEqual(try reopened.unfinished()?.id, legacy.id)
    }

    @MainActor func testOfflinePendingCountTracksOnlyBoundAccount() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "hiking.activityCloudSync.enabled.11")
        let cloud = HikingActivityCloudSync(preferences: defaults)
        let session = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory)
        cloud.bind(nil, recording: session, offlineOwner: 11)
        session.start()
        XCTAssertEqual(cloud.pendingCount, 0)
        _ = try XCTUnwrap(session.finish())
        XCTAssertEqual(cloud.pendingCount, 1)
        XCTAssertFalse(cloud.isWorking)
        cloud.bind(nil, recording: session)
        XCTAssertEqual(cloud.pendingCount, 0)
        cloud.bind(nil, recording: session, offlineOwner: 22)
        XCTAssertEqual(cloud.pendingCount, 0)
        cloud.bind(nil, recording: session, offlineOwner: 11)
        XCTAssertEqual(cloud.pendingCount, 1)
    }

    @MainActor func testDrawerFollowsSuccessfulPhaseTransitions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = TestLocations()
        let session = HikingRecordingSession(locationManager: manager, storeDirectory: directory)
        XCTAssertEqual(HikingDrawer.preferred(for: session.phase), .fraction(0.30))
        manager.permission = .denied
        session.start()
        XCTAssertEqual(HikingDrawer.preferred(for: session.phase), HikingDrawer.standard)
        manager.permission = .authorizedAlways
        session.start()
        XCTAssertEqual(HikingDrawer.preferred(for: session.phase), HikingDrawer.mini)
        session.pause()
        XCTAssertEqual(HikingDrawer.preferred(for: session.phase), HikingDrawer.standard)
        XCTAssertEqual(try session.store?.unfinished()?.pauseReason, .user)
        session.resume()
        XCTAssertNil(try session.store?.unfinished()?.pauseReason)
        XCTAssertEqual(HikingDrawer.preferred(for: session.phase), HikingDrawer.mini)
        manager.permission = .denied
        session.locationManagerDidChangeAuthorization(manager)
        XCTAssertEqual(try session.store?.unfinished()?.pauseReason, .permissionDenied)
        XCTAssertNotNil(session.finish())
        XCTAssertEqual(HikingDrawer.preferred(for: session.phase), HikingDrawer.standard)
        XCTAssertFalse(HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory).consumeLaunchRecovery())
    }

    @MainActor func testInterruptedRecordingRestoresOnlyCommittedProgressAndResumesInNewSegment() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try HikingTrackStore(directory: directory)
        let old = Date().addingTimeInterval(-86400)
        let header = HikingTrackHeader(activity: "徒步", startedAt: old, seconds: 90, distance: 123, ascent: 8)
        let first = CLLocation(coordinate: .init(latitude: 32, longitude: 119), altitude: 2,
                               horizontalAccuracy: 5, verticalAccuracy: 3, timestamp: old)
        try store.save(header, fixes: [(0, first)], segmentReasons: [0: "start"])
        try store.execute("UPDATE hike SET checkpoint_at=started+seconds")
        let manager = TestLocations()
        let session = HikingRecordingSession(locationManager: manager, storeDirectory: directory, backgroundWrites: true)
        XCTAssertEqual(session.phase, .paused)
        XCTAssertEqual(HikingDrawer.preferred(for: session.phase), HikingDrawer.standard)
        XCTAssertEqual(session.pauseReason, .interrupted)
        XCTAssertEqual(try store.unfinished()?.pauseReason, .interrupted)
        XCTAssertEqual(session.recoveredCheckpoint?.timeIntervalSince1970 ?? 0, old.timeIntervalSince1970 + 90, accuracy: 0.001)
        XCTAssertTrue(session.consumeLaunchRecovery())
        XCTAssertFalse(session.consumeLaunchRecovery())
        let point = CLLocation(latitude: 33, longitude: 120)
        session.locationManager(manager, didUpdateLocations: [point])
        XCTAssertEqual(session.segments.map(\.count), [1])
        session.resume()
        session.locationManager(manager, didUpdateLocations: [CLLocation(latitude: 33, longitude: 120)])
        session.pause()
        XCTAssertEqual(session.segments.map(\.count), [1, 1])
        XCTAssertEqual(session.seconds, 90, accuracy: 1)
        XCTAssertEqual(session.distanceMeters, 123)
        XCTAssertEqual(session.ascentMeters, 8)
        var reason = ""
        try store.query("SELECT start_reason FROM hike_segment WHERE segment=1") {
            reason = HikingTrackStore.text($0, 0)
        }
        XCTAssertEqual(reason, "app_recovered")
        XCTAssertEqual(session.finish()?.id, header.id)
        XCTAssertNil(try store.unfinished())
    }

    @MainActor func testRecoveryRespectsOwnerAndDoesNotReopenAfterManualDismissal() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory)
        let store = try XCTUnwrap(session.store)
        store.setCloudVisibility(owner: 42)
        try store.activateSyncOwner(42, includeExisting: false)
        session.start()
        session.pause()
        let restored = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory)
        XCTAssertEqual(restored.phase, .ready)
        restored.bindActivityOwner(43)
        XCTAssertFalse(restored.consumeLaunchRecovery())
        restored.resume()
        XCTAssertEqual(restored.phase, .ready)
        XCTAssertNil(restored.finish())
        restored.bindActivityOwner(42)
        XCTAssertEqual(restored.pauseReason, .user)
        XCTAssertTrue(restored.consumeLaunchRecovery())
        restored.dismissLaunchRecovery()
        XCTAssertFalse(restored.consumeLaunchRecovery())
        let checkpoint = try XCTUnwrap(restored.recoveredCheckpoint)
        XCTAssertEqual(restored.finish()?.endedAt, checkpoint)
    }

    @MainActor func testFinishDirectlyFromRecordingDrainsWriterAndCommitsOnce() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = TestLocations()
        let session = HikingRecordingSession(locationManager: manager, storeDirectory: directory, backgroundWrites: true)
        session.start()
        let id = try XCTUnwrap(session.store?.unfinished()?.id)
        let now = Date()
        for i in 0..<2 {
            let fix = CLLocation(coordinate: .init(latitude: 32 + Double(i) * 0.00006, longitude: 119),
                                 altitude: 10, horizontalAccuracy: 2, verticalAccuracy: 3,
                                 timestamp: now.addingTimeInterval(Double(i)))
            session.locationManager(manager, didUpdateLocations: [fix])
        }
        var syncCount = 0
        session.activitySyncDidChange = { syncCount += 1 }
        XCTAssertEqual(session.phase, .recording)
        let saved = try XCTUnwrap(session.finish())
        XCTAssertEqual(saved.id, id)
        XCTAssertEqual(saved.pointCount, 2)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertNil(session.finish())
        XCTAssertEqual(syncCount, 1)
        let reopened = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory)
        XCTAssertEqual(reopened.records.map(\.id), [id])
        XCTAssertEqual(reopened.segments(for: saved).first?.count, 2)
        XCTAssertNil(try reopened.store?.unfinished())
        XCTAssertNil(try reopened.store?.review(for: id, draft: false))
    }

    @MainActor func testFinishWithoutTrackRetainsMarkerAndRetriesFailedCommit() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory)
        session.start()
        let store = try XCTUnwrap(session.store)
        let id = try XCTUnwrap(store.unfinished()?.id)
        try session.addWaypoint(title: "集合", note: "", symbol: "mappin",
                                location: CLLocation(latitude: 31.8, longitude: 117.2), photo: nil)
        try store.execute("CREATE TRIGGER block_end BEFORE UPDATE OF ended ON hike WHEN NEW.ended IS NOT NULL BEGIN SELECT RAISE(ABORT,'full'); END")
        var syncCount = 0
        session.activitySyncDidChange = { syncCount += 1 }
        XCTAssertNil(session.finish())
        XCTAssertEqual(session.phase, .paused)
        XCTAssertEqual(session.pauseReason, .storageError)
        XCTAssertEqual(try store.unfinished()?.id, id)
        XCTAssertTrue(session.records.isEmpty)
        XCTAssertEqual(syncCount, 0)
        try store.execute("DROP TRIGGER block_end")
        let saved = try XCTUnwrap(session.finish())
        XCTAssertEqual(saved.id, id)
        XCTAssertEqual(saved.pointCount, 0)
        XCTAssertEqual(try store.waypoints(for: id).map(\.title), ["集合"])
        XCTAssertEqual(syncCount, 1)
        XCTAssertNil(try store.unfinished())
    }

    @MainActor func testPauseFlushesQueuedLocationsBeforeSaving() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = TestLocations()
        let session = HikingRecordingSession(locationManager: manager, storeDirectory: directory, backgroundWrites: true)
        session.start()
        let now = Date()
        for index in 0..<2 {
            let point = CLLocation(coordinate: .init(latitude: 32 + Double(index) * 0.00006, longitude: 119),
                                   altitude: 10, horizontalAccuracy: 2, verticalAccuracy: 3,
                                   timestamp: now.addingTimeInterval(Double(index)))
            session.locationManager(manager, didUpdateLocations: [point])
        }
        session.pause()
        session.finish()
        let reopened = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory)
        let record = try XCTUnwrap(reopened.records.first)
        XCTAssertEqual(record.pointCount, 2)
        XCTAssertEqual(reopened.segments(for: record).first?.count, 2)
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

        let mapLocation = fix(age: 5, accuracy: 100)
        XCTAssertTrue(try HikingWaypointFix.validated(mapLocation, at: now) === mapLocation)
        XCTAssertThrowsError(try HikingWaypointFix.validated(nil, at: now))
        XCTAssertThrowsError(try HikingWaypointFix.validated(fix(age: 6, accuracy: 3), at: now))
        XCTAssertThrowsError(try HikingWaypointFix.validated(fix(age: -2, accuracy: 3), at: now))
        XCTAssertThrowsError(try HikingWaypointFix.validated(fix(age: 0, accuracy: 100.1), at: now)) { error in
            XCTAssertTrue(error.localizedDescription.contains((L10n.usesChinese ? "100 米" : "100 m")))
        }
        XCTAssertThrowsError(try HikingWaypointFix.validated(fix(age: 0, accuracy: -1), at: now))
    }

    @MainActor func testUnlocatedPhotoSavedDuringPauseStaysInAlbumWithoutCreatingMarker() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory)
        session.start()
        session.pause()
        var wakes = 0
        session.livePhotoDidSave = { wakes += 1 }
        let photo = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 12, height: 12))
            .image { _ in }.jpegData(compressionQuality: 0.8))
        let shutter = try XCTUnwrap(session.photoCapture(at: .now))
        XCTAssertNil(shutter.position)
        try await session.saveUnlocatedPhoto(photo, capture: shutter)
        XCTAssertEqual(session.phase, .paused)
        XCTAssertTrue(session.waypoints.isEmpty)
        XCTAssertEqual(wakes, 1)
        let id = try XCTUnwrap(session.unlocatedPhotoID)
        let thumbnail = try XCTUnwrap(session.unlocatedPhotoThumbnail)
        XCTAssertTrue(FileManager.default.fileExists(atPath: thumbnail.path))
        let record = try XCTUnwrap(session.finish())
        let restored = try HikingTrackStore(directory: directory)
        XCTAssertEqual(try restored.album(for: record.id).photoIDs, [id])
        XCTAssertEqual(try restored.unclaimedPhotoCount(record.id), 1)
        let metadata = try XCTUnwrap(restored.photoCaptures(hike: record.id)[id])
        XCTAssertNil(metadata.position)
        XCTAssertEqual(metadata.capturedAt.timeIntervalSince1970, shutter.capturedAt.timeIntervalSince1970, accuracy: 0.001)
        restored.setCloudVisibility(owner: 17)
        try restored.authorizePublicationSync(record.id, owner: 17)
        let state = try XCTUnwrap(restored.syncActivityState(recordID: record.id))
        let job = try restored.makeFrozenActivityUpload(state: state, activityID: XCTUnwrap(UUID(uuidString: record.id)))
        let sent = try XCTUnwrap(HikingSnapshotRequest(job: job, trackFileID: nil, confirmed: [id: id]).attachments.first)
        XCTAssertNotNil(sent.captured_at)
        XCTAssertNil(sent.segment_id)
        XCTAssertNil(sent.offset_mm)
        XCTAssertEqual(sent.file_id, id)
        XCTAssertTrue(try restored.waypoints(for: record.id).isEmpty)
    }

    @MainActor func testPhotoAcceptsHundredMeterFixWithoutRelaxingRecordingAccuracy() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = TestLocations()
        let session = HikingRecordingSession(locationManager: manager, storeDirectory: directory)
        let now = Date()
        let fix = CLLocation(coordinate: .init(latitude: 31, longitude: 117), altitude: 0,
                             horizontalAccuracy: 100, verticalAccuracy: 3, timestamp: now)
        session.locationManager(manager, didUpdateLocations: [fix])
        XCTAssertTrue(session.photoWaypointFix(at: now) === fix)
        XCTAssertNil(session.reliableRecordingFix(at: now))
        XCTAssertNil(session.photoWaypointFix(at: now.addingTimeInterval(6)))
    }

    @MainActor func testShutterUsesCommittedSegmentAndOffsetWhileGalleryKeepsUnknownOrigin() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = TestLocations()
        let session = HikingRecordingSession(locationManager: manager, storeDirectory: directory)
        let store = try XCTUnwrap(session.store)
        store.setCloudVisibility(owner: 17)
        try store.activateSyncOwner(17, includeExisting: false)
        session.start()
        let start = Date()
        func sample(_ lat: Double, _ seconds: TimeInterval) -> CLLocation {
            CLLocation(coordinate: .init(latitude: lat, longitude: 117), altitude: 0,
                       horizontalAccuracy: 3, verticalAccuracy: 3, timestamp: start.addingTimeInterval(seconds))
        }
        let location = sample(31.00005, 1)
        session.locationManager(manager, didUpdateLocations: [sample(31, 0), location])
        let shutter = try XCTUnwrap(session.photoCapture(at: start.addingTimeInterval(1.1)))
        let position = try XCTUnwrap(shutter.position)
        XCTAssertEqual(position.offsetMM, 5560)
        XCTAssertEqual(try store.trackSegmentIDs(recordID: shutter.hike), [position.segmentID])
        XCTAssertNil(session.photoCapture(at: start.addingTimeInterval(10))?.position)
        let bytes = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 12, height: 12))
            .image { _ in }.jpegData(compressionQuality: 0.8))
        try session.addWaypoint(title: "途中拍摄", note: "", symbol: "camera.fill", location: location, photo: bytes, capture: shutter)
        let cameraID = try XCTUnwrap(session.waypoints.first.flatMap { UUID(uuidString: $0.id) })
        try session.addWaypoint(title: "相册选图", note: "", symbol: "mappin", location: location, photo: bytes)
        session.pause()
        let record = try XCTUnwrap(session.finish())
        let captures = try store.photoCaptures(hike: record.id)
        XCTAssertEqual(captures.count, 1)
        XCTAssertEqual(captures[cameraID]?.position, position)
        let state = try XCTUnwrap(store.syncActivityState(recordID: record.id))
        let job = try store.makeFrozenActivityUpload(state: state, activityID: XCTUnwrap(UUID(uuidString: record.id)))
        let request = try HikingSnapshotRequest(job: job, trackFileID: UUID(), confirmed: Dictionary(uniqueKeysWithValues: job.attachments.map { ($0.id, UUID()) }))
        let camera = try XCTUnwrap(request.attachments.first { $0.attachment_id == cameraID })
        XCTAssertEqual(camera.waypoint_id, cameraID)
        XCTAssertEqual(camera.segment_id, position.segmentID)
        XCTAssertEqual(camera.offset_mm, 5560)
        XCTAssertNotNil(camera.captured_at)
        let gallery = try XCTUnwrap(request.attachments.first { $0.attachment_id != cameraID })
        XCTAssertNil(gallery.captured_at)
        XCTAssertNil(gallery.segment_id)
        XCTAssertNil(gallery.offset_mm)
    }

    @MainActor func testAnnotatedMarkerPersistenceAndRemovalDuringRecording() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory)
        session.start()
        let capture = try XCTUnwrap(session.photoCapture(at: .now))
        let location = CLLocation(coordinate: .init(latitude: 27, longitude: 114), altitude: 606,
                                  horizontalAccuracy: 5, verticalAccuracy: 3, timestamp: capture.capturedAt)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 60)).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 60))
        }
        let source = try XCTUnwrap(image.pngData())
        var draft = HikingWaypointPhotoDraft(source)
        let editor = try draft.begin()
        editor.model.append(item: SecondCameraImageEditorStrokeItem(color: .red, strokeType: .ellipse,
            unitSamples: [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.6, y: 0.7)], unitStrokeWidth: 0.02))
        try draft.accept(XCTUnwrap(editor.model.renderOutput()), session: editor)
        XCTAssertTrue(session.waypoints.isEmpty)
        XCTAssertNotEqual(source, draft.photo)
        let copy = try draft.begin()
        XCTAssertEqual(copy.model.itemCount(), 1)
        copy.model.undo()
        XCTAssertEqual(try draft.begin().model.itemCount(), 1, "取消二次编辑应保留上次标注")
        try session.addWaypoint(title: "路口", note: "右侧绕行", symbol: "camera.fill", location: location,
                                photo: draft.photo, capture: capture, distanceAtCapture: 120.8, markup: draft.markup)
        let point = try XCTUnwrap(session.waypoints.first)
        let photo = try XCTUnwrap(point.photoURL)
        let folder = photo.appendingPathExtension("edits")
        try session.changeWaypoint(id: point.id, edits: ("岔路", "前方落石"))
        let store = try HikingTrackStore(directory: directory)
        let restored = try XCTUnwrap(store.waypoints(for: capture.hike).first)
        XCTAssertEqual(restored.note, "前方落石")
        XCTAssertEqual(restored.title, "岔路")
        XCTAssertEqual(restored.distanceMeters, 120.8)
        XCTAssertEqual(restored.altitudeMeters, 606)
        XCTAssertEqual(restored.createdAt.timeIntervalSince1970, capture.capturedAt.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(try Data(contentsOf: photo), draft.photo)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("source")), source)
        let json = try Data(contentsOf: folder.appendingPathComponent("layers.json"))
        XCTAssertTrue(String(decoding: json, as: UTF8.self).contains("ellipse"))
        XCTAssertEqual(try store.unclaimedPhotoCount(capture.hike), 1)
        XCTAssertThrowsError(try store.changeWaypoint(hike: UUID().uuidString, id: point.id, edits: nil))
        XCTAssertThrowsError(try session.changeWaypoint(id: point.id, edits: (" ", "")))
        try session.changeWaypoint(id: point.id, edits: nil)
        XCTAssertTrue(try store.waypoints(for: capture.hike).isEmpty)
        XCTAssertTrue(try store.photoCaptures(hike: capture.hike).isEmpty)
        XCTAssertEqual(try store.unclaimedPhotoCount(capture.hike), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: photo.path))
        XCTAssertTrue(session.waypoints.isEmpty)
        XCTAssertEqual(session.phase, .recording)
        XCTAssertEqual(try store.unfinished()?.id, capture.hike)
        session.pause()
    }

    @MainActor func testRecentGradeRequiresContinuousReliableSamples() throws {
        var profile = HikingElevationProfile()
        func add(_ lon: Double, _ alt: Double, segment: Int = 1, accuracy: Double = 3) {
            profile.append(CLLocation(coordinate: .init(latitude: 0, longitude: lon), altitude: alt,
                                      horizontalAccuracy: 4, verticalAccuracy: accuracy, timestamp: .now), segment: segment)
        }
        add(0, 100)
        add(0.0001, 101)
        XCTAssertNil(profile.recentGrade)
        add(0.0004, 104)
        XCTAssertEqual(try XCTUnwrap(profile.recentGrade), 9, accuracy: 0.3)
        add(0.001, 200, segment: 2)
        XCTAssertNil(profile.recentGrade)
        add(0.002, 201, segment: 2, accuracy: -1)
        add(0.003, 202, segment: 2)
        XCTAssertNil(profile.recentGrade)
    }

    @MainActor func testWaypointRecoveryPhotosAndDeletion() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: directory)
        let coordinate = CLLocationCoordinate2D(latitude: 27.46, longitude: 114.18)
        let location = CLLocation(coordinate: coordinate, altitude: 800, horizontalAccuracy: 3, verticalAccuracy: 4,
                                  timestamp: .now.addingTimeInterval(-180))
        let photo = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jAWQAAAAASUVORK5CYII="))
        var photoWakeCount = 0
        session.livePhotoDidSave = { photoWakeCount += 1 }
        XCTAssertThrowsError(try session.addWaypoint(title: "山脊", note: "", symbol: "flag", location: location, photo: nil))
        session.start()
        XCTAssertThrowsError(try session.addWaypoint(title: "坏照片", note: "", symbol: "", location: location, photo: Data([0])))
        XCTAssertTrue(session.waypoints.isEmpty)
        XCTAssertEqual(photoWakeCount, 0)
        try session.addWaypoint(title: " 山脊 ", note: "西侧岔口", symbol: "flag.fill", location: location, photo: photo)
        XCTAssertEqual(photoWakeCount, 1, "The transfer queue wakes immediately, before pause or finish")
        session.pause()
        try session.addWaypoint(title: "水源", note: "", symbol: "drop", location: location, photo: nil)
        XCTAssertEqual(photoWakeCount, 1, "No duplicate photo transfer on a plain marker")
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
        let saved = try XCTUnwrap(restored.finish())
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
        try store.activateSyncOwner(92,includeExisting:true)
        let base = try XCTUnwrap(store.syncActivityState(recordID:record.id)).localRevision
        XCTAssertNil(try store.destination(for: record.id))
        try store.saveDestination(suggestion, for: record.id)
        try store.saveDestination(manual, for: record.id)
        XCTAssertEqual(try store.syncActivityState(recordID:record.id)?.localRevision,base+2)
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

extension HikingRecordingSessionTests {
    private func sample(_ seconds: Double, east: Double, altitude: Double = 10, precision: Double = 5) -> CLLocation {
        CLLocation(coordinate: .init(latitude: 0, longitude: east / 111_319.490793),
                   altitude: altitude, horizontalAccuracy: precision, verticalAccuracy: 2,
                   timestamp: Date(timeIntervalSince1970: 1_800_000_000 + seconds))
    }

    @MainActor func testContinuousTravelAndMovingSecondsAreIndependentOfDeliveryBatches() {
        for speed in [14.9, 15, 15.1, 20] {
            let samples = (0...180).map { sample(Double($0), east: speed * Double($0)) }
            for batchSize in [1, 10, samples.count] {
                var filter = HikingFixFilter()
                var header = HikingTrackHeader(activity: "徒步")
                var accepted = 0
                for index in stride(from: 0, to: samples.count, by: batchSize) {
                    let batch = Array(samples[index..<min(index + batchSize, samples.count)])
                    let output = filter.ingest(batch, from: .distantPast, now: .distantFuture, header: &header)
                    accepted += output.fixes.count
                }
                XCTAssertEqual(accepted, 181)
                XCTAssertEqual(header.segment, 0)
                XCTAssertEqual(header.distance, speed * 180, accuracy: 0.1)
                XCTAssertEqual(header.movingSeconds, 180)
            }
        }
    }

    @MainActor func testSpikeRejectionStaticFixesAndTrueLoss() {
        var filter = HikingFixFilter()
        var header = HikingTrackHeader(activity: "徒步")
        let points = [sample(0, east: 0), sample(1, east: 500), sample(2, east: 0)] +
            (3...180).map { sample(Double($0), east: Double($0 % 2)) } +
            [sample(181, east: 5), sample(302, east: 400)]
        let batch = filter.ingest(points, from: .distantPast, now: .distantFuture, header: &header)
        XCTAssertEqual(batch.fixes.map { $0.0 }, [0, 0, 1])
        XCTAssertEqual(batch.reasons, [0: "start", 1: "signal_recovered"])
        XCTAssertEqual(header.distance, 5, accuracy: 0.01)
        XCTAssertEqual(header.movingSeconds, 0)
        XCTAssertEqual(batch.counts[0]?["jump"], 1)
    }

    @MainActor func testHeightNoiseAndContinuousSlope() {
        for heights in [[100, 100, 150, 100, 100], Array(100...130) + Array((100...129).reversed())] {
            var header = HikingTrackHeader(activity: "徒步")
            var filter = HikingFixFilter()
            let points = heights.enumerated().map { index, altitude in
                sample(Double(index), east: Double(index * 5), altitude: Double(altitude))
            }
            _ = filter.ingest(points, from: .distantPast, now: .distantFuture, header: &header)
            XCTAssertEqual(header.ascent, heights.count == 5 ? 0 : 30)
            XCTAssertEqual(header.descent, heights.count == 5 ? 0 : 30)
        }
    }

    @MainActor func testSamplingRetryCommitsExactlyOnceAndPreservesReasons() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = TestLocations()
        let session = HikingRecordingSession(locationManager: manager, storeDirectory: directory)
        session.start()
        let store = try XCTUnwrap(session.store)
        try store.execute("CREATE TRIGGER fail_fix BEFORE INSERT ON fix BEGIN SELECT RAISE(ABORT,'busy'); END")
        let first = CLLocation(latitude: 32.39, longitude: 119.37)
        session.locationManager(manager, didUpdateLocations: [first])
        XCTAssertEqual(session.phase, .paused)
        XCTAssertTrue(session.segments.isEmpty)
        XCTAssertEqual(try store.unfinished()?.pauseReason, .storageError)
        try store.execute("DROP TRIGGER fail_fix")
        session.resume()
        session.locationManager(manager, didUpdateLocations: [CLLocation(latitude: 32.40, longitude: 119.37)])
        session.pause()
        let saved = try XCTUnwrap(session.finish())
        XCTAssertEqual(saved.pointCount, 2)
        XCTAssertEqual(saved.statsVersion, HikingTrackHeader.currentStatsVersion)
        XCTAssertEqual(saved.distanceMeters, 0)
        var reasons: [String] = []
        try store.query("SELECT start_reason FROM hike_segment WHERE hike=? ORDER BY segment", [.text(saved.id)]) {
            reasons.append(HikingTrackStore.text($0, 0))
        }
        XCTAssertEqual(reasons, ["start", "resume"])
        XCTAssertEqual(try store.trackEndpoints(recordID: saved.id), [[119.37, 32.39], [119.37, 32.40]])
        let output = directory.appendingPathComponent("track.json.gz")
        try HikingTrackStore.exportTrack(directory: store.directory, activityID: XCTUnwrap(UUID(uuidString: saved.id)), recordID: saved.id, to: output)
        let stream = try XCTUnwrap(gzopen(output.path, "rb"))
        defer { gzclose(stream) }
        var bytes = [UInt8](repeating: 0, count: 4096)
        let count = bytes.withUnsafeMutableBytes { gzread(stream, $0.baseAddress, UInt32($0.count)) }
        XCTAssertGreaterThan(count, 0)
        let object = try JSONSerialization.jsonObject(with: Data(bytes.prefix(max(0, Int(count))))) as? [String: Any]
        let segments = try XCTUnwrap(object?["segments"] as? [[String: Any]])
        XCTAssertEqual(object?["coordinate_system"] as? String, "WGS84")
        XCTAssertEqual(segments.compactMap { $0["start_reason"] as? String }, reasons)
        XCTAssertEqual(Set(segments.compactMap { $0["id"] as? String }).count, 2)
        XCTAssertTrue(segments.allSatisfy { ($0["points"] as? [[String: Any]])?.count == 1 })
    }
}

extension HikingRecordingSessionTests {
    @MainActor func testJumpClusterReturningToTrailAcrossCallbacks() {
        let offsets: [Double] = [0, 32, 29, 26, 23, 21, 5, 9]
        for size in [1, 3, offsets.count] {
            var filter = HikingFixFilter()
            var header = HikingTrackHeader(activity: "徒步")
            let points = offsets.enumerated().map { sample(Double($0.offset), east: $0.element) }
            for i in stride(from: 0, to: points.count, by: size) {
                _ = filter.ingest(Array(points.dropFirst(i).prefix(size)), from: .distantPast,
                                  now: .distantFuture, header: &header)
            }
            XCTAssertEqual(header.segment, 0)
            XCTAssertEqual(header.distance, 9, accuracy: 0.01)
            XCTAssertEqual(filter.pendingCounts[0]?["jump"], 5)
        }
    }

    @MainActor func testSlowProgressRequiresDirectionAndDoesNotBridgeRest() {
        for end in [0.0, 8.0] {
            var filter = HikingFixFilter()
            var header = HikingTrackHeader(activity: "徒步")
            let points = [sample(0, east: 0), sample(16, east: 4), sample(32, east: end),
                          sample(90, east: end + 4), sample(106, east: end + 8)]
            _ = filter.ingest(points, from: .distantPast, now: .distantFuture, header: &header)
            XCTAssertEqual(header.movingSeconds, end == 0 ? 0 : 16)
        }
    }

    @MainActor func testHeightRetainsSummitRemainderAndIgnoresSmallReversal() {
        var header = HikingTrackHeader(activity: "徒步")
        var filter = HikingFixFilter()
        let heights = Array(100...108) + [107, 106, 107, 108, 107, 106, 105, 104]
        let points = heights.enumerated().map {
            sample(Double($0.offset), east: Double($0.offset * 4), altitude: Double($0.element))
        }
        _ = filter.ingest(points, from: .distantPast, now: .distantFuture, header: &header)
        XCTAssertEqual(header.ascent, 8)
        XCTAssertEqual(header.descent, 4)
    }
}

extension HikingRecordingSessionTests {
    @MainActor func testAccurateSlowStepAndSupportedHairpinAreRetained() {
        func fix(_ seconds: Double, _ east: Double, _ speed: Double) -> CLLocation {
            let base = sample(seconds, east: east)
            return CLLocation(coordinate: base.coordinate, altitude: 10, horizontalAccuracy: 4,
                              verticalAccuracy: 2, course: -1, speed: speed, timestamp: base.timestamp)
        }
        var filter = HikingFixFilter()
        var header = HikingTrackHeader(activity: "徒步")
        let points = [fix(0, 0, 0), fix(10, 2.2, 0.22), fix(12, 4, 0.9), fix(14, 2.2, 0.9)]
        let result = filter.ingest(points, from: .distantPast, now: .distantFuture, header: &header)
        XCTAssertEqual(result.fixes.map { $0.1.timestamp }, points.prefix(3).map(\.timestamp))
        XCTAssertEqual(header.distance, 4, accuracy: 0.01)
    }

    @MainActor func testRawReplayDoesNotCountRetryOrJoinPause() async throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let activity = UUID().uuidString
        let journal = HikingFixJournal(directory: dir, activity: activity)
        let origin = Date()
        func recent(_ seconds: Double, east: Double) -> CLLocation {
            let base = sample(seconds, east: east)
            return CLLocation(coordinate: base.coordinate, altitude: 10, horizontalAccuracy: 5, verticalAccuracy: 2,
                              timestamp: origin.addingTimeInterval(seconds - 60))
        }
        let now = Date()
        journal.record([recent(0, east: 0), recent(5, east: 5)], decisions: [:], segment: 0, outcome: "committed", at: now)
        journal.record([], decisions: [:], segment: 0, outcome: "retried", at: now)
        journal.record([recent(10, east: 100), recent(15, east: 105)], decisions: [:], segment: 1, outcome: "committed", at: now)
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(20))
            if let result = try await HikingFixJournal.summary(in: dir, activity: activity), result.batches == 2 {
                XCTAssertEqual(result.replayDistance, 10, accuracy: 0.01)
                XCTAssertEqual(result.replayCount, 4)
                XCTAssertEqual(result.replayMoving, 10)
                return
            }
        }
        XCTFail("未收到完整的本机定位日志")
    }
}

extension HikingRecordingSessionTests {
    @MainActor func testWeakStationaryClusterDoesNotBecomeDistanceOrBridgeRecovery() throws {
        let offsets: [Double] = [0, 14, -8, 1, 10, -6, 5, -3, 2, 9, 1, -3, 2, 9, 1, 42, 47]
        let fixes = offsets.enumerated().map { sample(Double($0.offset * 10), east: $0.element, precision: 22) }
        let cleaned = try HikingTrackCleanup.segments(fixes)
        XCTAssertEqual(cleaned.map(\.count), [1, 2])
        let again = try cleaned.flatMap { try HikingTrackCleanup.segments($0) }
        XCTAssertEqual(again, cleaned)
        var filter = HikingFixFilter()
        var h = HikingTrackHeader(activity: "徒步")
        let hints = Dictionary(uniqueKeysWithValues: fixes.map { ($0.timestamp, HikingMotionEvidence(steps: 0, relativeAltitude: 0)) })
        let batch = filter.ingest(fixes, from: .distantPast, now: .distantFuture, header: &h, motion: hints)
        XCTAssertLessThan(batch.fixes.count, 6)
    }

    @MainActor func testConflictingSpeedRecoverySkipsBurstAndSplitsAtStablePosition() throws {
        let fixes = [0.0, 8, 42, 43, 45, 48, 51].enumerated().map { index, east -> CLLocation in
            let input = sample(Double(index), east: east)
            return CLLocation(coordinate: input.coordinate, altitude: 12, horizontalAccuracy: 4,
                              verticalAccuracy: 3, course: -1, speed: 0.5, timestamp: input.timestamp)
        }
        let clean = try HikingTrackCleanup.segments(fixes)
        XCTAssertEqual(clean.map(\.count), [1, 5])
        var filter = HikingFixFilter()
        var h = HikingTrackHeader(activity: "徒步")
        let batch = filter.ingest(fixes, from: .distantPast, now: .distantFuture, header: &h)
        XCTAssertEqual(h.segment, 1)
        XCTAssertEqual(batch.fixes.first(where: { $0.0 == 1 })?.1.timestamp, fixes[2].timestamp)
        XCTAssertEqual(h.distance, 9, accuracy: 0.05)
    }

    @MainActor func testMissingHeightDoesNotProvideFalseStationaryEvidence() throws {
        let fixes = [0.0, 14, -8, 1, 10, -6].enumerated().map { index, east -> CLLocation in
            let input = sample(Double(index * 10), east: east)
            return CLLocation(coordinate: input.coordinate, altitude: 0, horizontalAccuracy: -1,
                              verticalAccuracy: -1, timestamp: input.timestamp)
        }
        XCTAssertEqual(try HikingTrackCleanup.segments(fixes), [fixes])
    }

    @MainActor func testAltitudeSourceChangesAndBarometricClimb() {
        let points = [20.0, 20, 49, 49, 49, 21, 21].enumerated().map {
            sample(Double($0.offset * 4), east: Double($0.offset * 4), altitude: $0.element)
        }
        var filter = HikingFixFilter()
        var h = HikingTrackHeader(activity: "徒步")
        _ = filter.ingest(points, from: .distantPast, now: .distantFuture, header: &h)
        XCTAssertEqual(h.ascent, 0)
        XCTAssertEqual(h.descent, 0)
        let hints = Dictionary(uniqueKeysWithValues: points.enumerated().map {
            ($0.element.timestamp, HikingMotionEvidence(steps: $0.offset * 4, relativeAltitude: Double($0.offset)))
        })
        filter = HikingFixFilter()
        h = HikingTrackHeader(activity: "徒步")
        _ = filter.ingest(points, from: .distantPast, now: .distantFuture, header: &h, motion: hints)
        XCTAssertEqual(h.ascent, 6, accuracy: 0.5)
    }
}

extension HikingRecordingSessionTests {
    @MainActor func testRecordingAndPhotoOutboxDoNotDependOnReadableCache() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cacheRoot = root.appendingPathComponent("cache")
        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        let damaged = cacheRoot.appendingPathComponent("api.sqlite")
        try Data("broken".utf8).write(to: damaged)
        let cache = HikingCache(root: cacheRoot, enabled: false)
        let key = HikingCacheKey(.api, scope: "public", parts: ["routes"])
        let item = await cache.read(key)
        XCTAssertNil(item)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "hiking.activityCloudSync.enabled.11")
        let folder = root.appendingPathComponent("records")
        let source = TestLocations()
        let session = HikingRecordingSession(locationManager: source, storeDirectory: folder)
        let cloud = HikingActivityCloudSync(preferences: defaults)
        cloud.bind(nil, recording: session, offlineOwner: 11)
        let photo = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jAWQAAAAASUVORK5CYII="))
        session.start()
        let fix = CLLocation(latitude: 32, longitude: 119)
        session.locationManager(source, didUpdateLocations: [fix])
        for title in ["山脊","水源"] {
            try session.addWaypoint(title: title, note: "", symbol: "flag", location: fix, photo: photo)
        }
        session.pause()
        session.resume()
        session.locationManager(source, didUpdateLocations: [CLLocation(latitude: 33, longitude: 120)])
        let saved = try XCTUnwrap(session.finish())
        let reopened = HikingRecordingSession(locationManager: TestLocations(), storeDirectory: folder)
        let after = HikingActivityCloudSync(preferences: defaults)
        after.bind(nil, recording: reopened, offlineOwner: 11)
        XCTAssertEqual(reopened.records.map(\.id), [saved.id])
        XCTAssertEqual(reopened.segments(for: saved).map(\.count), [1, 1])
        let points = reopened.waypoints(for: saved)
        XCTAssertEqual(points.map(\.title), ["山脊", "水源"])
        for point in points { XCTAssertEqual(try Data(contentsOf: XCTUnwrap(point.photoURL)), photo) }
        XCTAssertEqual(after.pendingCount, 1)
        XCTAssertEqual(try Data(contentsOf: damaged), Data("broken".utf8))
    }
}

#if DEBUG
extension HikingRecordingSessionTests {
    @MainActor func testDebugReplacementOverwritesOnlyActiveTrackAndIgnoresGPS() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = TestLocations()
        let session = HikingRecordingSession(locationManager: manager, storeDirectory: root.appending(path: "real"), backgroundWrites: true)
        let slot = HikingDebugImport(root: root.appending(path: "debug"))
        session.start()
        let saved = try XCTUnwrap(session.finish())
        let url = root.appending(path: "test.gpx")
        try """
        <gpx version="1.1" xmlns="http://www.topografix.com/GPX/1/1">
        <wpt lat="22" lon="108"><name>山顶</name></wpt>
        <trk><trkseg><trkpt lat="22" lon="108"/><trkpt lat="22.01" lon="108"/></trkseg></trk></gpx>
        """.write(to: url, atomically: true, encoding: .utf8)
        do { try await slot.replace(with: url, recording: session); XCTFail() } catch {}
        session.start()
        let draft = try XCTUnwrap(session.store?.unfinished())
        let fix = CLLocation(coordinate: .init(latitude: 32, longitude: 119), altitude: 10,
                             horizontalAccuracy: 2, verticalAccuracy: 3, timestamp: Date())
        session.locationManager(manager, didUpdateLocations: [fix])
        do { try await slot.replace(with: root.appending(path: "invalid.kmz"), recording: session); XCTFail() } catch {}
        XCTAssertEqual(try session.store?.unfinished()?.id, draft.id)
        try await slot.replace(with: url, recording: session)
        XCTAssertTrue(session.usingTestTrack)
        XCTAssertNil(try session.store?.unfinished())
        XCTAssertEqual(session.phase, .recording)
        XCTAssertEqual(session.waypoints.first?.title, "山顶")
        XCTAssertEqual(session.segments.first?.first?.latitude, 22)
        XCTAssertGreaterThan(session.distanceMeters, 1000)
        let first = session.debugTargetID
        try await slot.replace(with: url, recording: session)
        XCTAssertNotEqual(session.debugTargetID, first)
        session.pause()
        session.resume()
        session.locationManager(manager, didUpdateLocations: [fix])
        XCTAssertNil(session.location)
        XCTAssertEqual(session.segments.first?.count, 2)
        XCTAssertEqual(session.seconds, slot.session?.records.first?.seconds)
        XCTAssertEqual(session.finish()?.id, slot.session?.records.first?.id)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(try session.store?.records().map(\.id), [saved.id])
        session.start()
        XCTAssertFalse(session.usingTestTrack)
        XCTAssertNotNil(session.finish())
    }

    @MainActor func testDebugWalkReachesEndWithoutMixingGPS() async throws {
        try await checkDebugWalk(role: "leader")
    }

    @MainActor func testMemberCanSimulatePublishedTeamRoute() async throws {
        try await checkDebugWalk(role: "member")
    }

    @MainActor private func checkDebugWalk(role: String) async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = TestLocations()
        let session = HikingRecordingSession(locationManager: manager, storeDirectory: directory)
        let json = """
        {"id":"a","versionId":"a1","versionNo":1,"title":"测试","difficulty":"easy",
         "coverage":"complete","distanceM":30,"geometry":{"type":"MultiLineString","coordinates":[[[117,31],[117.0001,31],[117.0001,31.0001]]]}}
        """
        var route = try JSONDecoder().decode(HikingPublishedRoute.self, from: Data(json.utf8))
        if role == "member" {
            route.elevationProfile = [[.init(distanceM: 0, altitudeM: 75), .init(distanceM: 8, altitudeM: 82),
                                       .init(distanceM: 20.6, altitudeM: 78)]]
        }
        XCTAssertTrue(session.selectPublishedReference(route))
        session.start()
        XCTAssertNil(session.debugTeamRouteVersion)
        session.playDebugTrail(speed: 60)
        XCTAssertNil(session.debugPlayback)
        let info = Data("""
        {"planId":"p","roomId":"r","myId":"me","title":"小队","role":"\(role)","lifecycle":"active",
         "expiresAt":"2099-01-01T00:00:00Z","memberRevision":2,"itineraryRevision":1,"routeRevision":1,
         "members":[],"requests":[],"adoptedByMe":false,"adoptedCount":0,"recruiting":false,"maxPeople":6,
         "routeVersionId":"a1","routeId":"a"}
        """.utf8)
        session.liveInteraction.team.enter(try JSONDecoder().decode(PlanLiveSnapshot.self, from: info))
        XCTAssertEqual(session.debugTeamRouteVersion, "a1")
        XCTAssertNil(session.debugTargetID)
        XCTAssertFalse(session.usingTestTrack)
        session.playDebugTrail(speed: 60)
        session.locationManager(manager, didUpdateLocations: [CLLocation(latitude: 45, longitude: 80)])
        XCTAssertEqual(session.location?.coordinate.longitude, 117)
        session.pause()
        try await Task.sleep(for: .milliseconds(1100))
        XCTAssertEqual(session.debugPlayback?.progress, 0)
        session.resume()
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertEqual(session.debugPlayback?.progress, 1)
        XCTAssertEqual(session.phase, .paused)
        XCTAssertEqual(session.location?.coordinate.latitude, 31.0001)
        let saved = try XCTUnwrap(session.finish())
        XCTAssertGreaterThanOrEqual(saved.pointCount, 3)
        XCTAssertGreaterThan(saved.distanceMeters, 15)
        let heights = try XCTUnwrap(session.store).elevationProfile(for: saved.id).samples.map(\.altitude)
        if role == "member" {
            XCTAssertEqual(heights.first, 75)
            XCTAssertEqual(heights.max(), 82)
            XCTAssertEqual(try XCTUnwrap(heights.last), 78, accuracy: 0.1)
            XCTAssertGreaterThan(saved.ascentMeters, 0)
        } else {
            XCTAssertTrue(heights.isEmpty)
        }
        XCTAssertNil(session.debugPlayback)
    }
}
#endif
