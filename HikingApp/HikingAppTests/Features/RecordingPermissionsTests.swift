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
        var alwaysRequests = 0
        var significant = false
        var tracking = false
        override func requestAlwaysAuthorization() { alwaysRequests += 1 }
        override func startUpdatingLocation() { tracking = true }
        override func stopUpdatingLocation() { tracking = false }
        override func startMonitoringSignificantLocationChanges() { significant = true }
        override func stopMonitoringSignificantLocationChanges() { significant = false }
    }

    @MainActor func testGrantFromSettingsRequiresExplicitStart() {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = Locations()
        let session = HikingRecordingSession(locationManager: manager, storeDirectory: directory)
        session.setMapVisible(true)
        XCTAssertFalse(manager.requested)
        session.requestMapLocation()
        XCTAssertTrue(manager.requested)
        manager.grant = .denied
        session.locationManagerDidChangeAuthorization(manager)
        XCTAssertFalse(session.recordingPermissions.canStart)
        manager.grant = .authorizedWhenInUse
        session.locationManagerDidChangeAuthorization(manager)
        XCTAssertFalse(session.recordingPermissions.canStart)
        session.start()
        XCTAssertNil(session.liveRecordID)
        XCTAssertTrue(manager.tracking)
        session.requestRecordingAuthorization()
        session.requestRecordingAuthorization()
        XCTAssertEqual(manager.alwaysRequests, 1)
        XCTAssertTrue(session.needsAlwaysSettings)
        manager.grant = .authorizedAlways
        session.locationManagerDidChangeAuthorization(manager)
        XCTAssertTrue(session.recordingPermissions.canStart)
        XCTAssertEqual(session.phase, .ready)
        session.start()
        XCTAssertEqual(session.phase, .recording)
        session.pause()
    }

    @MainActor func testStartRechecksExistingWhenInUseGrantOnEveryTap() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = Locations()
        manager.grant = .authorizedWhenInUse
        let session = HikingRecordingSession(locationManager: manager, storeDirectory: directory,
                                              recovery: try recovery(background: false))
        session.setMapVisible(true)
        XCTAssertNil(session.liveInteraction.sheet)
        for _ in 0..<2 {
            session.startOrResumeFromButton()
            guard case .locationAccess(startRecording: true)? = session.liveInteraction.sheet else {
                return XCTFail("Expected background location prompt")
            }
            XCTAssertEqual(session.recordingPermissions.step, .background)
            XCTAssertFalse(manager.requested)
            XCTAssertEqual(manager.alwaysRequests, 0)
            XCTAssertNil(session.liveRecordID)
            session.liveInteraction.dismissSheet()
        }

        manager.grant = .authorizedAlways
        session.startOrResumeFromButton()
        XCTAssertNil(session.liveInteraction.sheet)
        XCTAssertEqual(session.phase, .recording)
        session.pause()
        manager.grant = .authorizedWhenInUse
        session.startOrResumeFromButton()
        XCTAssertEqual(session.phase, .paused)
        XCTAssertEqual(session.liveInteraction.sheet?.id, "locationAccess")
    }

    @MainActor private final class MotionGrant {
        var status: RecordingMotionAccess.Status = .requestable
    }

    @MainActor func testMotionRequiredForStartResumeAndContinuedRecording() {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = Locations()
        manager.grant = .authorizedAlways
        let motion = MotionGrant()
        let access = RecordingMotionAccess(readStatus: { motion.status })
        let session = HikingRecordingSession(locationManager: manager, storeDirectory: directory, motionAccess: access)
        for status in [RecordingMotionAccess.Status.requestable, .denied] {
            motion.status = status
            session.startOrResumeFromButton()
            XCTAssertEqual(session.liveInteraction.sheet?.id, "locationAccess")
            session.liveInteraction.dismissSheet()
            session.start()
            XCTAssertNil(session.liveRecordID)
            XCTAssertEqual(session.phase, .ready)
        }
        motion.status = .allowed
        access.refresh()
        XCTAssertEqual(session.phase, .ready)
        session.start()
        XCTAssertEqual(session.phase, .recording)
        motion.status = .denied
        access.refresh()
        XCTAssertEqual(session.phase, .paused)
        session.resume()
        XCTAssertEqual(session.phase, .paused)
        motion.status = .allowed
        session.resume()
        XCTAssertEqual(session.phase, .recording)
        session.pause()
    }

    @MainActor func testUnavailableMotionAllowsGPSRecordingWithAlwaysLocation() {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = Locations()
        manager.grant = .authorizedWhenInUse
        let access = RecordingMotionAccess(readStatus: { .unavailable })
        let session = HikingRecordingSession(locationManager: manager, storeDirectory: directory, motionAccess: access)
        session.start()
        XCTAssertEqual(session.phase, .ready)
        manager.grant = .authorizedAlways
        session.startOrResumeFromButton()
        XCTAssertNil(session.liveInteraction.sheet)
        XCTAssertEqual(session.phase, .recording)
        session.pause()
        session.startOrResumeFromButton()
        XCTAssertEqual(session.phase, .recording)
        session.pause()
    }

    @MainActor func testMissingLocationAlwaysRequiresAction() {
        for location in [CLAuthorizationStatus.notDetermined, .denied, .restricted] {
            let permissions = RecordingPermissions(location: location, motionAllowed: true, precise: true, liveActivities: true)
            XCTAssertFalse(permissions.canStart)
        }
    }

    @MainActor func testOnlyAlwaysAllowsRecordingRegardlessOfLiveActivities() {
        for location in [CLAuthorizationStatus.authorizedWhenInUse, .authorizedAlways] {
            for enabled: Bool? in [true, false, nil] {
                let permissions = RecordingPermissions(location: location, motionAllowed: true, precise: true, liveActivities: enabled)
                XCTAssertEqual(permissions.canStart, location == .authorizedAlways)
            }
        }
    }

    @MainActor func testReducedAccuracyDoesNotBlockStart() {
        let permissions = RecordingPermissions(location: .authorizedAlways, motionAllowed: true, precise: false, liveActivities: false)
        XCTAssertTrue(permissions.canStart)
    }
    @MainActor private func recovery(background: Bool = true) throws -> RecordingRecovery {
        let name = "hike.tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock {
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        }
        return RecordingRecovery(defaults: defaults, supported: true, inBackground: { background })
    }

    @MainActor func testBackgroundRecordingPausesOnDowngradeAndRequiresAlwaysToResume() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = Locations()
        manager.grant = .authorizedAlways
        let settings = try recovery()
        let session = HikingRecordingSession(locationManager: manager, storeDirectory: directory, recovery: settings)
        session.setMapVisible(true)
        session.start()
        session.setMapVisible(false)
        XCTAssertTrue(manager.tracking)
        XCTAssertTrue(manager.allowsBackgroundLocationUpdates)
        XCTAssertEqual(manager.alwaysRequests, 0)
        XCTAssertFalse(manager.significant)
        session.setAutoResume(true)
        XCTAssertEqual(settings.armedID, session.liveRecordID)
        XCTAssertTrue(manager.significant)
        session.pause()
        XCTAssertFalse(manager.tracking)
        XCTAssertFalse(manager.significant)
        XCTAssertFalse(manager.allowsBackgroundLocationUpdates)
        XCTAssertNil(settings.armedID)
        session.resume()
        XCTAssertTrue(manager.significant)
        session.setAutoResume(false)
        XCTAssertNil(settings.armedID)
        XCTAssertTrue(manager.tracking)
        XCTAssertFalse(manager.significant)
        session.setAutoResume(true)
        manager.grant = .authorizedWhenInUse
        session.locationManagerDidChangeAuthorization(manager)
        XCTAssertNil(settings.armedID)
        XCTAssertFalse(manager.significant)
        XCTAssertFalse(manager.tracking)
        XCTAssertEqual(session.phase, .paused)
        XCTAssertEqual(session.pauseReason, .permissionDenied)
        session.resume()
        XCTAssertEqual(session.phase, .paused)
        manager.grant = .authorizedAlways
        session.locationManagerDidChangeAuthorization(manager)
        XCTAssertEqual(session.phase, .paused)
        session.resume()
        XCTAssertTrue(manager.significant)
        XCTAssertNotNil(session.finish())
        XCTAssertFalse(manager.significant)
        XCTAssertFalse(manager.tracking)
        XCTAssertNil(settings.armedID)
    }

    @MainActor func testWakeUsesFreshLocationAndPreservesGapForSignedInHike() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = Locations()
        manager.grant = .authorizedAlways
        let settings = try recovery()
        let store = try HikingTrackStore(directory: directory)
        store.setCloudVisibility(owner: 42)
        let header = HikingTrackHeader(activity: "徒步", startedAt: .now.addingTimeInterval(-660),
                                       seconds: 60, distance: 50)
        settings.enabled = true
        settings.armedID = header.id
        let first = CLLocation(coordinate: .init(latitude: 32, longitude: 119), altitude: 10,
                               horizontalAccuracy: 3, verticalAccuracy: 4, timestamp: header.startedAt)
        try store.save(header, fixes: [(0, first)], segmentReasons: [0: "start"])
        try store.execute("UPDATE hike SET checkpoint_at=started+seconds")
        let session = HikingRecordingSession(locationManager: manager, storeDirectory: directory,
                                             backgroundWrites: true, recovery: settings, initialOwner: 42)
        XCTAssertEqual(session.phase, .paused)
        XCTAssertTrue(manager.significant)
        XCTAssertFalse(manager.tracking)
        session.locationManager(manager, didUpdateLocations: [first])
        XCTAssertEqual(session.phase, .paused)
        session.locationManager(manager, didUpdateLocations: [CLLocation(latitude: 33, longitude: 120)])
        XCTAssertEqual(session.phase, .recording)
        XCTAssertTrue(session.resumedAfterInterruption)
        XCTAssertTrue(manager.tracking)
        XCTAssertFalse(session.consumeLaunchRecovery())
        session.bindActivityOwner(42)
        XCTAssertEqual(session.phase, .recording)
        session.pause()
        XCTAssertEqual(session.segments.map(\.count), [1, 1])
        XCTAssertEqual(session.distanceMeters, 50)
        XCTAssertEqual(session.seconds, 60, accuracy: 1)
        XCTAssertEqual(try store.unfinished()?.segment, 1)
        XCTAssertNil(settings.armedID)
        XCTAssertEqual(session.finish()?.id, header.id)
    }

    @MainActor func testNoWakeAfterPauseForegroundRevocationTimeoutOrAccountChange() throws {
        enum Scenario: CaseIterable { case user, expired, foreground, revoked, otherAccount, mismatch, disabled, storage, opened, finished, revokedWhileWaiting, changedOwner }
        for scenario in Scenario.allCases {
            let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let manager = Locations()
            manager.grant = scenario == .revoked ? .authorizedWhenInUse : .authorizedAlways
            let settings = try recovery(background: scenario != .foreground)
            let store = try HikingTrackStore(directory: directory)
            var header = HikingTrackHeader(activity: "徒步", startedAt: .now.addingTimeInterval(-9000))
            if scenario == .user { header.pauseReason = .user }
            if scenario == .storage { header.pauseReason = .storageError }
            if scenario == .finished { header.endedAt = Date() }
            settings.enabled = scenario != .disabled
            settings.armedID = scenario == .mismatch ? "another-draft" : header.id
            try store.save(header)
            if scenario == .expired { try store.execute("UPDATE hike SET checkpoint_at=started") }
            let session = HikingRecordingSession(locationManager: manager, storeDirectory: directory,
                                                 recovery: settings, initialOwner: scenario == .otherAccount ? 42 : nil)
            if scenario == .opened { XCTAssertTrue(session.consumeLaunchRecovery()) }
            if scenario == .revokedWhileWaiting {
                manager.grant = .authorizedWhenInUse
                session.locationManagerDidChangeAuthorization(manager)
            }
            if scenario == .changedOwner { session.bindActivityOwner(7) }
            session.locationManager(manager, didUpdateLocations: [CLLocation(latitude: 32, longitude: 119)])
            XCTAssertNotEqual(session.phase, .recording, "\(scenario)")
            XCTAssertNil(settings.armedID, "\(scenario)")
            XCTAssertFalse(manager.significant, "\(scenario)")
            XCTAssertFalse(manager.tracking, "\(scenario)")
        }
    }

    @MainActor func testRecordingRequestsBasicThenAlwaysOnlyWithExplicitUpgrade() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = Locations()
        let session = HikingRecordingSession(locationManager: manager, storeDirectory: directory)
        session.setMapVisible(true)
        XCTAssertFalse(manager.requested)
        XCTAssertEqual(session.recordingPermissions.step, .basic)
        session.requestRecordingAuthorization()
        XCTAssertEqual(manager.alwaysRequests, 0)
        session.requestMapLocation()
        XCTAssertTrue(manager.requested)
        for (grant, step) in [(CLAuthorizationStatus.denied, RecordingPermissions.Step.denied),
                              (.restricted, .restricted), (.authorizedWhenInUse, .background)] {
            manager.grant = grant
            session.locationManagerDidChangeAuthorization(manager)
            XCTAssertEqual(session.recordingPermissions.step, step)
            XCTAssertEqual(manager.alwaysRequests, 0)
            XCTAssertNil(session.liveRecordID)
        }
        session.requestRecordingAuthorization()
        XCTAssertEqual(manager.alwaysRequests, 1)
        XCTAssertTrue(session.needsAlwaysSettings)
        session.requestRecordingAuthorization()
        XCTAssertEqual(manager.alwaysRequests, 1)
        manager.grant = .authorizedAlways
        session.locationManagerDidChangeAuthorization(manager)
        XCTAssertEqual(session.recordingPermissions.step, .ready)
        XCTAssertNil(session.liveRecordID)
    }
}

#if targetEnvironment(simulator)
import SwiftUI
extension RecordingPermissionsTests {
    @MainActor func testAuthorizationFlowOnlyStartsFromPendingRecordingAction() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = Locations()
        let settings = try recovery(background: false)
        let url = try XCTUnwrap(URL(string: "https://chat.example.invalid"))
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: url, keychainService: UUID().uuidString)
        let api = DestinationAPI(baseURL: url, accountID: nil, tokens: auth)
        let runtime = ChatRuntime(api: api)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        func mount(_ record: HikingRecordingSession) {
            window.rootViewController = UIHostingController(rootView: HikingRecordingView(session: record, onClose: {})
                .environment(\.scenePhase, .active).environmentObject(record).environment(runtime).environment(\.destinationAPI, api))
            window.makeKeyAndVisible()
        }
        func waitUntil(line: UInt = #line, _ condition: () -> Bool) async throws {
            for _ in 0..<150 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(40))
            }
            XCTFail("Timed out waiting for recording permission transition", line: line)
        }
        defer { window.isHidden = true; window.rootViewController = nil; runtime.stop() }
        let motion = MotionGrant()
        motion.status = .denied
        let access = RecordingMotionAccess(readStatus: { motion.status })
        let record = HikingRecordingSession(locationManager: manager, storeDirectory: directory,
                                             recovery: settings, motionAccess: access)
        mount(record)
        try await waitUntil {
            guard let drawer = window.rootViewController?.presentedViewController else { return false }
            return drawer.view.window != nil && !drawer.isBeingPresented
        }
        XCTAssertFalse(manager.requested)
        record.startOrResumeFromButton()
        try await waitUntil { manager.requested }
        manager.grant = .denied
        record.locationManagerDidChangeAuthorization(manager)
        await Task.yield()
        XCTAssertNil(record.liveRecordID)
        manager.grant = .authorizedWhenInUse
        record.locationManagerDidChangeAuthorization(manager)
        await Task.yield()
        XCTAssertEqual(manager.alwaysRequests, 0)
        record.requestRecordingAuthorization()
        manager.grant = .authorizedAlways
        record.locationManagerDidChangeAuthorization(manager)
        try await waitUntil {
            guard let panel = window.rootViewController?.presentedViewController?.presentedViewController?.presentedViewController else { return false }
            return panel.view.window != nil && !panel.isBeingPresented
        }
        XCTAssertEqual(record.phase, .ready)
        XCTAssertNil(record.liveRecordID)
        let preview = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: preview)
        attachment.name = "MotionRequired"
        attachment.lifetime = .keepAlways
        add(attachment)
        motion.status = .allowed
        access.refresh()
        try await waitUntil { record.phase == .recording && record.liveInteraction.sheet == nil }
        record.pause()
        manager.grant = .authorizedWhenInUse
        record.locationManagerDidChangeAuthorization(manager)
        record.liveInteraction.present(.locationAccess(startRecording: false))
        try await waitUntil {
            guard let cover = window.rootViewController?.presentedViewController?.presentedViewController,
                  let panel = cover.presentedViewController else { return false }
            return panel.view.window != nil && !panel.isBeingPresented
        }
        manager.grant = .authorizedAlways
        record.locationManagerDidChangeAuthorization(manager)
        try await waitUntil { record.liveInteraction.sheet == nil }
        XCTAssertEqual(record.phase, .paused)
    }
}
#endif
