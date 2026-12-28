import Foundation

nonisolated struct HikingCloudActivityPage: Decodable, Sendable {
    struct Item: Decodable, Sendable {
        let activityID: UUID
        let serverRevision: Int64
        enum CodingKeys: String, CodingKey {
            case activityID = "activity_id"
            case serverRevision = "server_revision"
        }
    }

    let items: [Item]
    let snapshotCursor: Int64
    let nextPageToken: String?
    enum CodingKeys: String, CodingKey {
        case items
        case snapshotCursor = "snapshot_cursor"
        case nextPageToken = "next_page_token"
    }
}

nonisolated struct HikingCloudActivityChanges: Decodable, Sendable {
    struct Change: Decodable, Sendable {
        enum Kind: String, Decodable, Sendable { case upsert, delete }
        let activityID: UUID
        let revision: Int64
        let kind: Kind
        enum CodingKeys: String, CodingKey {
            case activityID = "activity_id"
            case revision, kind
        }
    }

    let changes: [Change]
    let nextCursor: Int64
    let hasMore: Bool
    enum CodingKeys: String, CodingKey {
        case changes
        case nextCursor = "next_cursor"
        case hasMore = "has_more"
    }
}

nonisolated struct HikingCloudActivityRevision: Codable, Sendable {
    let activityID: UUID
    let serverRevision: Int64
    let snapshotID: UUID
    let manifestHash: String
    let activityType: String
    let status: String
    let startedAt: String
    let endedAt: String?
    let activeSeconds: Double
    let elapsedSeconds: Double
    let movingSeconds: Double?
    let distance: Double
    let ascent: Double?
    let descent: Double?
    let statsAlgorithmVersion: String
    let trackFileID: UUID?
    let referenceActivityUUID: UUID?
    let referenceVersionID: UUID?
    let planUUID: UUID?
    var destinationName: String? = nil
    let destinationAssignment: String?
    let destinationID: UUID?
    let assignmentBoundaryID: UUID?
    let waypoints: [Waypoint]
    let attachments: [Attachment]
    let review: Review?
    let events: [Event]
    let eventsComplete: Bool?

    enum CodingKeys: String, CodingKey {
        case activityID = "activity_id"
        case serverRevision = "server_revision"
        case snapshotID = "snapshot_id"
        case manifestHash = "manifest_hash"
        case activityType = "activity_type"
        case status
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case activeSeconds = "active_s"
        case elapsedSeconds = "elapsed_s"
        case movingSeconds = "moving_s"
        case distance = "distance_m"
        case ascent = "ascent_m"
        case descent = "descent_m"
        case statsAlgorithmVersion = "stats_algorithm_version"
        case trackFileID = "track_file_id"
        case referenceActivityUUID = "reference_activity_uuid"
        case referenceVersionID = "reference_version_id"
        case planUUID = "plan_uuid"
        case destinationName = "destination_name"
        case destinationAssignment = "destination_assignment"
        case destinationID = "destination_id"
        case assignmentBoundaryID = "assignment_boundary_id"
        case waypoints, attachments, review, events
        case eventsComplete = "events_complete"
    }

    struct Event: Codable, Sendable {
        let type: String
        let time: String
    }

    struct Waypoint: Codable, Sendable {
        let id: UUID
        let objectRevision: Int
        let name: String
        let description: String?
        let category: String
        let geometryKind: String
        let longitude: Double
        let latitude: Double
        let observedAt: String?
        let segmentID: String?
        let sequence: Int
        let conditionCodes: [String]?
        let altitude: Double?
        let locationSource: String?
        let horizontalAccuracy: Double?
        let distanceFromStart: Double?
        let startOffset: Double?
        let endOffset: Double?

        enum CodingKeys: String, CodingKey {
            case id = "waypoint_id"
            case objectRevision = "object_revision"
            case name, description, category
            case geometryKind = "geometry_kind"
            case longitude = "lon"
            case latitude = "lat"
            case observedAt = "observed_at"
            case segmentID = "segment_id"
            case sequence
            case conditionCodes = "condition_codes"
            case altitude = "altitude_m"
            case locationSource = "location_source"
            case horizontalAccuracy = "horizontal_accuracy_m"
            case distanceFromStart = "distance_from_start_m"
            case startOffset = "start_offset_m"
            case endOffset = "end_offset_m"
        }
    }

    struct Attachment: Codable, Sendable {
        let id: UUID
        let objectRevision: Int
        let fileID: UUID
        let waypointID: UUID?
        let role: String
        let sortOrder: Int
        let size: Int
        let sha256: String
        let capturedAt: String?
        let mimeType: String?
        let processedMetadata: ImageMetadata?
        var segmentID: String?
        var offsetMM: Int?

        struct ImageMetadata: Codable, Sendable {
            let width: Int?
            let height: Int?
        }

        enum CodingKeys: String, CodingKey {
            case id = "attachment_id"
            case objectRevision = "object_revision"
            case fileID = "file_id"
            case waypointID = "waypoint_id"
            case role
            case sortOrder = "sort_order"
            case size = "size_bytes"
            case sha256
            case capturedAt = "captured_at"
            case mimeType = "mime_type"
            case processedMetadata = "processed_metadata"
            case segmentID = "segment_id"
            case offsetMM = "offset_mm"
        }
    }

    struct Review: Codable, Sendable {
        let rating: Int
        let reasons: [String]
        let notes: String?
        let difficulty: String?
        let conditions: [String]
        let access: [String]
        let parkingCost: String?
        let parkingSize: String?
        let photoIDs: [UUID]
        let coverID: UUID?

        enum CodingKeys: String, CodingKey {
            case rating, reasons, notes, difficulty, conditions, access
            case parkingCost = "parking_cost"
            case parkingSize = "parking_size"
            case photoIDs = "photo_attachment_ids"
            case coverID = "cover_attachment_id"
        }
    }
}

@MainActor
protocol HikingCloudRestoreAPI {
    func activityPage(snapshotCursor: Int64?, pageToken: String?) async throws -> HikingCloudActivityPage
    func activityChanges(cursor: Int64) async throws -> HikingCloudActivityChanges
    func activityRevision(activityID: UUID, revision: Int64) async throws -> HikingCloudActivityRevision
    func revisionFileLinks(activityID: UUID, revision: Int64, fileIDs: [UUID]) async throws -> [HikingOSSDownloadLink]
}

enum HikingCloudImportResult: Equatable {
    case skipped, imported, conflict, awaitingAcknowledgment
}

@MainActor
final class HikingCloudRestore {
    struct Result {
        var restored = 0
        var removed = 0
        var conflicts = 0
        var pendingAcknowledgments = 0
    }

    private let store: HikingTrackStore
    private let owner: Int64
    private let api: any HikingCloudRestoreAPI
    private let transfer = HikingOSSFiles.makeTransferSession()
    private let shouldContinue: () -> Bool

    init(
        store: HikingTrackStore, owner: Int64, api: any HikingCloudRestoreAPI,
        shouldContinue: @escaping () -> Bool = { true }
    ) {
        self.store = store
        self.owner = owner
        self.api = api
        self.shouldContinue = shouldContinue
    }

    @discardableResult
    func restore(retrying selected: UUID? = nil) async throws -> Result {
        try requireCurrentAccount()
        var result = Result()
        // Snapshot the backlog before pulling. A newer revision or tombstone takes precedence.
        let backlog = try store.restoreFailures(owner: owner)
        if let selected {
            if let item = backlog.first(where: { $0.id == selected }) {
                try await restoreItem(item.id, revision: item.revision, into: &result)
            }
            return result
        }
        do {
            try await pull(into: &result)
        } catch let error as HikingActivitySyncAPIError where error.status == 410 {
            try requireCurrentAccount()
            // Current server retains the full log. Replay from zero after the
            // rebuilt snapshot to catch deletions absent from the live list.
            try store.resetCloudRestoreCursor(owner: owner)
            try await pull(into: &result)
        }
        let remaining = try store.restoreFailures(owner: owner)
        let previous = Dictionary(uniqueKeysWithValues: backlog.map { ($0.id, $0) })
        for item in remaining where previous[item.id]?.revision == item.revision &&
            previous[item.id]?.attempts == item.attempts {
            try await restoreItem(item.id, revision: item.revision, into: &result)
        }
        return result
    }

    private func restoreItem(_ id: UUID, revision: Int64, into result: inout Result) async throws {
        do {
            let outcome = try await restore(id, revision: revision)
            try requireCurrentAccount()
            record(outcome, into: &result)
        } catch {
            try requireCurrentAccount()
            switch error {
            case is CancellationError, is TrackStoreError, HikingOSSFileError.accountChanged,
                 HikingOSSFileError.apiStatus(401), HikingOSSFileError.apiStatus(403):
                throw error
            case let apiError as HikingActivitySyncAPIError where [401, 403, 410].contains(apiError.status):
                throw error
            default:
                break
            }
            let reason = (error as? HikingActivitySyncAPIError)?.status == 404
                ? L10n.ui("活动版本或附件暂时不可用") : error.localizedDescription
            try store.deferRestore(owner: owner, id: id, revision: revision, reason: reason)
            return
        }
        try store.resolveRestore(owner: owner, id: id, through: revision)
    }

    private func pull(into result: inout Result) async throws {
        while true {
            try requireCurrentAccount()
            let marker = try store.cloudRestoreCursor(owner: owner)
            guard let cursor = marker.changeCursor else {
                let page = try await api.activityPage(snapshotCursor: marker.snapshotCursor, pageToken: marker.pageToken)
                try requireCurrentAccount()
                guard (marker.snapshotCursor == nil || marker.snapshotCursor == page.snapshotCursor),
                      page.nextPageToken == nil || page.nextPageToken != marker.pageToken else {
                    throw HikingOSSFileError.badResponse
                }
                for item in page.items {
                    try await restoreItem(item.activityID, revision: item.serverRevision, into: &result)
                }
                try requireCurrentAccount()
                try store.saveCloudRestoreCursor(owner: owner, .init(
                    snapshotCursor: page.nextPageToken == nil ? nil : page.snapshotCursor,
                    pageToken: page.nextPageToken,
                    changeCursor: page.nextPageToken == nil ? (marker.replayDeletions ? 0 : page.snapshotCursor) : nil,
                    replayDeletions: marker.replayDeletions
                ))
                continue
            }
            let page = try await api.activityChanges(cursor: cursor)
            try requireCurrentAccount()
            guard page.nextCursor >= cursor, !page.hasMore || page.nextCursor > cursor else {
                throw HikingOSSFileError.badResponse
            }
            for item in page.changes {
                switch item.kind {
                case .upsert:
                    try await restoreItem(item.activityID, revision: item.revision, into: &result)
                case .delete:
                    if let attempted = try store.frozenActivityUpload(ownerID: owner, activityID: item.activityID),
                       attempted.deleteKey != nil, Int64(attempted.baseRevision) + 1 == item.revision {
                        try store.retryOwnCloudReceipt(owner: owner, activity: item.activityID)
                        result.pendingAcknowledgments += 1
                    } else {
                        let outcome = try store.removeCloudActivity(item.activityID, revision: item.revision, owner: owner)
                        if outcome == .imported { result.removed += 1 }
                        if outcome == .conflict { result.conflicts += 1 }
                    }
                    try store.resolveRestore(owner: owner, id: item.activityID, through: item.revision)
                }
            }
            try requireCurrentAccount()
            try store.saveCloudRestoreCursor(owner: owner, .init(changeCursor: page.nextCursor))
            if !page.hasMore { return }
        }
    }

    private func record(_ outcome: HikingCloudImportResult, into result: inout Result) {
        if outcome == .imported { result.restored += 1 }
        if outcome == .conflict { result.conflicts += 1 }
        if outcome == .awaitingAcknowledgment { result.pendingAcknowledgments += 1 }
    }

    private func restore(_ id: UUID, revision serverRevision: Int64) async throws -> HikingCloudImportResult {
        try requireCurrentAccount()
        let disposition = try store.cloudImportDisposition(id, revision: serverRevision, owner: owner)
        guard disposition == .imported || disposition == .conflict else { return .skipped }
        let attempted = disposition == .conflict
            ? try store.frozenActivityUpload(ownerID: owner, activityID: id)
            : nil
        if disposition == .conflict && attempted?.body == nil {
            try store.blockCloudImport(id, revision: serverRevision, owner: owner, deleted: false)
            return .conflict
        }

        let revision = try await api.activityRevision(activityID: id, revision: serverRevision)
        try requireCurrentAccount()
        guard revision.activityID == id, revision.serverRevision == serverRevision else {
            throw HikingOSSFileError.badResponse
        }
        if disposition == .conflict {
            if let attempted, attempted.body?.snapshot_id == revision.snapshotID,
               Int64(attempted.baseRevision) + 1 == serverRevision {
                // The original write can be replayed with its persisted idempotency
                // key. Seeing its cloud revision must not freeze the local queue.
                try store.retryOwnCloudReceipt(owner: owner, activity: id)
                return .awaitingAcknowledgment
            }
            try store.blockCloudImport(id, revision: serverRevision, owner: owner, deleted: false)
            return .conflict
        }
        guard revision.status == "finished" else { return .skipped }
        let downloadRoot = store.cloudRevisionFolder(owner: owner, activity: id, revision: serverRevision)
        let files = try await downloadFiles(revision, cache: downloadRoot)
        let prepared = try await store.prepareCloudPhotos(revision, files: files, cache: downloadRoot)
        try requireCurrentAccount()
        return try await store.applyCloudRevision(revision, owner: owner, files: files, preparedPhotos: prepared)
    }

    private func requireCurrentAccount() throws {
        try Task.checkCancellation()
        guard shouldContinue(), store.isCloudVisible(to: owner) else {
            throw HikingOSSFileError.accountChanged
        }
    }

    private func downloadFiles(
        _ revision: HikingCloudActivityRevision, cache: URL
    ) async throws -> [UUID: URL] {
        let ids = Set(revision.attachments.map(\.fileID) + [revision.trackFileID].compactMap { $0 })
        var ordered = ids.sorted { $0.uuidString < $1.uuidString }
        let directory = cache.appendingPathComponent("Verified", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let attachments = Dictionary(grouping: revision.attachments, by: \.fileID)
        var output: [UUID: URL] = [:]

        // The authorized revision is the source of truth, never an upload URL or OSS ETag.
        let sources = HikingCacheConfiguration.uploadReuseEnabled
            ? try? store.restoreSources(owner: owner, activity: revision.activityID) : nil
        if HikingCacheConfiguration.uploadReuseEnabled {
            for id in ordered where id != revision.trackFileID {
                try requireCurrentAccount()
                guard let items = attachments[id], let item = items.first,
                      items.allSatisfy({ $0.size == item.size && $0.sha256 == item.sha256 }) else {
                    throw HikingOSSFileError.badResponse
                }
                let destination = directory.appendingPathComponent(id.uuidString)
                let photo = sources?.photos[item.id]
                let local = photo?.remoteID == id && photo?.sha256 == item.sha256 ? photo?.file : nil
                let previous = sources?.verified.appendingPathComponent(id.uuidString)
                if await Self.reuseVerified([destination, local, previous].compactMap { $0 }, at: destination,
                                            size: item.size, sha256: item.sha256) {
                    output[id] = destination
                }
            }
            try requireCurrentAccount()
            ordered.removeAll { output[$0] != nil }
        }
        for start in stride(from: 0, to: ordered.count, by: 50) {
            try requireCurrentAccount()
            let batch = Array(ordered[start..<min(start + 50, ordered.count)])
            let links = try await api.revisionFileLinks(
                activityID: revision.activityID, revision: revision.serverRevision, fileIDs: batch
            )
            try requireCurrentAccount()
            guard links.count == batch.count, Set(links.map(\.fileID)) == Set(batch) else {
                throw HikingOSSFileError.badResponse
            }
            for link in links {
                guard link.size > 0, link.size <= 50 * 1024 * 1024,
                      (attachments[link.fileID] ?? []).allSatisfy({
                          $0.size == link.size && $0.sha256 == link.sha256
                      }) else {
                    throw HikingOSSFileError.badResponse
                }
                let destination = directory.appendingPathComponent(link.fileID.uuidString)
                // Track size and SHA-256 arrive only in the authorized link response.
                if link.fileID == revision.trackFileID, let previous = sources?.verified {
                    _ = await Self.reuseVerified([destination, previous.appendingPathComponent(link.fileID.uuidString)],
                                                 at: destination, size: link.size, sha256: link.sha256)
                    try requireCurrentAccount()
                }
                try await ensureDownloaded(link, at: destination)
                output[link.fileID] = destination
            }
        }
        return output
    }

    @concurrent static func reuseVerified(_ sources: [URL], at destination: URL,
                                           size: Int, sha256: String) async -> Bool {
        guard (1...50 * 1024 * 1024).contains(size) else { return false }
        for source in sources {
            guard !Task.isCancelled,
                  let info = try? source.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
                  info.isRegularFile == true, info.isSymbolicLink != true, info.fileSize == size,
                  let bytes = try? Data(contentsOf: source),
                  HikingUploadReuse.matches(bytes, sha256: sha256, byteCount: size) else { continue }
            if source == destination { return true }
            // Independent snapshots survive source deletion or editing. Never mutate the uploaded original.
            do {
                try Task.checkCancellation()
                try bytes.write(to: destination, options: .atomic)
                return true
            } catch { return false }
        }
        return false
    }

    private func ensureDownloaded(_ link: HikingOSSDownloadLink, at destination: URL) async throws {
        try requireCurrentAccount()
        if (try? HikingOSSFiles.verify(destination, size: link.size, sha256: link.sha256)) != nil { return }

        let request = try HikingOSSFiles.signedRequest(link.url, method: "GET")
        let (temporary, response): (URL, URLResponse)
        do {
            (temporary, response) = try await transfer.download(for: request)
        } catch is URLError {
            try Task.checkCancellation()
            throw HikingOSSFileError.connectionInterrupted
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        try requireCurrentAccount()
        try HikingOSSFiles.check(response)
        try HikingOSSFiles.verify(temporary, size: link.size, sha256: link.sha256)
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
    }
}
