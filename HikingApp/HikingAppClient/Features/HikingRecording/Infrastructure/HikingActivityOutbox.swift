import Foundation
import SQLite3

struct HikingActivitySyncState {
    let recordID: String
    let ownerID: Int64
    let localRevision: Int
    let ackedRevision: Int
    let serverRevision: Int
    let objectRevisions: [String: Int]
    let trackFileID: UUID?
    let deleted: Bool
    let origin: String
    let shellKey: UUID
    let lastError: String?
    let nextAttempt: Date?

    static let capacityPrefix = "track_capacity:"
    var exceedsCapacity: Bool { lastError?.hasPrefix(Self.capacityPrefix) == true }
    var failureDescription: String? {
        guard let lastError, exceedsCapacity else { return lastError }
        return String(lastError.dropFirst(Self.capacityPrefix.count))
    }
    var isPending: Bool { localRevision > ackedRevision }
    var hasConflict: Bool {
        lastError == "cloud_deleted_conflict" || lastError == "cloud_revision_conflict"
    }
}

extension HikingTrackStore {
    func activityUploadJobFolder(ownerID: Int64, activityID: UUID) -> URL {
        directory.appendingPathComponent("ActivitySyncOutbox", isDirectory: true)
            .appendingPathComponent(String(ownerID), isDirectory: true)
            .appendingPathComponent(activityID.uuidString, isDirectory: true)
    }

    func frozenActivityUpload(ownerID: Int64, activityID: UUID) throws -> ActivityFrozenUpload? {
        let index = activityUploadJobFolder(ownerID: ownerID, activityID: activityID).appendingPathComponent("job.json")
        guard FileManager.default.fileExists(atPath: index.path) else { return nil }
        let upload = try JSONDecoder().decode(ActivityFrozenUpload.self, from: Data(contentsOf: index))
        guard upload.activityID == activityID else { throw HikingActivitySyncError.invalidReceipt }
        return upload
    }

    func installActivityOutbox() throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS hike_sync_activity (
                hike_id TEXT PRIMARY KEY, owner_id INTEGER NOT NULL,
                local_revision INTEGER NOT NULL DEFAULT 0, acked_revision INTEGER NOT NULL DEFAULT 0,
                server_revision INTEGER NOT NULL DEFAULT 0, object_revisions TEXT NOT NULL DEFAULT '{}',
                track_file_id TEXT, deleted INTEGER NOT NULL DEFAULT 0,
                origin TEXT NOT NULL DEFAULT 'local', shell_key TEXT NOT NULL DEFAULT '',
                last_error TEXT, next_attempt REAL
            )
            """)
        try execute("CREATE INDEX IF NOT EXISTS hike_sync_owner ON hike_sync_activity(owner_id, next_attempt, hike_id)")
        try execute("""
            CREATE TABLE IF NOT EXISTS hike_sync_context (
                id INTEGER PRIMARY KEY CHECK(id=1), account_id INTEGER, suspended INTEGER NOT NULL DEFAULT 0
            )
            """)
        // Consent is activated by the current session after opening the database.
        try execute("INSERT OR IGNORE INTO hike_sync_context(id) VALUES(1)")
        try execute("UPDATE hike_sync_context SET account_id=NULL, suspended=0 WHERE id=1")

        try execute("DROP TRIGGER IF EXISTS hike_sync_created")
        try execute("DROP TRIGGER IF EXISTS hike_sync_finished")
        try execute("""
            CREATE TRIGGER hike_sync_created AFTER INSERT ON hike
            WHEN (SELECT suspended=0 AND account_id IS NOT NULL
                  AND (NEW.local_owner IS NULL OR NEW.local_owner=account_id)
                  FROM hike_sync_context WHERE id=1)
            BEGIN
                INSERT OR IGNORE INTO hike_sync_activity(hike_id,owner_id,local_revision)
                SELECT NEW.id,account_id,CASE WHEN NEW.ended IS NULL THEN 0 ELSE 1 END
                FROM hike_sync_context WHERE id=1;
            END
            """)
        try execute("""
            CREATE TRIGGER hike_sync_finished AFTER UPDATE OF ended ON hike
            WHEN NEW.ended IS NOT NULL AND OLD.ended IS NULL
              AND (SELECT suspended=0 FROM hike_sync_context WHERE id=1)
            BEGIN
                UPDATE hike_sync_activity SET local_revision=local_revision+1,next_attempt=NULL
                WHERE hike_id=NEW.id AND deleted=0;
            END
            """)

        // The trigger is part of the user's local save transaction, including independent album saves.
        for table in ["hike_review", "hike_album", "hike_waypoint", "hike_destination"] {
            for operation in ["INSERT", "UPDATE", "DELETE"] {
                let row = operation == "DELETE" ? "OLD" : "NEW"
                let formalOnly = table == "hike_review" ? "AND \(row).draft=0" : ""
                let trigger = "hike_sync_\(table)_\(operation.lowercased())"
                try execute("DROP TRIGGER IF EXISTS " + trigger)
                try execute("""
                    CREATE TRIGGER \(trigger)
                    AFTER \(operation) ON \(table)
                    WHEN (SELECT suspended=0 FROM hike_sync_context WHERE id=1) \(formalOnly)
                    BEGIN
                        UPDATE hike_sync_activity SET
                            local_revision=local_revision+1, next_attempt=NULL
                        WHERE hike_id=\(row).hike AND deleted=0
                            AND EXISTS(SELECT 1 FROM hike WHERE id=\(row).hike AND ended IS NOT NULL);
                    END
                    """)
            }
        }

        try execute("DROP TRIGGER IF EXISTS hike_sync_deleted")
        try execute("""
            CREATE TRIGGER hike_sync_deleted AFTER DELETE ON hike
            WHEN (SELECT suspended=0 FROM hike_sync_context WHERE id=1)
            BEGIN
                UPDATE hike_sync_activity SET
                    local_revision=local_revision+1, deleted=1, next_attempt=NULL
                WHERE hike_id=OLD.id AND deleted=0 AND OLD.ended IS NOT NULL
                    AND COALESCE(last_error,'')!='cloud_deleted_conflict'
                    AND owner_id=(SELECT account_id FROM hike_sync_context WHERE id=1);
                UPDATE hike_sync_activity SET acked_revision=local_revision, next_attempt=NULL, last_error=NULL
                WHERE hike_id=OLD.id AND deleted=0 AND OLD.ended IS NOT NULL
                    AND (owner_id IS NOT (SELECT account_id FROM hike_sync_context WHERE id=1)
                         OR last_error='cloud_deleted_conflict');
                DELETE FROM hike_sync_activity
                WHERE hike_id=OLD.id AND OLD.ended IS NULL AND local_revision=0 AND server_revision=0;
            END
            """)
    }

    func setRemoteSyncWritesSuspended(_ suspended: Bool) throws {
        try execute("UPDATE hike_sync_context SET suspended=? WHERE id=1", [.number(suspended ? 1 : 0)])
    }

    func activateSyncOwner(_ ownerID: Int64, includeExisting: Bool) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            if includeExisting {
                var unclaimed: [String] = []
                try query("""
                    SELECT id FROM hike WHERE ended IS NOT NULL
                    AND NOT EXISTS(SELECT 1 FROM hike_sync_activity WHERE hike_id=hike.id)
                    """) { unclaimed.append(Self.text($0, 0)) }
                for recordID in unclaimed {
                    do { try claimActivityForSync(recordID, ownerID: ownerID) }
                    catch HikingOSSFileError.anotherAccount { continue }
                }
            }
            try execute("UPDATE hike_sync_context SET account_id=? WHERE id=1", [.text(String(ownerID))])
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func deactivateSyncOwner(_ ownerID: Int64) throws {
        try execute("UPDATE hike_sync_context SET account_id=NULL WHERE id=1 AND account_id=?",
                    [.text(String(ownerID))])
    }

    func claimActivityForSync(_ recordID: String, ownerID: Int64) throws {
        try requireLocalOwner(recordID, owner: ownerID)
        try requireFinishedRecord(recordID)
        if let owner = try syncActivityState(recordID: recordID)?.ownerID {
            guard owner == ownerID else { throw HikingOSSFileError.anotherAccount }
            return
        }
        try execute("INSERT INTO hike_sync_activity(hike_id,owner_id,local_revision) VALUES(?,?,1)",
                    [.text(recordID), .text(String(ownerID))])
    }

    func syncActivityState(recordID: String) throws -> HikingActivitySyncState? {
        var result: HikingActivitySyncState?
        var corrupt = false
        try query(Self.syncStateColumns + " WHERE hike_id=?", [.text(recordID)]) { row in
            result = try? Self.decodeSyncState(row)
            corrupt = result == nil
        }
        if corrupt { throw HikingOSSFileError.unavailable }
        return result
    }

    func historySyncStates(owner: Int64?) throws -> [String: HikingActivitySyncState] {
        guard let owner else { return [:] }
        var states: [String: HikingActivitySyncState] = [:]
        var corrupt = false
        try query(Self.syncStateColumns + " WHERE owner_id=? AND deleted=0", [.text(String(owner))]) { row in
            guard let state = try? Self.decodeSyncState(row) else { corrupt = true; return }
            states[state.recordID] = state
        }
        if corrupt { throw HikingOSSFileError.unavailable }
        return states
    }

    /// Count activities, not individual asset transfers. Publication-only consent
    /// applies to exactly one revision and must not expose later private edits.
    func pendingActivityCount(owner: Int64, all: Bool) throws -> Int {
        var count = 0
        try query("""
            SELECT COUNT(*) FROM hike_sync_activity s
            WHERE s.owner_id=? AND s.local_revision>s.acked_revision
              AND (?=1 OR (s.deleted=0 AND EXISTS (
                  SELECT 1 FROM hike_publication_consent c
                  WHERE c.owner=s.owner_id AND c.hike=s.hike_id AND c.revision=s.local_revision
              )))
            """, [.text(String(owner)), .number(all ? 1 : 0)]) {
                count = Int(sqlite3_column_int64($0, 0))
            }
        return count
    }

    func pendingActivitySync(ownerID: Int64, recordID: String? = nil, dueOnly: Bool) throws -> [HikingActivitySyncState] {
        var conditions = ["owner_id=?", "local_revision>acked_revision"]
        var params: [Value] = [.text(String(ownerID))]
        if let recordID {
            conditions.append("lower(hike_id)=lower(?)")
            params.append(.text(recordID))
        }
        if dueOnly {
            conditions.append("(next_attempt IS NULL OR next_attempt<=?)")
            conditions.append("(last_error IS NULL OR last_error NOT IN ('cloud_deleted_conflict','cloud_revision_conflict'))")
            params.append(.number(Date().timeIntervalSince1970))
        }
        var result: [HikingActivitySyncState] = []
        var corrupt = false
        try query(Self.syncStateColumns + " WHERE " + conditions.joined(separator: " AND ") + " ORDER BY hike_id", params) {
            if let state = try? Self.decodeSyncState($0) { result.append(state) } else { corrupt = true }
        }
        if corrupt { throw HikingOSSFileError.unavailable }
        return result
    }

    func ensureActivityShellKey(_ state: HikingActivitySyncState) throws -> UUID {
        if state.shellKey != Self.emptyShellKey { return state.shellKey }
        let key = UUID()
        try execute("UPDATE hike_sync_activity SET shell_key=? WHERE hike_id=? AND owner_id=? AND shell_key=''",
                    [.text(key.uuidString), .text(state.recordID), .text(String(state.ownerID))])
        return try syncActivityState(recordID: state.recordID)?.shellKey ?? key
    }

    func acknowledgeActivitySync(
        _ state: HikingActivitySyncState, revision: Int, serverRevision: Int,
        objectRevisions: [String: Int], trackFileID: UUID?
    ) throws {
        let json = String(decoding: try JSONEncoder().encode(objectRevisions), as: UTF8.self)
        try execute("""
            UPDATE hike_sync_activity SET acked_revision=?, server_revision=?,
                object_revisions=?, track_file_id=?, last_error=NULL, next_attempt=NULL
            WHERE hike_id=? AND owner_id=? AND server_revision=? AND acked_revision<=?
            """, [.number(Double(revision)), .number(Double(serverRevision)), .text(json),
                   trackFileID.map { .text($0.uuidString) } ?? .null, .text(state.recordID),
                   .text(String(state.ownerID)), .number(Double(state.serverRevision)), .number(Double(revision))])
        guard let updated = try syncActivityState(recordID: state.recordID), updated.ownerID == state.ownerID,
              updated.serverRevision == serverRevision, updated.ackedRevision >= revision else {
            throw HikingActivitySyncError.conflict
        }
    }

    func noteActivitySyncFailure(_ state: HikingActivitySyncState, message: String, capacityExceeded: Bool = false, retryAt: Date?) throws {
        try execute("""
            UPDATE hike_sync_activity SET last_error=?,next_attempt=?
            WHERE hike_id=? AND owner_id=? AND acked_revision=? AND server_revision=?
              AND (last_error IS NULL OR last_error NOT IN ('cloud_deleted_conflict','cloud_revision_conflict'))
            """, [.text(capacityExceeded ? HikingActivitySyncState.capacityPrefix + message : message), retryAt.map { .number($0.timeIntervalSince1970) } ?? .null,
                  .text(state.recordID), .text(String(state.ownerID)),
                  .number(Double(state.ackedRevision)), .number(Double(state.serverRevision))])
    }

    private static let emptyShellKey = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    private static let syncStateColumns = """
        SELECT hike_id,owner_id,local_revision,acked_revision,server_revision,object_revisions,
            track_file_id,deleted,origin,shell_key,last_error,next_attempt FROM hike_sync_activity
        """

    private static func decodeSyncState(_ row: OpaquePointer) throws -> HikingActivitySyncState {
        func optional(_ column: Int32) -> String? {
            sqlite3_column_type(row, column) == SQLITE_NULL ? nil : text(row, column)
        }
        return HikingActivitySyncState(
            recordID: text(row, 0), ownerID: sqlite3_column_int64(row, 1),
            localRevision: Int(sqlite3_column_int64(row, 2)), ackedRevision: Int(sqlite3_column_int64(row, 3)),
            serverRevision: Int(sqlite3_column_int64(row, 4)),
            objectRevisions: try JSONDecoder().decode([String: Int].self, from: Data(text(row, 5).utf8)),
            trackFileID: optional(6).flatMap(UUID.init(uuidString:)),
            deleted: sqlite3_column_int(row, 7) != 0, origin: text(row, 8),
            shellKey: UUID(uuidString: text(row, 9)) ?? emptyShellKey,
            lastError: optional(10),
            nextAttempt: sqlite3_column_type(row, 11) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(row, 11))
        )
    }
}

extension HikingTrackStore {
    func deletionPropagates(recordID: String) throws -> Bool {
        var linked = false
        try query("""
            SELECT 1 FROM hike_sync_activity AS activity JOIN hike_sync_context AS context
            ON activity.owner_id=context.account_id
            WHERE context.id=1 AND context.suspended=0 AND activity.hike_id=? AND activity.deleted=0
              AND COALESCE(activity.last_error,'')!='cloud_deleted_conflict'
            """, [.text(recordID)]) { _ in linked = true }
        return linked
    }
}
