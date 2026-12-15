import CoreLocation
import UIKit
import XCTest
@testable import HikingApp

/// Opt-in test using a dedicated test account, local Django and the development OSS prefix.
nonisolated final class HikingCloudSyncEndToEndTests: XCTestCase {
    nonisolated private final class Locations: CLLocationManager {
        override var authorizationStatus: CLAuthorizationStatus { .authorizedWhenInUse }
        override func startUpdatingLocation() {}
        override func stopUpdatingLocation() {}
    }

    nonisolated private final class OfflineOSS: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host?.hasSuffix(".aliyuncs.com") == true
        }

        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
        override func stopLoading() {}
    }

    private static let reviewNotes = "跨设备验收：路面湿滑"
    private static let updatedNotes = "跨设备验收：重新确认路况"
    private static let waypointName = "岔路口标记"

    @MainActor func testUploadRetryOrRestore() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let role = environment["HIKING_SYNC_E2E_ROLE"],
              let endpoint = environment["HIKING_SYNC_E2E_URL"].flatMap(URL.init(string:)),
              let account = environment["HIKING_SYNC_E2E_ACCOUNT"].flatMap(Int64.init),
              let token = environment["HIKING_SYNC_E2E_TOKEN"]
        else { throw XCTSkip("需要显式配置独立的 OSS 联调账号。") }

        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: endpoint,
                                     keychainService: "Hiking.SyncAcceptance.\(UUID().uuidString)")
        let claims = try JWTExpParser.parseClaims(token)
        await auth.setTokens(.init(accessToken: token, refreshToken: environment["HIKING_SYNC_E2E_REFRESH"] ?? "",
                                   expiresAt: claims.expDate, tokenType: "Bearer"))
        let api = HikingOSSBackend(baseURL: endpoint, accountID: account, tokens: auth)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }

        switch role {
        case "sender":
            try await sendOfflineThenRetry(in: directory, account: account, api: api)
        case "receiver":
            let expected = try XCTUnwrap(environment["HIKING_SYNC_E2E_ACTIVITY"])
            try await receiveTwice(expected: expected, in: directory, account: account, api: api)
        default:
            XCTFail("未知验收角色")
        }
        await auth.clearTokens()
    }

    @MainActor private func makeWriter(
        store: HikingTrackStore, account: Int64, api: HikingOSSBackend, offline: Bool = false
    ) -> HikingActivitySyncUploader {
        var transport: URLSession?
        if offline {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [OfflineOSS.self]
            transport = URLSession(configuration: config)
        }
        let files = HikingOSSFiles(api: api, sourceAccount: { account }, transferSession: transport)
        return HikingActivitySyncUploader(store: store, ownerID: account, api: api, files: files, sourceAccount: { account })
    }

    @MainActor private func sendOfflineThenRetry(
        in directory: URL, account: Int64, api: HikingOSSBackend
    ) async throws {
        let manager = Locations()
        let session = HikingRecordingSession(locationManager: manager, storeDirectory: directory)
        let store = try XCTUnwrap(session.store)
        store.setCloudVisibility(owner: account)
        let offline = makeWriter(store: store, account: account, api: api, offline: true)
        try offline.setActiveConsent(includeExisting: false)

        func coordinate(_ latitude: Double) -> CLLocation {
            CLLocation(coordinate: .init(latitude: latitude, longitude: 114.173), altitude: 1500,
                       horizontalAccuracy: 4, verticalAccuracy: 3, timestamp: .now)
        }
        session.start()
        XCTAssertEqual(session.phase, .recording)
        session.locationManager(manager, didUpdateLocations: [coordinate(27.462)])
        try await Task.sleep(for: .milliseconds(850))
        session.locationManager(manager, didUpdateLocations: [coordinate(27.46204)])
        try session.addWaypoint(title: Self.waypointName, note: "西侧", symbol: "flag", location: coordinate(27.462),
                                photo: makePhoto(.systemGreen))
        session.pause()
        session.resume()
        session.locationManager(manager, didUpdateLocations: [coordinate(27.46215)])
        try await Task.sleep(for: .milliseconds(850))
        session.locationManager(manager, didUpdateLocations: [coordinate(27.46220)])
        session.pause()
        let record = try XCTUnwrap(session.finish())
        let id = try XCTUnwrap(UUID(uuidString: record.id))
        let photo = try await session.importPhoto(makePhoto(.systemBlue), for: record)
        try session.saveReview(HikingReview(rating: 4, notes: Self.reviewNotes, photoIDs: [photo], coverID: photo), for: record)

        do {
            try await offline.flush(activityID: id)
            XCTFail("注入断网后上传应失败")
        } catch HikingOSSFileError.connectionInterrupted {
            XCTAssertEqual(try store.records().count, 1)
            XCTAssertEqual(try store.segments(for: record.id).map(\.count), [2, 2])
        }

        let reopened = HikingRecordingSession(locationManager: Locations(), storeDirectory: directory)
        let reopenedStore = try XCTUnwrap(reopened.store)
        let connectedFiles = HikingOSSFiles(
            api: api, sourceAccount: { account }
        )
        let label = "Hiking.SyncAcceptance.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: label))
        defer { defaults.removePersistentDomain(forName: label) }
        defaults.set(true, forKey: "hiking.activityCloudSync.enabled.\(account)")
        let cloud = HikingActivityCloudSync(preferences: defaults)
        cloud.bind(.init(accountID: account, files: connectedFiles, api: api, sourceAccount: { account }), recording: reopened)
        try await waitForCloud(cloud, record: record)
        cloud.wake()
        try await waitForCloud(cloud, record: record)
        let initial = try await api.activityRevision(activityID: id, revision: 1)
        let trackID = try XCTUnwrap(initial.trackFileID)
        let photos = Set(initial.attachments.map(\.fileID))
        XCTAssertEqual(photos.count, 2)
        XCTAssertFalse(photos.contains(trackID))

        let reopenedRecord = try XCTUnwrap(try reopenedStore.records().first)
        var editedReview = try XCTUnwrap(reopened.review(for: reopenedRecord))
        editedReview.notes = Self.updatedNotes
        try reopened.saveReview(editedReview, for: reopenedRecord)
        try await waitForCloud(cloud, record: record)
        let revised = try await api.activityRevision(activityID: id, revision: 2)
        XCTAssertEqual(revised.review?.notes, Self.updatedNotes)
        XCTAssertEqual(revised.trackFileID, trackID)
        XCTAssertEqual(Set(revised.attachments.map(\.fileID)), photos)
        print("HIKING_SYNC_ACCEPTANCE_ACTIVITY=\(id.uuidString.lowercased())")
    }

    @MainActor private func receiveTwice(
        expected: String, in directory: URL, account: Int64, api: HikingOSSBackend
    ) async throws {
        let store = try HikingTrackStore(directory: directory)
        store.setCloudVisibility(owner: account)
        XCTAssertTrue(try store.records().isEmpty)
        _ = try await HikingCloudRestore(store: store, owner: account, api: api).restore()

        let reopened = HikingRecordingSession(locationManager: Locations(), storeDirectory: directory)
        let reopenedStore = try XCTUnwrap(reopened.store)
        reopenedStore.setCloudVisibility(owner: account)
        _ = try await HikingCloudRestore(store: reopenedStore, owner: account, api: api).restore()
        let allRecords = try reopenedStore.records()
        let record = try XCTUnwrap(allRecords.first { $0.id.lowercased() == expected.lowercased() })
        XCTAssertEqual(allRecords.count, 1)
        XCTAssertEqual(try reopenedStore.segments(for: record.id).map(\.count), [2, 2])
        let waypoint = try XCTUnwrap(try reopenedStore.waypoints(for: record.id).first)
        XCTAssertEqual(waypoint.title, Self.waypointName)
        XCTAssertGreaterThan(try Data(contentsOf: XCTUnwrap(waypoint.photoURL)).count, 0)
        let review = try XCTUnwrap(reopened.review(for: record))
        XCTAssertEqual(review.rating, 4)
        XCTAssertEqual(review.notes, Self.updatedNotes)
        XCTAssertEqual(review.photoIDs.count, 1)
        XCTAssertEqual(review.effectiveCoverID, review.photoIDs.first)
        let id = try XCTUnwrap(review.effectiveCoverID)
        let original = try XCTUnwrap(reopened.photoURL(id, for: record))
        XCTAssertGreaterThan(try Data(contentsOf: original).count, 0)
    }

    @MainActor private func waitForCloud(_ cloud: HikingActivityCloudSync, record: HikingSavedRecord) async throws {
        let timeout = ContinuousClock.now + .seconds(90)
        // The upload queue and revision uploader have independent lifetimes. A
        // brief idle metadata pass does not mean the activity has been committed.
        func pending() -> Bool {
            cloud.isWorking || cloud.photoProgress(for: record).isPending ||
                cloud.activityState(for: record)?.isPending != false
        }
        while pending() && ContinuousClock.now < timeout {
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertFalse(cloud.photoProgress(for: record).isPending, "照片未在验收时限内全部确认")
        XCTAssertEqual(cloud.activityState(for: record)?.isPending, false, "完整修订未确认")
        XCTAssertFalse(cloud.isWorking, "同步未在验收时限内完成")
        XCTAssertNil(cloud.message)
    }

    @MainActor private func makePhoto(_ color: UIColor) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).jpegData(withCompressionQuality: 0.85) { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
    }
}
