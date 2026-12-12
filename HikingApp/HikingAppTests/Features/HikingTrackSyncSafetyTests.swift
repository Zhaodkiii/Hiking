import Foundation
import XCTest
import SQLite3
import zlib
@testable import HikingApp

@MainActor
private final class TrackSyncFixture: HikingCloudRestoreAPI, HikingActivityWriteAPI, HikingOSSFileAPI {
    let ids = [UUID(), UUID(), UUID()]
    var trackID: UUID?
    var unavailable: UUID?
    var requests: [UUID] = []
    var deleteBases: [Int] = []
    var shellCalls = 0
    var beforeShellReply: (() throws -> Void)?
    var committedSnapshot: UUID?
    var changes: [HikingCloudActivityChanges.Change] = []

    func activityPage(snapshotCursor: Int64?, pageToken: String?) async throws -> HikingCloudActivityPage {
        .init(items: ids.map { .init(activityID: $0, serverRevision: 1) }, snapshotCursor: 3, nextPageToken: nil)
    }

    func activityChanges(cursor: Int64) async throws -> HikingCloudActivityChanges {
        .init(changes: changes, nextCursor: cursor + Int64(changes.count), hasMore: false)
    }

    func activityRevision(activityID: UUID, revision: Int64) async throws -> HikingCloudActivityRevision {
        requests.append(activityID)
        if unavailable == activityID {
            throw HikingActivitySyncAPIError(status: 404, businessCode: nil, currentRevision: nil)
        }
        return try JSONDecoder().decode(HikingCloudActivityRevision.self, from: Data("""
            {"activity_id":"\(activityID)","server_revision":\(revision),"snapshot_id":"\(committedSnapshot ?? UUID())",
             "manifest_hash":"abc","activity_type":"徒步","status":"finished",
             "started_at":"2026-12-12T05:00:00Z","ended_at":"2026-12-12T05:01:00Z",
             "active_s":60,"elapsed_s":60,"distance_m":0,"stats_algorithm_version":"2",
             "track_file_id":\(trackID.map { "\"" + $0.uuidString + "\"" } ?? "null"),
             "waypoints":[],"attachments":[],"events":[]}
            """.utf8))
    }

    func revisionFileLinks(activityID: UUID, revision: Int64, fileIDs: [UUID]) async throws -> [HikingOSSDownloadLink] { [] }
    func files(activityID: UUID) async throws -> [HikingOSSFile] { [] }
    func links(activityID: UUID, fileIDs: [UUID]) async throws -> [HikingOSSDownloadLink] { [] }
    func start(_ request: HikingOSSUploadRequest) async throws -> HikingOSSUpload { throw HikingOSSFileError.unavailable }
    func complete(_ uploadID: UUID) async throws -> HikingOSSUpload { throw HikingOSSFileError.unavailable }
    func putWaypoint(activityID: UUID, waypointID: UUID, request: HikingActivityWaypointUpload, key: UUID) async throws { XCTFail() }
    func putAttachment(activityID: UUID, attachmentID: UUID, request: HikingActivityAttachmentUpload, key: UUID) async throws { XCTFail() }

    func putShell(activityID: UUID, request: HikingActivityShellUpload, key: UUID) async throws -> HikingActivityRevisionReceipt {
        shellCalls += 1
        try beforeShellReply?()
        return .init(activity_id: activityID, server_revision: 0)
    }

    func commit(activityID: UUID, request: HikingActivityRevisionUpload, key: UUID) async throws -> HikingActivityRevisionReceipt {
        committedSnapshot = request.snapshot_id
        throw HikingOSSFileError.connectionInterrupted
    }

    func delete(activityID: UUID, baseRevision: Int, key: UUID) async throws -> HikingActivityRevisionReceipt {
        deleteBases.append(baseRevision)
        return .init(activity_id: activityID, server_revision: baseRevision + 1, deleted_at: "2026-12-12T06:00:00Z")
    }
}

nonisolated final class HikingTrackSyncSafetyTests: XCTestCase {
    @MainActor func testRestorePreservesOriginalTimestampsAndSegmentMetadata() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HikingTrackStore(directory: root)
        store.setCloudVisibility(owner: 1)
        let api = TrackSyncFixture()
        let id = api.ids[0], trackID = UUID()
        api.trackID = trackID
        let revision = try await api.activityRevision(activityID: id, revision: 1)
        let url = root.appendingPathComponent("track.gz")
        let bytes = Data("""
            {"schema_version":1,"activity_id":"\(id)","coordinate_system":"WGS84","segments":[
            {"id":"field-a","start_reason":"imported","points":[
            {"lon":119,"lat":32,"time":"2026-12-12T05:00:00Z","speed_mps":3.5},
            {"lon":119.01,"lat":32,"time":"2026-12-12T05:00:00Z"},
            {"lon":119.02,"lat":32}]}]}
            """.utf8)
        let file = try XCTUnwrap(gzopen(url.path, "wb"))
        XCTAssertEqual(bytes.withUnsafeBytes { gzwrite(file, $0.baseAddress, UInt32($0.count)) }, Int32(bytes.count))
        XCTAssertEqual(gzclose(file), Z_OK)
        _ = try await store.applyCloudRevision(revision, owner: 1, files: [trackID: url], preparedPhotos: [:])
        var rows = 0
        try store.query("""
            SELECT count(DISTINCT stamp), count(raw_stamp), count(DISTINCT raw_stamp), max(speed),
                   file_id, start_reason FROM fix_measurement JOIN hike_segment USING(hike) GROUP BY file_id, start_reason
            """, []) { row in
            rows += 1
            XCTAssertEqual(sqlite3_column_int(row, 0), 3)
            XCTAssertEqual(sqlite3_column_int(row, 1), 2)
            XCTAssertEqual(sqlite3_column_int(row, 2), 1)
            XCTAssertEqual(sqlite3_column_double(row, 3), 3.5)
            XCTAssertEqual(HikingTrackStore.text(row, 4), "field-a")
            XCTAssertEqual(HikingTrackStore.text(row, 5), "imported")
        }
        XCTAssertEqual(rows, 1)
    }

    @MainActor func testSegmentLimitKeepsExistingExportIntact() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HikingTrackStore(directory: root)
        var h = HikingTrackHeader(activity: "徒步")
        h.endedAt = h.startedAt.addingTimeInterval(5000)
        try store.save(h)
        try store.execute("""
            WITH RECURSIVE seq(i) AS (SELECT 0 UNION ALL SELECT i+1 FROM seq WHERE i<4096)
            INSERT INTO fix(hike,segment,stamp,lat,lon,altitude,hacc,vacc)
            SELECT ?,i,i+1700000000,32,119,10,5,3 FROM seq
            """, [.text(h.id)])
        let url = root.appendingPathComponent("track.gz")
        let previous = Data("previous".utf8)
        try previous.write(to: url)
        XCTAssertThrowsError(try store.backupSources(recordID: h.id, trackURL: url)) {
            XCTAssertTrue($0 is HikingTrackCapacityError)
        }
        XCTAssertEqual(try Data(contentsOf: url), previous)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasSuffix(".part") })
    }

    @MainActor func testMissingRevisionDoesNotBlockPageAndRetryIsScoped() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HikingTrackStore(directory: root)
        store.setCloudVisibility(owner: 1)
        let api = TrackSyncFixture()
        let failed = api.ids[1]
        api.unavailable = failed
        let restore = HikingCloudRestore(store: store, owner: 1, api: api)
        let result = try await restore.restore()
        XCTAssertEqual(result.restored, 2)
        XCTAssertEqual(try store.restoreFailures(owner: 1).map(\.id), [failed])
        XCTAssertTrue(try store.restoreFailures(owner: 2).isEmpty)
        XCTAssertEqual(try store.cloudRestoreCursor(owner: 1).changeCursor, 3)
        api.unavailable = nil
        api.requests = []
        _ = try await restore.restore(retrying: failed)
        XCTAssertEqual(api.requests, [failed])
        XCTAssertTrue(try store.restoreFailures(owner: 1).isEmpty)
        XCTAssertEqual(try store.records().count, 3)
        XCTAssertTrue(try store.records().allSatisfy { $0.statsVersion == "2" })
        try store.deferRestore(owner: 1, id: failed, revision: 2, reason: "missing")
        api.changes = [.init(activityID: failed, revision: 3, kind: .delete)]
        _ = try await restore.restore()
        XCTAssertTrue(try store.restoreFailures(owner: 1).isEmpty)
        XCTAssertEqual(try store.records().count, 2)
        XCTAssertEqual(api.requests, [failed])
    }

    @MainActor func testDeletingDuringUploadOrAfterLostCommitNeverResubmits() async throws {
        for lostReceipt in [false, true] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let store = try HikingTrackStore(directory: root)
            store.setCloudVisibility(owner: 1)
            try store.activateSyncOwner(1, includeExisting: false)
            var h = HikingTrackHeader(activity: "徒步")
            h.endedAt = h.startedAt.addingTimeInterval(10)
            try store.save(h)
            let id = try XCTUnwrap(UUID(uuidString: h.id))
            let api = TrackSyncFixture()
            let files = HikingOSSFiles(api: api, root: root, sourceAccount: { 1 })
            let uploader = HikingActivitySyncUploader(store: store, ownerID: 1, api: api, files: files, sourceAccount: { 1 })
            XCTAssertTrue(try store.deletionPropagates(recordID: h.id))
            if lostReceipt {
                do { try await uploader.flush(activityID: id); XCTFail("Expected interrupted commit") }
                catch HikingOSSFileError.connectionInterrupted {}
                try store.delete(h.id)
            } else {
                api.unavailable = id
                api.beforeShellReply = { try store.delete(h.id) }
            }
            try await uploader.flush(activityID: id)
            XCTAssertEqual(api.shellCalls, 1)
            XCTAssertEqual(api.deleteBases, [lostReceipt ? 1 : 0])
            XCTAssertEqual(api.committedSnapshot != nil, lostReceipt)
            XCTAssertFalse(try XCTUnwrap(store.syncActivityState(recordID: h.id)).isPending)
            XCTAssertNil(try store.frozenActivityUpload(ownerID: 1, activityID: id))
        }
    }

    @MainActor func testCleanupSurvivesInterruptionAfterDatabaseDeletion() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HikingTrackStore(directory: root)
        var h = HikingTrackHeader(activity: "徒步")
        h.endedAt = Date()
        try store.save(h)
        let folder = root.appendingPathComponent(HikingOSSFiles.directoryName).appendingPathComponent(h.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try store.execute("DELETE FROM hike WHERE id=?", [.text(h.id)])
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        let reopened = try HikingTrackStore(directory: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        try reopened.runPendingCleanup()
        try reopened.query("SELECT * FROM hike_file_cleanup") { _ in XCTFail("Cleanup still pending") }
    }
}
