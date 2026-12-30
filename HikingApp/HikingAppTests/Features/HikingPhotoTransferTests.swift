import CoreLocation
import UIKit
import XCTest
@testable import HikingApp

@MainActor
private final class HKPhotoAPI: HikingOSSFileAPI {
    let uploadID = UUID()
    let fileID = UUID()
    var starts = 0
    var confirmations = 0
    var fresh = false
    var replay = false
    var mismatched = false
    private var manifest: HikingOSSUploadRequest?

    private func reply(_ request: HikingOSSUploadRequest, _ state: String) -> HikingOSSUpload {
        .init(uploadID: uploadID, fileID: fileID, state: state,
              url: fresh ? URL(string: "https://mock.oss-cn-hangzhou.aliyuncs.com/put") : nil,
              headers: ["Content-Type": request.mimeType, "x-oss-object-acl": "private", "x-oss-forbid-overwrite": "true",
                        "Content-Length": String(request.sizeBytes), "Content-MD5": request.contentMD5 ?? ""], isNew: fresh && !replay,
              clientFileUUID: mismatched ? UUID() : request.clientFileUUID, sizeBytes: request.sizeBytes, sha256: request.sha256)
    }

    func start(_ request: HikingOSSUploadRequest) async throws -> HikingOSSUpload {
        starts += 1
        manifest = request
        if request.purpose == "activity_track" {
            XCTAssertEqual(request.clientFileUUID, request.activityID)
            XCTAssertEqual(request.mimeType, "application/gzip")
            XCTAssertEqual(request.sha256.count, 64)
            return reply(request, "ready")
        }
        XCTAssertEqual(request.purpose, "activity_photo")
        XCTAssertEqual(request.mimeType, "image/jpeg")
        XCTAssertEqual(request.sha256.count, 64)
        XCTAssertEqual(Data(base64Encoded: request.contentMD5 ?? "")?.count, 16)
        XCTAssertGreaterThan(request.width ?? 0, 0)
        XCTAssertGreaterThan(request.height ?? 0, 0)
        return reply(request, fresh ? "pending" : "ready")
    }

    func complete(_ uploadID: UUID) async throws -> HikingOSSUpload {
        XCTAssertEqual(uploadID, self.uploadID)
        confirmations += 1
        return reply(try XCTUnwrap(manifest), "ready")
    }

}

nonisolated private final class OfflinePhotoProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

nonisolated private final class ExistingPhotoProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: 409, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

nonisolated final class HikingPhotoTransferTests: XCTestCase {
    @MainActor func testConfirmedTrackReusesSessionWithoutOpeningBytesOrCompletingAgain() async throws {
        let api = HKPhotoAPI()
        let files = HikingOSSFiles(api: api, sourceAccount: { 11 })
        let fileID = try await files.uploadTrack(activityID: UUID(), owner: 11,
            file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            size: 1024, sha256: String(repeating: "a", count: 64), md5: "1B2M2Y8AsgTpgAmY7PhCfg==", validate: {})
        XCTAssertEqual(fileID, api.fileID)
        XCTAssertEqual(api.starts, 1)
        XCTAssertEqual(api.confirmations, 0)
    }

    @MainActor func testTrackRejectsMismatchedReceipt() async throws {
        let api = HKPhotoAPI()
        api.mismatched = true
        let files = HikingOSSFiles(api: api, sourceAccount: { 11 })
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            _ = try await files.uploadTrack(activityID: UUID(), owner: 11, file: file, size: 1024,
                                           sha256: String(repeating: "a", count: 64),
                                           md5: "1B2M2Y8AsgTpgAmY7PhCfg==", validate: {})
            XCTFail("A receipt for a different source must not be accepted")
        } catch HikingOSSFileError.badResponse {}
        XCTAssertEqual(api.confirmations, 0)
    }

    @MainActor func testOnlyReissuedImmutableGrantCanRecoverAfterLostPUTResponse() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try photo().write(to: file)
        let transfer = HikingPhotoTransfer(id: UUID(), activity: UUID().uuidString, file: file,
                                           remoteID: nil, attempts: 0, retryAt: nil, blocked: false, sha256: nil)
        let api = HKPhotoAPI()
        api.fresh = true
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ExistingPhotoProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let files = HikingOSSFiles(api: api, sourceAccount: { 11 }, transferSession: session)
        do {
            _ = try await files.uploadPhoto(transfer, owner: 11, wifiOnly: false, prepared: { _ in }, validate: {})
            XCTFail("A new grant must not accept a conflicting object")
        } catch HikingOSSFileError.badResponse {}
        XCTAssertEqual(api.confirmations, 0)
        api.replay = true
        let fileID = try await files.uploadPhoto(transfer, owner: 11, wifiOnly: false, prepared: { _ in }, validate: {})
        XCTAssertEqual(api.fileID, fileID)
        XCTAssertEqual(api.confirmations, 1)
    }

    @MainActor func testFreshSessionSkipsReceiptProbeAndKeepsInterruptedPhoto() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HikingTrackStore(directory: root)
        try store.activateSyncOwner(11, includeExisting: false)
        let header = HikingTrackHeader(activity: "徒步")
        try store.save(header)
        _ = try store.addWaypoint(to: header.id, title: "山顶", note: "", symbol: "camera",
                                  location: CLLocation(latitude: 31.8, longitude: 117.1), photo: photo())
        let transfer = try XCTUnwrap(store.photoTransfers(owner: 11, pendingOnly: true).first)
        let api = HKPhotoAPI()
        api.fresh = true
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflinePhotoProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let files = HikingOSSFiles(api: api, sourceAccount: { 11 }, transferSession: session)
        do {
            _ = try await files.uploadPhoto(transfer, owner: 11, wifiOnly: false, prepared: { _ in }, validate: {})
            XCTFail("Fresh upload must perform PUT before confirmation")
        } catch HikingOSSFileError.connectionInterrupted {}
        XCTAssertEqual(api.starts, 1)
        XCTAssertEqual(api.confirmations, 0)
        XCTAssertTrue(try store.isPending(transfer, owner: 11))
    }

    @MainActor private func photo() throws -> Data {
        try XCTUnwrap(UIGraphicsImageRenderer(size: .init(width: 8, height: 8)).image { context in
            UIColor.systemGreen.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }.jpegData(compressionQuality: 0.85))
    }

    @MainActor func testWaypointPhotoGroupSurvivesRestartAndFreezesInOrder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HikingTrackStore(directory: root)
        try store.activateSyncOwner(11, includeExisting: false)
        var header = HikingTrackHeader(activity: "徒步")
        try store.save(header)
        let bytes = try photo()
        func add(_ extras: [HikingWaypointAttachment]) throws -> HikingWaypoint {
            try store.addWaypoint(to: header.id, title: "山顶", note: "", symbol: "camera",
                                  location: CLLocation(latitude: 31, longitude: 117), photo: bytes, additionalPhotos: extras)
        }
        XCTAssertThrowsError(try add([.init(data: Data())]))
        XCTAssertThrowsError(try add(Array(repeating: .init(data: bytes), count: 9)))
        XCTAssertTrue(try store.waypoints(for: header.id).isEmpty)
        let deleted = try add([.init(data: bytes)])
        try store.changeWaypoint(hike: header.id, id: deleted.id, edits: nil)
        XCTAssertTrue(try store.photoTransfers(owner: 11).isEmpty)
        XCTAssertTrue(deleted.photoURLs.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        let point = try add([.init(data: bytes), .init(data: bytes)])
        let reopened = try HikingTrackStore(directory: root)
        reopened.setCloudVisibility(owner: 11)
        try reopened.activateSyncOwner(11, includeExisting: false)
        XCTAssertEqual(try reopened.waypoints(for: header.id).first?.photoURLs, point.photoURLs)
        XCTAssertEqual(try reopened.photoTransfers(owner: 11).count, 3)
        XCTAssertEqual(try point.photoURLs.map { try Data(contentsOf: $0) }, [bytes, bytes, bytes])
        header.endedAt = header.startedAt.addingTimeInterval(90)
        try reopened.save(header)
        let state = try XCTUnwrap(reopened.syncActivityState(recordID: header.id))
        let job = try reopened.makeFrozenActivityUpload(state: state, activityID: XCTUnwrap(UUID(uuidString: header.id)))
        XCTAssertEqual(job.attachments.map { $0.id.uuidString }, point.photoURLs.map { $0.lastPathComponent })
        XCTAssertEqual(job.attachments.map { $0.sortOrder }, [0, 1, 2])
        XCTAssertTrue(job.attachments.allSatisfy { $0.waypointID?.uuidString == point.id })
        try reopened.delete(header.id)
        XCTAssertTrue(point.photoURLs.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    @MainActor func testTeamConsentOnlyIncludesTheOpenDraftAndDoesNotPublish() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HikingTrackStore(directory: root)
        store.setCloudVisibility(owner: 11)
        var header = HikingTrackHeader(activity: "徒步")
        try store.save(header)
        try store.authorizeLiveActivity(header.id, owner: 11, publish: false)
        let marker = try store.addWaypoint(to: header.id, title: "山顶", note: "集合", symbol: "camera",
            location: CLLocation(latitude: 31.8, longitude: 117.1), photo: photo())
        func pending(_ draft: String?) throws -> [String] {
            try store.photoTransfers(owner: 11, pendingOnly: true, runnable: true, consentOnly: true,
                                     teamDraft: draft).map { $0.id.uuidString }
        }
        XCTAssertEqual(try pending(header.id), [marker.id])
        XCTAssertTrue(try pending(nil).isEmpty)
        XCTAssertTrue(try pending(UUID().uuidString).isEmpty)
        header.endedAt = Date()
        try store.save(header)
        XCTAssertTrue(try pending(header.id).isEmpty)
        XCTAssertTrue(try store.publicationSyncIDs(owner: 11).isEmpty)
    }

    @MainActor func testCapturePersistsWhileRecordingAndSnapshotReusesConfirmedPhoto() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HikingTrackStore(directory: root)
        try store.activateSyncOwner(11, includeExisting: false)
        var header = HikingTrackHeader(activity: "徒步")
        try store.save(header)
        let fix = CLLocation(latitude: 31.8, longitude: 117.1)
        let marker = try store.addWaypoint(to: header.id, title: "山顶", note: "", symbol: "camera", location: fix, photo: photo())
        let transfer = try XCTUnwrap(store.photoTransfers(owner: 11, pendingOnly: true).first)
        XCTAssertEqual(transfer.id.uuidString, marker.id)
        XCTAssertTrue(try store.photoTransfers(owner: 12).isEmpty)
        XCTAssertTrue(try store.pendingActivitySync(ownerID: 11, dueOnly: false).isEmpty)
        try store.failPhoto(transfer, owner: 11, blocked: false)
        let reopened = try HikingTrackStore(directory: root)
        reopened.setCloudVisibility(owner: 11)
        try reopened.activateSyncOwner(11, includeExisting: false)
        let retry = try XCTUnwrap(reopened.photoTransfers(owner: 11).first)
        XCTAssertEqual(retry.attempts, 1)
        XCTAssertNotNil(retry.retryAt)
        let api = HKPhotoAPI()
        let files = HikingOSSFiles(api: api, sourceAccount: { 11 })
        let receipt = try await files.uploadPhoto(retry, owner: 11, wifiOnly: false, prepared: {
            try reopened.rememberDigest($0, for: retry, owner: 11)
        }, validate: {})
        XCTAssertEqual(api.starts, 1)
        XCTAssertEqual(api.confirmations, 0)
        try reopened.acknowledgePhoto(retry, owner: 12, fileID: UUID())
        XCTAssertTrue(try reopened.isPending(retry, owner: 11))
        try reopened.acknowledgePhoto(retry, owner: 11, fileID: receipt)
        XCTAssertTrue(try reopened.photoTransfers(owner: 11, pendingOnly: true).isEmpty)
        header.endedAt = header.startedAt.addingTimeInterval(90)
        try reopened.save(header)
        let state = try XCTUnwrap(reopened.syncActivityState(recordID: header.id))
        let id = try XCTUnwrap(UUID(uuidString: header.id))
        let job = try reopened.makeFrozenActivityUpload(state: state, activityID: id)
        XCTAssertNil(job.track)
        XCTAssertEqual(job.attachments.count, 1)
        XCTAssertEqual(job.attachments.first?.existingFileID, api.fileID)
        XCTAssertEqual(job.attachments.first?.waypointID, transfer.id)
        try reopened.delete(header.id)
        XCTAssertTrue(try reopened.photoTransfers(owner: 11).isEmpty)
        try reopened.acknowledgePhoto(retry, owner: 11, fileID: UUID())
        XCTAssertTrue(try reopened.photoTransfers(owner: 11).isEmpty)
    }

    @MainActor func testConsentIsRevisionScopedAndUnlocatedPhotoIsKeptPrivate() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HikingTrackStore(directory: root)
        var header = HikingTrackHeader(activity: "徒步")
        try store.save(header)
        let id = UUID()
        let folder = try XCTUnwrap(store.photoFolder(for: header.id)).appendingPathComponent(id.uuidString)
        try await HikingReviewPhotos.write(photo(), into: folder)
        try store.appendUnlocatedPhoto(id, hike: header.id)
        XCTAssertEqual(try store.album(for: header.id).photoIDs, [id])
        XCTAssertTrue(try store.waypoints(for: header.id).isEmpty)
        XCTAssertTrue(try store.photoTransfers(owner: 11).isEmpty)
        header.endedAt = Date()
        try store.save(header)
        try store.authorizePublicationSync(header.id, owner: 11)
        XCTAssertEqual(try store.publicationSyncIDs(owner: 11), [header.id])
        XCTAssertThrowsError(try store.authorizePublicationSync(header.id, owner: 12))
        XCTAssertTrue(try store.publicationSyncIDs(owner: 12).isEmpty)
        let item = try XCTUnwrap(store.photoTransfers(owner: 11).first)
        try store.rememberDigest(try XCTUnwrap(item.sha256), for: item, owner: 11)
        let persisted = try XCTUnwrap(store.photoTransfers(owner: 11).first)
        XCTAssertThrowsError(try store.rememberDigest("changed", for: persisted, owner: 11))
        try store.saveReview(.init(rating: 4, photoIDs: [id]), recordID: header.id, draft: false)
        XCTAssertTrue(try store.publicationSyncIDs(owner: 11).isEmpty)
        XCTAssertEqual(try store.photoTransfers(owner: 11).count, 1)
        try store.saveAlbum(.init(), recordID: header.id)
        XCTAssertTrue(try store.photoTransfers(owner: 11).isEmpty)
        let another = HikingTrackHeader(activity: "徒步")
        try store.save(another)
        XCTAssertNil(try store.syncActivityState(recordID: another.id))
    }

    @MainActor func testRestoreUnorderedMarkerAttachmentsKeepsSingleCoverAndAllFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HikingTrackStore(directory: root)
        store.setCloudVisibility(owner: 11)
        let hike = UUID(), marker = UUID(), extra = UUID(), first = UUID(), second = UUID()
        let cache = store.cloudRevisionFolder(owner: 11, activity: hike, revision: 1)
        let directory = cache.appendingPathComponent("Verified")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let bytes = try photo()
        let digest = await HikingReviewPhotos.digest(bytes)
        let files = [first: directory.appendingPathComponent(first.uuidString),
                     second: directory.appendingPathComponent(second.uuidString)]
        for url in files.values { try bytes.write(to: url) }
        let revision = try JSONDecoder().decode(HikingCloudActivityRevision.self, from: Data("""
            {"activity_id":"\(hike)","server_revision":1,"snapshot_id":"\(UUID())",
             "manifest_hash":"abc","activity_type":"徒步","status":"finished",
             "started_at":"2026-12-12T05:00:00Z","ended_at":"2026-12-12T05:01:00Z",
             "active_s":60,"elapsed_s":60,"distance_m":0,"stats_algorithm_version":"2",
             "waypoints":[{"waypoint_id":"\(marker)","object_revision":1,"name":"山顶","category":"camera",
             "geometry_kind":"point","lon":117,"lat":31,"sequence":0}],
             "attachments":[{"attachment_id":"\(extra)","object_revision":1,"waypoint_id":"\(marker)",
             "role":"waypoint_photo","file_id":"\(second)","size_bytes":\(bytes.count),"sha256":"\(digest)","sort_order":1},
             {"attachment_id":"\(marker)","object_revision":1,"waypoint_id":"\(marker)",
             "role":"waypoint_photo","file_id":"\(first)","size_bytes":\(bytes.count),"sha256":"\(digest)","sort_order":0}],
             "events":[]}
            """.utf8))
        let prepared = try await store.prepareCloudPhotos(revision, files: files, cache: cache)
        _ = try await store.applyCloudRevision(revision, owner: 11, files: files, preparedPhotos: prepared)
        let points = try store.waypoints(for: hike.uuidString)
        XCTAssertEqual(points.count, 1)
        let urls = try XCTUnwrap(points.first).photoURLs
        XCTAssertEqual(urls.map(\.lastPathComponent), [marker.uuidString, extra.uuidString])
        XCTAssertEqual(try urls.map { try Data(contentsOf: $0) }, [bytes, bytes])
        let state = try XCTUnwrap(store.syncActivityState(recordID: hike.uuidString))
        let job = try store.makeFrozenActivityUpload(state: state, activityID: hike)
        XCTAssertTrue(job.attachments.isEmpty)
        XCTAssertEqual(Set(try XCTUnwrap(job.body).attachment_ids), [marker, extra])
    }

    @MainActor func testRestoredPhotoPositionSurvivesRevisionAndAccountSwitch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HikingTrackStore(directory: root)
        store.setCloudVisibility(owner: 11)
        let hike = UUID(), image = UUID(), fileID = UUID()
        let cache = store.cloudRevisionFolder(owner: 11, activity: hike, revision: 1)
        let directory = cache.appendingPathComponent("Verified")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(fileID.uuidString)
        let bytes = try photo()
        try bytes.write(to: file)
        let digest = await HikingReviewPhotos.digest(bytes)
        let revision = try JSONDecoder().decode(HikingCloudActivityRevision.self, from: Data("""
            {"activity_id":"\(hike)","server_revision":1,"snapshot_id":"\(UUID())",
             "manifest_hash":"abc","activity_type":"徒步","status":"finished",
             "started_at":"2026-12-12T05:00:00Z","ended_at":"2026-12-12T05:01:00Z",
             "active_s":60,"elapsed_s":60,"distance_m":0,"stats_algorithm_version":"2",
             "waypoints":[],"attachments":[{"attachment_id":"\(image)","object_revision":1,
             "role":"activity_photo","file_id":"\(fileID)","size_bytes":\(bytes.count),"sha256":"\(digest)",
             "sort_order":0,"segment_id":"field-a","offset_mm":12345}],"events":[]}
            """.utf8))
        let prepared = try await store.prepareCloudPhotos(revision, files: [fileID: file], cache: cache)
        _ = try await store.applyCloudRevision(revision, owner: 11, files: [fileID: file], preparedPhotos: prepared)
        let localSource = try XCTUnwrap(store.restoreSources(owner: 11, activity: hike))
        XCTAssertEqual(localSource.verified.path, directory.path)
        XCTAssertNil(try store.restoreSources(owner: 12, activity: hike))
        let target = root.appendingPathComponent("test-verified")
        let reused = await HikingCloudRestore.reuseVerified([file], at: target, size: bytes.count, sha256: digest)
        XCTAssertTrue(reused)
        XCTAssertEqual(try Data(contentsOf: target), bytes)
        var corrupt = bytes
        corrupt[0] ^= 1
        try corrupt.write(to: target)
        let rejected = await HikingCloudRestore.reuseVerified([target], at: file, size: bytes.count, sha256: digest)
        XCTAssertFalse(rejected)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        try store.saveReview(.init(rating: 5, photoIDs: [image]), recordID: hike.uuidString, draft: false)
        let state = try XCTUnwrap(store.syncActivityState(recordID: hike.uuidString))
        let restored = try XCTUnwrap(store.restoredPublicationPhotos(state: state).first)
        XCTAssertEqual(restored.attachment.segmentID, "field-a")
        XCTAssertEqual(restored.attachment.offsetMM, 12345)
        XCTAssertEqual(restored.url.path, file.path)
        let job = try store.makeFrozenActivityUpload(state: state, activityID: hike)
        let request = try HikingSnapshotRequest(job: job, trackFileID: nil)
        XCTAssertEqual(request.attachments.first?.segment_id, "field-a")
        XCTAssertEqual(request.attachments.first?.offset_mm, 12345)
        XCTAssertEqual(request.attachments.first?.role, "review_photo")
        XCTAssertEqual(request.attachments.first?.file_id, fileID)
        XCTAssertNil(job.track)
        store.setCloudVisibility(owner: 12)
        XCTAssertThrowsError(try store.restoredPublicationPhotos(state: state))
    }

    @MainActor func testRebindingRequiresMatchingDigestAndClearsJustTheFailedTransfer() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HikingTrackStore(directory: root)
        try store.activateSyncOwner(11, includeExisting: false)
        let hike = HikingTrackHeader(activity: "徒步")
        try store.save(hike)
        let bytes = try photo()
        let digest = await HikingReviewPhotos.digest(bytes)
        _ = try store.addWaypoint(to: hike.id, title: "山顶", note: "", symbol: "camera",
                                  location: CLLocation(latitude: 31, longitude: 117), photo: bytes, photoDigest: digest)
        let item = try XCTUnwrap(store.photoTransfers(owner: 11).first)
        try FileManager.default.removeItem(at: item.file)
        try store.failPhoto(item, owner: 11, blocked: true)
        let failed = try XCTUnwrap(store.photoTransfers(owner: 11).first)
        XCTAssertThrowsError(try store.restoreOriginal(failed, owner: 12, verifiedData: bytes, digest: digest))
        XCTAssertThrowsError(try store.restoreOriginal(failed, owner: 11, verifiedData: Data(), digest: "wrong"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: item.file.path))
        try store.restoreOriginal(failed, owner: 11, verifiedData: bytes, digest: digest)
        let retry = try XCTUnwrap(store.photoTransfers(owner: 11, runnable: true).first)
        XCTAssertEqual(retry.id, item.id)
        XCTAssertEqual(retry.attempts, 0)
        XCTAssertEqual(try Data(contentsOf: retry.file), bytes)
    }

    @MainActor func testConfirmedActivityHasPriorityAndBackoffKeepsOtherPhotosRunnable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HikingTrackStore(directory: root)
        try store.activateSyncOwner(11, includeExisting: false)
        let headers = [HikingTrackHeader(activity: "徒步"), HikingTrackHeader(activity: "徒步")]
        for var hike in headers {
            try store.save(hike)
            _ = try store.addWaypoint(to: hike.id, title: "山顶", note: "", symbol: "camera",
                                      location: CLLocation(latitude: 31, longitude: 117), photo: photo())
            hike.endedAt = Date()
            try store.save(hike)
        }
        try store.authorizePublicationSync(headers[1].id, owner: 11)
        let first = try XCTUnwrap(store.photoTransfers(owner: 11, runnable: true).first)
        XCTAssertEqual(first.activity, headers[1].id)
        let now = Date()
        let url = try XCTUnwrap(URL(string: "https://mock.aliyuncs.com/put"))
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil,
                                                     headerFields: ["Retry-After": "120"]))
        XCTAssertThrowsError(try HikingOSSFiles.check(response)) { error in
            XCTAssertEqual((error as? HikingOSSFileError)?.retryDelay, 120)
        }
        try store.failPhoto(first, owner: 11, blocked: false, now: now, retryAfter: 120)
        let queue = try store.photoTransfers(owner: 11, runnable: true)
        XCTAssertEqual(queue.first?.activity, headers[0].id)
        XCTAssertEqual(try XCTUnwrap(queue.last?.retryAt).timeIntervalSince(now), 120, accuracy: 0.001)
    }

    @MainActor func testThirteenPhotosAndOneFailureDoNotInvalidateSuccessfulReceipts() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HikingTrackStore(directory: root)
        try store.activateSyncOwner(22, includeExisting: false)
        let header = HikingTrackHeader(activity: "徒步")
        try store.save(header)
        let bytes = try photo()
        for i in 1...13 {
            _ = try store.addWaypoint(to: header.id, title: "照片 \(i)", note: "", symbol: "camera",
                                      location: CLLocation(latitude: 31.8, longitude: 117.1), photo: bytes)
        }
        let transfers = try store.photoTransfers(owner: 22)
        XCTAssertEqual(transfers.count, 13)
        for item in transfers.dropLast() { try store.acknowledgePhoto(item, owner: 22, fileID: UUID()) }
        try store.failPhoto(try XCTUnwrap(transfers.last), owner: 22, blocked: true)
        let remaining = try store.photoTransfers(owner: 22, pendingOnly: true)
        XCTAssertEqual(remaining.count, 1)
        XCTAssertTrue(remaining.first?.blocked == true)
        XCTAssertEqual(remaining.first?.id, transfers.last?.id)
    }
}

@MainActor
private final class CaptureSnapshotAPI: HikingActivityWriteAPI {
    let track = UUID()
    let backendConfirmedPhoto = UUID()
    var requests: [HikingSnapshotRequest] = []
    func commitSnapshot(activityID: UUID, request: HikingSnapshotRequest) async throws -> HikingSnapshotReceipt {
        requests.append(request)
        return .init(activity_id: activityID, snapshot_id: request.revision.snapshot_id,
                     server_revision: 1, manifest_hash: String(repeating: "b", count: 64), track_file_id: track)
    }

    func delete(activityID: UUID, baseRevision: Int, key: UUID) async throws -> HikingActivityRevisionReceipt {
        XCTFail("Unexpected delete")
        throw HikingActivitySyncError.invalidReceipt
    }
}

extension HikingPhotoTransferTests {
    @MainActor func testSingleSnapshotCommitAfterPhotoReceiptSurvivesRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HikingTrackStore(directory: root)
        store.setCloudVisibility(owner: 11)
        try store.activateSyncOwner(11, includeExisting: false)
        let server = CaptureSnapshotAPI()
        let filesAPI = HKPhotoAPI()
        let files = HikingOSSFiles(api: filesAPI, sourceAccount: { 11 })
        let first = HikingActivitySyncUploader(store: store, ownerID: 11, api: server, files: files, sourceAccount: { 11 })
        var header = HikingTrackHeader(activity: "徒步")
        let id = try XCTUnwrap(UUID(uuidString: header.id))
        try store.save(header)
        let marker = try store.addWaypoint(to: header.id, title: "有照片", note: "", symbol: "camera",
                                           location: CLLocation(latitude: 31.8, longitude: 117.1), photo: photo())
        let photoID = try XCTUnwrap(UUID(uuidString: marker.id))
        header.endedAt = Date()
        try store.save(header)
        // Simulate the already-uploaded track, with one photo still waiting for Wi-Fi.
        try store.execute("UPDATE hike_sync_activity SET track_file_id=? WHERE hike_id=?",
                          [.text(server.track.uuidString), .text(header.id)])
        try await first.flush(activityID: id)
        XCTAssertTrue(server.requests.isEmpty)
        XCTAssertEqual(filesAPI.starts, 0)
        let reopened = try HikingTrackStore(directory: root)
        reopened.setCloudVisibility(owner: 11)
        let state = try XCTUnwrap(reopened.syncActivityState(recordID: header.id))
        XCTAssertTrue(state.isPending)
        let photo = try XCTUnwrap(reopened.photoTransfers(owner: 11, pendingOnly: true).first)
        XCTAssertEqual(photo.id, photoID)
        try reopened.acknowledgePhoto(photo, owner: 11, fileID: server.backendConfirmedPhoto)
        let replay = HikingActivitySyncUploader(store: reopened, ownerID: 11, api: server, files: files, sourceAccount: { 11 })
        try await replay.flush(activityID: id)
        let sent = try XCTUnwrap(server.requests.first)
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(sent)) as? [String: Any])
        let waypoint = try XCTUnwrap((encoded["waypoints"] as? [[String: Any]])?.first)
        XCTAssertEqual(waypoint["waypoint_id"] as? String, marker.id)
        XCTAssertEqual(waypoint["name"] as? String, "有照片")
        XCTAssertNil(waypoint["snapshot_id"])
        XCTAssertNil(encoded["track"])
        XCTAssertEqual(sent.revision.track_file_id, server.track)
        XCTAssertEqual(sent.attachments.first?.file_id, server.backendConfirmedPhoto)
        XCTAssertEqual(sent.shell?.activity_type, "徒步")
        let saved = try XCTUnwrap(reopened.syncActivityState(recordID: header.id))
        XCTAssertEqual(saved.serverRevision, 1)
        XCTAssertEqual(try reopened.photoTransfers(owner: 11).first?.remoteID, server.backendConfirmedPhoto)
        XCTAssertFalse(saved.isPending)
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertNil(try reopened.frozenActivityUpload(ownerID: 11, activityID: id))
    }
}
