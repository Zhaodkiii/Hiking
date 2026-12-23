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
    var verifying = false
    var mismatched = false
    var statusChecks = 0
    private var manifest: HikingOSSUploadRequest?

    private func reply(_ request: HikingOSSUploadRequest, _ state: String) -> HikingOSSUpload {
        .init(uploadID: uploadID, fileID: fileID, state: state,
              url: fresh ? URL(string: "https://mock.oss-cn-hangzhou.aliyuncs.com/put") : nil,
              headers: ["Content-Type": request.mimeType, "x-oss-object-acl": "private", "x-oss-forbid-overwrite": "true",
                        "Content-Length": String(request.sizeBytes), "Content-MD5": request.contentMD5 ?? ""], isNew: fresh,
              clientFileUUID: mismatched ? UUID() : request.clientFileUUID, sizeBytes: request.sizeBytes, sha256: request.sha256)
    }

    func start(_ request: HikingOSSUploadRequest) async throws -> HikingOSSUpload {
        starts += 1
        manifest = request
        if request.purpose == "activity_track" {
            XCTAssertEqual(request.clientFileUUID, request.activityID)
            XCTAssertEqual(request.mimeType, "application/gzip")
            XCTAssertEqual(request.sha256.count, 64)
            return reply(request, verifying ? "verifying" : "ready")
        }
        XCTAssertEqual(request.purpose, "activity_photo")
        XCTAssertEqual(request.mimeType, "image/jpeg")
        XCTAssertEqual(request.sha256.count, 64)
        XCTAssertEqual(Data(base64Encoded: request.contentMD5 ?? "")?.count, 16)
        return reply(request, "pending")
    }

    func status(_ uploadID: UUID) async throws -> HikingOSSUpload {
        XCTAssertEqual(uploadID, self.uploadID)
        statusChecks += 1
        return reply(try XCTUnwrap(manifest), "ready")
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

nonisolated final class HikingPhotoTransferTests: XCTestCase {
    @MainActor func testConfirmedTrackReusesSessionWithoutOpeningBytesOrCompletingAgain() async throws {
        let api = HKPhotoAPI()
        let files = HikingOSSFiles(api: api, sourceAccount: { 11 })
        let fileID = try await files.uploadTrack(activityID: UUID(), owner: 11,
            file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            size: 1024, sha256: String(repeating: "a", count: 64), validate: {})
        XCTAssertEqual(fileID, api.fileID)
        XCTAssertEqual(api.starts, 1)
        XCTAssertEqual(api.confirmations, 0)
    }

    @MainActor func testVerifyingTrackOnlyPollsStatusAndRejectsMismatchedReceipt() async throws {
        let api = HKPhotoAPI()
        api.verifying = true
        let files = HikingOSSFiles(api: api, sourceAccount: { 11 })
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let digest = String(repeating: "a", count: 64)
        let result = try await files.uploadTrack(activityID: UUID(), owner: 11, file: file, size: 1024,
                                                 sha256: digest, validate: {})
        XCTAssertEqual(result, api.fileID)
        XCTAssertEqual(api.statusChecks, 1)
        XCTAssertEqual(api.confirmations, 0)
        api.mismatched = true
        do {
            _ = try await files.uploadTrack(activityID: UUID(), owner: 11, file: file, size: 1024,
                                            sha256: digest, validate: {})
            XCTFail("A receipt for a different source must not be accepted")
        } catch HikingOSSFileError.badResponse {}
        XCTAssertEqual(api.statusChecks, 1)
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
        XCTAssertEqual(api.statusChecks, 1)
        try reopened.acknowledgePhoto(retry, owner: 12, fileID: UUID())
        XCTAssertTrue(try reopened.isPending(retry, owner: 11))
        try reopened.acknowledgePhoto(retry, owner: 11, fileID: receipt)
        XCTAssertTrue(try reopened.photoTransfers(owner: 11, pendingOnly: true).isEmpty)
        header.endedAt = header.startedAt.addingTimeInterval(90)
        try reopened.save(header)
        let state = try XCTUnwrap(reopened.syncActivityState(recordID: header.id))
        let id = try XCTUnwrap(UUID(uuidString: header.id))
        let job = try reopened.makeFrozenActivityUpload(state: state, activityID: id,
                                                        directory: root, track: root.appendingPathComponent("track.gz"))
        XCTAssertTrue(job.sources.isEmpty)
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
        let job = try store.makeFrozenActivityUpload(state: state, activityID: hike, directory: root,
                                                      track: root.appendingPathComponent("track.gz"))
        let request = try HikingPendingSnapshotRequest(job: job, trackFileID: nil)
        XCTAssertEqual(request.attachments.first?.segment_id, "field-a")
        XCTAssertEqual(request.attachments.first?.offset_mm, 12345)
        XCTAssertEqual(request.attachments.first?.role, "review_photo")
        XCTAssertEqual(request.attachments.first?.file_id, fileID)
        XCTAssertTrue(job.sources.isEmpty)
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
    let trackSHA = String(repeating: "a", count: 64)
    let backendConfirmedPhoto = UUID()
    var requests: [HikingPendingSnapshotRequest] = []
    var lookups = 0
    var ready = false

    func putShell(activityID: UUID, request: HikingActivityShellUpload, key: UUID) async throws -> HikingActivityRevisionReceipt {
        .init(activity_id: activityID, server_revision: 0)
    }

    func registerSnapshot(activityID: UUID, request: HikingPendingSnapshotRequest) async throws -> HikingPendingSnapshotReceipt {
        requests.append(request)
        return try result(activityID: activityID, snapshotID: request.revision.snapshot_id)
    }

    func pendingSnapshot(activityID: UUID, snapshotID: UUID) async throws -> HikingPendingSnapshotReceipt {
        lookups += 1
        return try result(activityID: activityID, snapshotID: snapshotID)
    }

    private func result(activityID: UUID, snapshotID: UUID) throws -> HikingPendingSnapshotReceipt {
        let request = try XCTUnwrap(requests.first(where: { $0.revision.snapshot_id == snapshotID }))
        var hashes = [String: String]()
        for photo in request.attachments {
            hashes[photo.attachment_id.uuidString.lowercased()] = try XCTUnwrap(photo.sha256)
        }
        return .init(activity_id: activityID, snapshot_id: snapshotID, state: ready ? "ready" : "pending",
                     server_revision: ready ? 1 : nil, manifest_hash: ready ? String(repeating: "b", count: 64) : nil,
                     track_file_id: track, track_sha256: trackSHA, photo_hashes: hashes,
                     photo_file_ids: ready ? hashes.mapValues { _ in backendConfirmedPhoto } : nil)
    }

    func delete(activityID: UUID, baseRevision: Int, key: UUID) async throws -> HikingActivityRevisionReceipt {
        XCTFail("Unexpected delete")
        throw HikingActivitySyncError.invalidReceipt
    }
}

extension HikingPhotoTransferTests {
    @MainActor func testPendingManifestPrecedesUploadAndResumesViaGetAfterRestart() async throws {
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
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertEqual(filesAPI.starts, 0)
        let sent = try XCTUnwrap(server.requests.first)
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(sent)) as? [String: Any])
        let waypoint = try XCTUnwrap((encoded["waypoints"] as? [[String: Any]])?.first)
        XCTAssertEqual(waypoint["waypoint_id"] as? String, marker.id)
        XCTAssertEqual(waypoint["name"] as? String, "有照片")
        XCTAssertNil(waypoint["snapshot_id"])
        XCTAssertNil(encoded["track"])
        XCTAssertEqual(sent.revision.track_file_id, server.track)
        XCTAssertEqual(sent.attachments.first?.client_file_uuid, photoID)
        XCTAssertEqual(sent.attachments.first?.sha256?.count, 64)
        XCTAssertNil(sent.attachments.first?.file_id)
        let reopened = try HikingTrackStore(directory: root)
        reopened.setCloudVisibility(owner: 11)
        let state = try XCTUnwrap(reopened.syncActivityState(recordID: header.id))
        XCTAssertTrue(state.isPending)
        let registered = try XCTUnwrap(reopened.confirmedPublicationSnapshot(state: state))
        XCTAssertEqual(registered.photoSHA256[photoID], sent.attachments.first?.sha256)
        XCTAssertEqual(registered.trackSHA256, server.trackSHA)
        XCTAssertFalse(FileManager.default.fileExists(atPath: reopened.activityUploadJobFolder(ownerID: 11, activityID: id)
            .appendingPathComponent(marker.id).path))
        let replay = HikingActivitySyncUploader(store: reopened, ownerID: 11, api: server, files: files, sourceAccount: { 11 })
        XCTAssertEqual(try reopened.photoTransfers(owner: 11, pendingOnly: true).count, 1)
        server.ready = true
        try await replay.flush(activityID: id)
        let saved = try XCTUnwrap(reopened.syncActivityState(recordID: header.id))
        XCTAssertEqual(saved.serverRevision, 1)
        XCTAssertEqual(try reopened.photoTransfers(owner: 11).first?.remoteID, server.backendConfirmedPhoto)
        XCTAssertFalse(saved.isPending)
        XCTAssertEqual(try reopened.confirmedPublicationSnapshot(state: saved), registered)
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertEqual(server.lookups, 1)
        XCTAssertNil(try reopened.frozenActivityUpload(ownerID: 11, activityID: id))
    }
}
