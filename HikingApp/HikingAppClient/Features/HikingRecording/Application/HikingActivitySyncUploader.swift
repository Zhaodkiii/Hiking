import Foundation

enum HikingActivitySyncError: LocalizedError {
    case conflict, invalidReceipt

    var errorDescription: String? {
        switch self {
        case .conflict: L10n.ui("云端活动已有变更，本机内容保留，等待核对。")
        case .invalidReceipt: L10n.ui("服务端同步回执无效，待办仍保存在本机。")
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
    private struct WaitingForFiles: Error {}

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
    func drain(ignoreBackoff: Bool = false, allowed: Set<String>? = nil) async {
        guard (try? requireAccount()) != nil,
              let ready = try? store.pendingActivitySync(ownerID: ownerID, dueOnly: !ignoreBackoff) else { return }
        for state in ready where state.deleted || !state.exceedsCapacity {
            if Task.isCancelled { return }
            if let allowed {
                guard allowed.contains(state.recordID),
                      (try? store.publicationSyncIDs(owner: ownerID).contains(state.recordID)) == true else { continue }
            }
            guard let activityID = UUID(uuidString: state.recordID) else { continue }
            do {
                try await flush(activityID: activityID, revisionLimit: allowed != nil ? state.localRevision : nil)
            } catch {
                // flush has already stored the failure on the durable row.
            }
        }
    }

    /// Explicit retry for a specific activity ignores a transient backoff.
    func flush(activityID: UUID, revisionLimit: Int? = nil) async throws {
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
            guard !state.hasConflict else { throw HikingActivitySyncError.conflict }
            do {
                try await send(state, activityID: activityID)
            } catch is WaitingForFiles {
                return
            } catch is SupersededByDeletion {
                continue
            } catch {
                if !Task.isCancelled, (try? sourceAccount()) == ownerID {
                    let conflict = (error as? HikingActivitySyncError) == .conflict
                        || (error as? HikingActivitySyncAPIError)?.businessCode == "REVISION_CONFLICT"
                        || (error as? HikingActivitySyncAPIError)?.businessCode == "ACTIVITY_IDENTITY_CONFLICT"
                        || (error as? HikingActivitySyncAPIError)?.businessCode == "ACTIVITY_NOT_FOUND"
                    let transient: Bool
                    switch error {
                    case let api as HikingActivitySyncAPIError:
                        transient = api.status >= 500 || [408, 425, 429].contains(api.status)
                    case HikingOSSFileError.apiStatus(let status):
                        transient = status >= 500 || [408, 425, 429].contains(status)
                    case HikingOSSFileError.connectionInterrupted, HikingOSSFileError.busy,
                         HikingOSSFileError.ossStatus,
                         HikingOSSFileError.retryAfter, is URLError:
                        transient = true
                    default:
                        transient = false
                    }
                    let wait = max(15, (error as? HikingOSSFileError)?.retryDelay ?? 0)
                    try? store.noteActivitySyncFailure(
                        state, message: conflict ? "cloud_revision_conflict" : error.localizedDescription,
                        capacityExceeded: error is HikingTrackCapacityError,
                        retryAt: !conflict && transient ? Date().addingTimeInterval(wait) : nil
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
                job = try await freeze(state, activityID: activityID, directory: directory)
            } else if !state.deleted, existing.localRevision < state.localRevision,
                      let previousID = existing.body?.snapshot_id {
                // Resolve an interrupted commit against the next immutable revision.
                if let reader = api as? any HikingCloudRestoreAPI {
                    do {
                        let next = existing.baseRevision + 1
                        let saved = try await reader.activityRevision(activityID: activityID, revision: Int64(next))
                        try requireAccount()
                        guard saved.activityID == activityID, saved.snapshotID == previousID,
                              saved.serverRevision == next else { throw HikingActivitySyncError.conflict }
                        try acknowledge(.init(activity_id: activityID, snapshot_id: previousID, server_revision: next,
                                              manifest_hash: saved.manifestHash, track_file_id: saved.trackFileID),
                                        job: existing, state: state)
                        return
                    } catch let error as HikingActivitySyncAPIError where error.status == 404 {
                        try requireAccount()
                    }
                }
                guard let current = try store.syncActivityState(recordID: state.recordID),
                      current.ownerID == ownerID, !current.deleted, current.localRevision == state.localRevision else {
                    throw SupersededByDeletion()
                }
                job = try await freeze(state, activityID: activityID, directory: directory)
            } else {
                job = existing
            }
        } else {
            job = try await freeze(state, activityID: activityID, directory: directory)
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
        guard job.shell != nil, let body = job.body else { throw HikingActivitySyncError.invalidReceipt }
        let id = job.activityID
        func validate() throws {
            try requireAccount()
            guard let current = try store.syncActivityState(recordID: state.recordID),
                  current.ownerID == ownerID, current.isPending else { throw HikingActivitySyncError.conflict }
            if current.deleted || current.localRevision != job.localRevision { throw SupersededByDeletion() }
        }
        try validate()
        let pending = job.attachments.filter { $0.existingFileID == nil }
        var confirmed = [UUID: UUID]()
        if !pending.isEmpty {
            for item in try store.photoTransfers(owner: ownerID, activity: state.recordID) {
                if let remote = item.remoteID { confirmed[item.id] = remote }
            }
            // The photo outbox wakes sync exactly once when its final receipt arrives.
            guard pending.allSatisfy({ confirmed[$0.id] != nil }) else { throw WaitingForFiles() }
        }
        var trackFile = body.track_file_id
        if let track = job.track {
            guard trackFile == nil else { throw HikingActivitySyncError.invalidReceipt }
            trackFile = try await files.uploadTrack(activityID: id, owner: ownerID,
                file: directory.appendingPathComponent(id.uuidString), size: track.sizeBytes,
                sha256: track.sha256, md5: track.md5, validate: validate)
            try validate()
        }
        let request = try HikingSnapshotRequest(job: job, trackFileID: trackFile, confirmed: confirmed)
        let receipt = try await api.commitSnapshot(activityID: id, request: request)
        try validate()
        guard receipt.track_file_id == trackFile else { throw HikingActivitySyncError.invalidReceipt }
        try acknowledge(receipt, job: job, state: state)
    }

    private func acknowledge(_ receipt: HikingSnapshotReceipt, job: ActivityFrozenUpload,
                             state: HikingActivitySyncState) throws {
        guard let body = job.body, receipt.activity_id == job.activityID, receipt.snapshot_id == body.snapshot_id,
              receipt.server_revision == job.baseRevision + 1,
              receipt.manifest_hash.count == 64 else { throw HikingActivitySyncError.invalidReceipt }
        let retainedKeys = Set(body.waypoint_ids.map { Self.objectKey("waypoint", $0) }
            + body.attachment_ids.map { Self.objectKey("attachment", $0) })
        var versions = state.objectRevisions.filter { retainedKeys.contains($0.key) }
        for waypoint in job.waypoints {
            versions[Self.objectKey("waypoint", waypoint.waypoint_id)] = waypoint.object_revision + 1
        }
        for attachment in job.attachments {
            versions[Self.objectKey("attachment", attachment.id)] = attachment.objectRevision + 1
        }
        try store.acknowledgeActivitySync(state, revision: job.localRevision, serverRevision: receipt.server_revision,
                                          objectRevisions: versions, trackFileID: receipt.track_file_id)
    }

    private func freeze(_ state: HikingActivitySyncState, activityID: UUID, directory: URL) async throws -> ActivityFrozenUpload {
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
                deleteKey: UUID(), track: nil, waypoints: [], attachments: []
            )
        } else {
            var track: ActivityFrozenUpload.Track?
            let prepareTrack = try state.trackFileID == nil && (store.records(matching: state.recordID).first?.pointCount ?? 0) > 0
            if prepareTrack {
                let root = store.directory
                let id = state.recordID
                let files = try store.photoTransfers(owner: ownerID, activity: id)
                guard !files.contains(where: { $0.remoteID == nil }) else { throw WaitingForFiles() }
                let markers = LiveMarker.pack(try store.waypoints(for: id), files: files)
                track = try await Self.compress(directory: root, activityID: activityID, id: id, markers: markers,
                                                target: directory.appendingPathComponent(activityID.uuidString))
                try Task.checkCancellation()
                try requireAccount()
                guard let current = try store.syncActivityState(recordID: id), !current.deleted,
                      current.localRevision == state.localRevision, current.ownerID == ownerID else {
                    throw SupersededByDeletion()
                }
            }
            job = try store.makeFrozenActivityUpload(state: state, activityID: activityID, track: track)
        }
        try JSONEncoder().encode(job).write(
            to: directory.appendingPathComponent("job.json"),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
        return job
    }

    @concurrent private static func compress(directory: URL, activityID: UUID, id: String, markers: [LiveMarker], target: URL) async throws -> ActivityFrozenUpload.Track {
        try HikingTrackStore.exportTrack(directory: directory, activityID: activityID, recordID: id, to: target, markers: markers)
        let (size, hash, md5) = try HikingOSSFiles.inspect(target, withMD5: true)
        guard let md5 else { throw HikingOSSFileError.unavailable }
        return .init(sizeBytes: size, sha256: hash, md5: md5)
    }

    static func objectKey(_ kind: String, _ objectID: UUID) -> String {
        "\(kind):\(objectID.uuidString)"
    }
}

struct ActivityFrozenUpload: Codable {
    let activityID: UUID
    let localRevision: Int
    let baseRevision: Int
    var deleteKey: UUID?
    var shell: HikingActivityShellUpload?
    var body: HikingActivityRevisionUpload?
    let track: Track?
    let waypoints: [HikingActivityWaypointUpload]
    let attachments: [Attachment]

    nonisolated struct Track: Codable, Sendable {
        let sizeBytes: Int
        let sha256: String
        let md5: String
    }

    struct Attachment: Codable {
        let id: UUID
        let objectRevision: Int
        let role: String
        let waypointID: UUID?
        let sortOrder: Int
        var existingFileID: UUID?
        var capturedAt: String?
        var segmentID: String?
        var offsetMM: Int?
    }
}
