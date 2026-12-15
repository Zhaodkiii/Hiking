import Foundation

enum HikingActivitySyncError: LocalizedError {
    case conflict, invalidReceipt

    var errorDescription: String? {
        switch self {
        case .conflict: "云端活动已有变更，本机内容保留，等待核对。"
        case .invalidReceipt: "服务端同步回执无效，待办仍保存在本机。"
        }
    }
}

/// Persists the local snapshot before any network request and keeps its operation keys across retries.
@MainActor
final class HikingActivitySyncUploader {
    private let store: HikingTrackStore
    private let ownerID: Int64
    private let api: any HikingActivityWriteAPI
    private let files: HikingOSSFiles
    private let sourceAccount: () throws -> Int64
    private var active = Set<UUID>()
    var activityChanged: ((Set<UUID>) -> Void)?
    private struct SupersededByDeletion: Error {}

    init(
        store: HikingTrackStore, ownerID: Int64, api: any HikingActivityWriteAPI,
        files: HikingOSSFiles, sourceAccount: @escaping () throws -> Int64
    ) {
        self.store = store
        self.ownerID = ownerID
        self.api = api
        self.files = files
        self.sourceAccount = sourceAccount
    }

    func setActiveConsent(includeExisting: Bool) throws {
        try requireAccount()
        try store.activateSyncOwner(ownerID, includeExisting: includeExisting)
    }

    func clearActiveConsent() throws {
        try store.deactivateSyncOwner(ownerID)
    }

    func claim(recordID: String) throws {
        try requireAccount()
        try store.claimActivityForSync(recordID, ownerID: ownerID)
    }

    func status(recordID: String) throws -> HikingActivitySyncState? {
        try requireAccount()
        let state = try store.syncActivityState(recordID: recordID)
        return state?.ownerID == ownerID ? state : nil
    }

    /// Normally due tasks are retried when reachability returns or the app enters the foreground.
    func drain(ignoreBackoff: Bool = false, allowed: Set<String>? = nil, waitForPhotos: Bool = false) async {
        guard (try? requireAccount()) != nil,
              let ready = try? store.pendingActivitySync(ownerID: ownerID, dueOnly: !ignoreBackoff) else { return }
        for state in ready where state.deleted || !state.exceedsCapacity {
            if Task.isCancelled { return }
            if let allowed {
                guard allowed.contains(state.recordID),
                      (try? store.publicationSyncIDs(owner: ownerID).contains(state.recordID)) == true else { continue }
            }
            if waitForPhotos, !state.deleted,
               (try? store.photoTransfers(owner: ownerID, activity: state.recordID, pendingOnly: true).isEmpty) != true { continue }
            guard let activityID = UUID(uuidString: state.recordID) else { continue }
            do {
                try await flush(activityID: activityID, revisionLimit: allowed != nil ? state.localRevision : nil, waitForPhotos: waitForPhotos)
            } catch {
                // flush has already stored the failure on the durable row.
            }
        }
    }

    /// Explicit retry for a specific activity ignores a transient backoff.
    func flush(activityID: UUID, revisionLimit: Int? = nil, waitForPhotos: Bool = false) async throws {
        try requireAccount()
        guard active.insert(activityID).inserted else { throw HikingOSSFileError.busy }
        activityChanged?(active)
        defer {
            active.remove(activityID)
            activityChanged?(active)
        }
        while let state = try store.pendingActivitySync(
            ownerID: ownerID, recordID: activityID.uuidString, dueOnly: false
        ).first {
            try requireAccount()
            if let revisionLimit, state.localRevision != revisionLimit { return }
            if waitForPhotos, !state.deleted,
               try !store.photoTransfers(owner: ownerID, activity: state.recordID, pendingOnly: true).isEmpty { return }
            guard !state.hasConflict else { throw HikingActivitySyncError.conflict }
            do {
                try await send(state, activityID: activityID)
            } catch is SupersededByDeletion {
                continue
            } catch {
                if !Task.isCancelled, (try? sourceAccount()) == ownerID {
                    let conflict = (error as? HikingActivitySyncError) == .conflict
                        || (error as? HikingActivitySyncAPIError)?.businessCode == "REVISION_CONFLICT"
                        || (error as? HikingActivitySyncAPIError)?.businessCode == "ACTIVITY_IDENTITY_CONFLICT"
                        || (error as? HikingActivitySyncAPIError)?.businessCode == "ACTIVITY_NOT_FOUND"
                    try? store.noteActivitySyncFailure(
                        state, message: conflict ? "cloud_revision_conflict" : error.localizedDescription,
                        capacityExceeded: error is HikingTrackCapacityError,
                        retryAt: conflict ? nil : Date().addingTimeInterval(15)
                    )
                }
                throw error
            }
        }
    }

    private func requireAccount() throws {
        try Task.checkCancellation()
        guard try sourceAccount() == ownerID else { throw HikingOSSFileError.accountChanged }
    }

    private func send(_ state: HikingActivitySyncState, activityID: UUID) async throws {
        let directory = store.activityUploadJobFolder(ownerID: ownerID, activityID: activityID)
        let job: ActivityFrozenUpload
        if let existing = try store.frozenActivityUpload(ownerID: ownerID, activityID: activityID) {
            if existing.localRevision <= state.ackedRevision {
                try FileManager.default.removeItem(at: directory)
                return
            }
            if state.deleted, existing.deleteKey == nil {
                // Do not replay a frozen upload after the user has deleted the activity.
                // A lost commit response can leave our own next revision on the server.
                if let reader = api as? any HikingCloudRestoreAPI, let snapshot = existing.body?.snapshot_id {
                    do {
                        let next = Int64(existing.baseRevision) + 1
                        let saved = try await reader.activityRevision(activityID: activityID, revision: next)
                        try requireAccount()
                        guard saved.activityID == activityID, saved.serverRevision == next,
                              saved.snapshotID == snapshot else { throw HikingActivitySyncError.conflict }
                        try store.acknowledgeActivitySync(
                            state, revision: existing.localRevision, serverRevision: Int(next),
                            objectRevisions: [:], trackFileID: saved.trackFileID
                        )
                        return
                    } catch let error as HikingActivitySyncAPIError where error.status == 404 {
                        try requireAccount()
                    }
                }
                job = try freeze(state, activityID: activityID, directory: directory)
            } else {
                job = existing
            }
        } else {
            job = try freeze(state, activityID: activityID, directory: directory)
        }
        guard job.baseRevision == state.serverRevision else { throw HikingActivitySyncError.conflict }

        if let deleteKey = job.deleteKey {
            let serverRevision: Int
            do {
                let receipt = try await api.delete(activityID: activityID, baseRevision: job.baseRevision, key: deleteKey)
                guard receipt.activity_id == activityID, receipt.server_revision == job.baseRevision + 1,
                      receipt.deleted_at != nil else { throw HikingActivitySyncError.invalidReceipt }
                serverRevision = receipt.server_revision
            } catch let error as HikingActivitySyncAPIError where error.status == 404 && job.baseRevision == 0 {
                // This device removed a queued activity before the server ever received it.
                serverRevision = 0
            }
            try requireAccount()
            try store.acknowledgeActivitySync(
                state, revision: job.localRevision, serverRevision: serverRevision,
                objectRevisions: [:], trackFileID: nil
            )
        } else {
            try await submit(job, state: state, directory: directory)
        }
        try? FileManager.default.removeItem(at: directory)
    }

    private func submit(_ job: ActivityFrozenUpload, state: HikingActivitySyncState, directory: URL) async throws {
        guard let shell = job.shell, let body = job.body else { throw HikingActivitySyncError.invalidReceipt }
        let id = job.activityID
        func validate() throws {
            try requireAccount()
            guard let current = try store.syncActivityState(recordID: state.recordID),
                  current.ownerID == ownerID, current.isPending else { throw HikingActivitySyncError.conflict }
            if current.deleted { throw SupersededByDeletion() }
        }
        try validate()
        if job.baseRevision == 0 {
            let key = try store.ensureActivityShellKey(state)
            let receipt = try await api.putShell(activityID: id, request: shell, key: key)
            try validate()
            guard receipt.activity_id == id else { throw HikingActivitySyncError.invalidReceipt }
        }

        let uploaded = try await files.uploadSnapshot(
            activityID: id, accountID: ownerID, sources: job.sources.map {
                .init(fileID: $0.id, url: directory.appendingPathComponent($0.id.uuidString),
                      purpose: $0.purpose, mimeType: $0.mime, sizeBytes: $0.sizeBytes, sha256: $0.sha256)
            }, validate: validate
        )
        let uploadedByID = Dictionary(uniqueKeysWithValues: uploaded.map { ($0.clientFileUUID, $0.fileID) })
        let trackFile = job.existingTrackFile ?? uploaded.first(where: { $0.purpose == "activity_track" })?.fileID
        let retainedKeys = Set(body.waypoint_ids.map { Self.objectKey("waypoint", $0) }
            + body.attachment_ids.map { Self.objectKey("attachment", $0) })
        var versions = state.objectRevisions.filter { retainedKeys.contains($0.key) }

        for waypoint in job.waypoints {
            try validate()
            try await api.putWaypoint(activityID: id, waypointID: waypoint.id, request: waypoint.body, key: waypoint.key)
            versions[Self.objectKey("waypoint", waypoint.id)] = waypoint.body.object_revision + 1
        }
        for attachment in job.attachments {
            try validate()
            guard let uploadedFile = attachment.existingFileID ?? uploadedByID[attachment.id] else {
                throw HikingActivitySyncError.invalidReceipt
            }
            let update = HikingActivityAttachmentUpload(
                snapshot_id: body.snapshot_id, object_revision: attachment.objectRevision, file_id: uploadedFile,
                role: attachment.role, waypoint_id: attachment.waypointID, sort_order: attachment.sortOrder,
                captured_at: attachment.capturedAt
            )
            try await api.putAttachment(activityID: id, attachmentID: attachment.id, request: update, key: attachment.key)
            versions[Self.objectKey("attachment", attachment.id)] = attachment.objectRevision + 1
        }

        try validate()
        var request = body
        request.track_file_id = trackFile
        let receipt = try await api.commit(activityID: id, request: request, key: job.commitKey)
        try requireAccount()
        guard receipt.activity_id == id, receipt.snapshot_id == body.snapshot_id,
              receipt.server_revision == job.baseRevision + 1,
              receipt.manifest_hash?.count == 64 else { throw HikingActivitySyncError.invalidReceipt }
        try store.acknowledgeActivitySync(
            state, revision: job.localRevision, serverRevision: receipt.server_revision,
            objectRevisions: versions, trackFileID: trackFile
        )
    }

    private func freeze(_ state: HikingActivitySyncState, activityID: UUID, directory: URL) throws -> ActivityFrozenUpload {
        // A partial directory without the durable index was never sent.
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        let job: ActivityFrozenUpload
        if state.deleted {
            job = ActivityFrozenUpload(
                activityID: activityID, localRevision: state.localRevision, baseRevision: state.serverRevision,
                commitKey: UUID(), deleteKey: UUID(), sources: [], waypoints: [], attachments: []
            )
        } else {
            let source = directory.appendingPathComponent("track.json.gz")
            job = try store.makeFrozenActivityUpload(state: state, activityID: activityID, directory: directory, track: source)
            try? FileManager.default.removeItem(at: source)
        }
        try JSONEncoder().encode(job).write(
            to: directory.appendingPathComponent("job.json"),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
        return job
    }

    static func objectKey(_ kind: String, _ objectID: UUID) -> String {
        "\(kind):\(objectID.uuidString)"
    }
}

struct ActivityFrozenUpload: Codable {
    let activityID: UUID
    let localRevision: Int
    let baseRevision: Int
    let commitKey: UUID
    var deleteKey: UUID?
    var existingTrackFile: UUID?
    var shell: HikingActivityShellUpload?
    var body: HikingActivityRevisionUpload?
    let sources: [Source]
    let waypoints: [Waypoint]
    let attachments: [Attachment]

    struct Source: Codable {
        let id: UUID
        let mime: String
        let purpose: String
        var sizeBytes: Int?
        var sha256: String?
    }

    struct Waypoint: Codable {
        let id: UUID
        let key: UUID
        let body: HikingActivityWaypointUpload
    }

    struct Attachment: Codable {
        let id: UUID
        let key: UUID
        let objectRevision: Int
        let role: String
        let waypointID: UUID?
        let sortOrder: Int
        var existingFileID: UUID?
        var capturedAt: String?
    }
}
