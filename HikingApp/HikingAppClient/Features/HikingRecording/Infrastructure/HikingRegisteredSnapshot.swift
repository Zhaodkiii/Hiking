import Foundation

struct HikingPendingSnapshotInfo: Equatable {
    let snapshotID: UUID
    let localRevision: Int
    let trackFileID: UUID
    let trackSHA256: String
    let photoSHA256: [UUID: String]
}

extension HikingTrackStore {
    func clearRegistrationFailure(_ state: HikingActivitySyncState) throws {
        try execute("""
            UPDATE hike_sync_activity SET next_attempt=NULL,last_error=NULL
            WHERE hike_id=? AND owner_id=? AND local_revision=? AND server_revision=?
              AND COALESCE(last_error,'') NOT IN ('cloud_deleted_conflict','cloud_revision_conflict')
            """, [.text(state.recordID), .text(String(state.ownerID)), .number(Double(state.localRevision)),
                  .number(Double(state.serverRevision))])
    }

    func saveRegistration(_ receipt: HikingPendingSnapshotReceipt, job: ActivityFrozenUpload,
                          state: HikingActivitySyncState) throws {
        guard receipt.activity_id == job.activityID, receipt.snapshot_id == job.body?.snapshot_id,
              let current = try syncActivityState(recordID: state.recordID),
              current.ownerID == state.ownerID, !current.deleted,
              current.serverRevision == job.baseRevision else { throw HikingActivitySyncError.conflict }
        let payload = String(decoding: try JSONEncoder().encode(receipt), as: UTF8.self)
        try execute("""
            INSERT OR REPLACE INTO hike_registered_snapshot(hike,owner,local_revision,base_revision,receipt)
            VALUES(?,?,?,?,?)
            """, [.text(state.recordID), .text(String(state.ownerID)), .number(Double(job.localRevision)),
                  .number(Double(job.baseRevision)), .text(payload)])
    }

    func registration(_ state: HikingActivitySyncState, revision: Int, base: Int) throws -> HikingPendingSnapshotReceipt? {
        var receipt: HikingPendingSnapshotReceipt?
        try query("""
            SELECT receipt FROM hike_registered_snapshot
            WHERE hike=? AND owner=? AND local_revision=? AND base_revision=?
            """, [.text(state.recordID), .text(String(state.ownerID)), .number(Double(revision)), .number(Double(base))]) {
            receipt = try JSONDecoder().decode(HikingPendingSnapshotReceipt.self, from: Data(Self.text($0, 0).utf8))
        }
        return receipt
    }

    func confirmedPublicationSnapshot(state: HikingActivitySyncState) throws -> HikingPendingSnapshotInfo? {
        let base = state.isPending ? state.serverRevision : state.serverRevision - 1
        guard !state.deleted, !state.hasConflict,
              let receipt = try registration(state, revision: state.localRevision, base: base),
              receipt.activity_id == UUID(uuidString: state.recordID),
              ["pending", "ready"].contains(receipt.state),
              let file = receipt.track_file_id, let track = receipt.track_sha256, track.count == 64,
              let hashes = receipt.photo_hashes else { return nil }
        var photos: [UUID: String] = [:]
        for (key, hash) in hashes {
            guard let id = UUID(uuidString: key), hash.count == 64 else { return nil }
            photos[id] = hash
        }
        return HikingPendingSnapshotInfo(snapshotID: receipt.snapshot_id, localRevision: state.localRevision,
                                         trackFileID: file, trackSHA256: track, photoSHA256: photos)
    }
}
