import Foundation
import SQLite3

struct HikingPhotoCapture {
    struct Position: Equatable {
        let segmentID: String
        let offsetMM: Int
    }

    let hike: String
    let capturedAt: Date
    let position: Position?
}

struct HikingPhotoProgress: Equatable {
    let total: Int
    let uploaded: Int
    let failed: Int
    let waitingForNetwork: Bool
    var isPending: Bool { uploaded < total }
}

struct HikingPhotoTransfer: Identifiable, Sendable {
    let id: UUID
    let activity: String
    let file: URL
    let remoteID: UUID?
    let attempts: Int
    let retryAt: Date?
    let blocked: Bool
    let sha256: String?
}

extension HikingTrackStore {
    // The attachment UUID is also the immutable client_file_uuid. The source path is
    // derived from local IDs, never from a server response or an absolute sandbox path.
    func installPhotoOutbox() throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS hike_photo_transfer (
                hike TEXT NOT NULL REFERENCES hike(id) ON DELETE CASCADE,
                photo_id TEXT NOT NULL, waypoint INTEGER NOT NULL,
                file_id TEXT, sha256 TEXT, attempts INTEGER NOT NULL DEFAULT 0,
                next_at REAL, blocked INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (hike,photo_id))
            """)
        try execute("""
            CREATE TABLE IF NOT EXISTS hike_photo_capture (
                hike TEXT NOT NULL, photo_id TEXT NOT NULL, captured_at REAL NOT NULL,
                segment_id TEXT, offset_mm INTEGER,
                CHECK ((segment_id IS NULL AND offset_mm IS NULL) OR
                       (segment_id IS NOT NULL AND offset_mm IS NOT NULL AND offset_mm >= 0)),
                PRIMARY KEY(hike,photo_id),
                FOREIGN KEY(hike,photo_id) REFERENCES hike_photo_transfer(hike,photo_id) ON DELETE CASCADE)
            """)
        try execute("CREATE INDEX IF NOT EXISTS photo_pending ON hike_photo_transfer(file_id,next_at,hike)")
        try execute("""
            CREATE TABLE IF NOT EXISTS hike_publication_consent (
                hike TEXT PRIMARY KEY REFERENCES hike(id) ON DELETE CASCADE,
                owner INTEGER NOT NULL, revision INTEGER NOT NULL)
            """)
    }

    func captureSegmentID(hike: String, segment: Int, sampledAt: Date) throws -> String? {
        var id: String?
        try query("""
            SELECT s.file_id FROM fix f JOIN hike_segment s ON s.hike=f.hike AND s.segment=f.segment
            WHERE f.hike=? AND f.segment=? AND f.stamp=?
            """, [.text(hike), .number(Double(segment)), .number(sampledAt.timeIntervalSince1970)]) {
            id = Self.text($0, 0)
        }
        return id
    }

    /// Called within the attachment transaction. Gallery imports have no shutter event.
    func recordCapture(_ capture: HikingPhotoCapture?, hike: String, photoID: String) throws {
        guard let capture else { return }
        guard capture.hike == hike else { throw HikingWaypointError.inactive }
        try execute("""
            INSERT INTO hike_photo_capture(hike,photo_id,captured_at,segment_id,offset_mm) VALUES(?,?,?,?,?)
            """, [.text(hike), .text(photoID), .number(capture.capturedAt.timeIntervalSince1970),
                  capture.position.map { .text($0.segmentID) } ?? .null,
                  capture.position.map { .number(Double($0.offsetMM)) } ?? .null])
    }

    func photoCaptures(hike: String) throws -> [UUID: HikingPhotoCapture] {
        var result: [UUID: HikingPhotoCapture] = [:]
        try query("SELECT photo_id,captured_at,segment_id,offset_mm FROM hike_photo_capture WHERE hike=?", [.text(hike)]) { row in
            guard let id = UUID(uuidString: Self.text(row, 0)) else { throw HikingOSSFileError.corruptFile }
            var position: HikingPhotoCapture.Position?
            if sqlite3_column_type(row, 2) != SQLITE_NULL {
                position = .init(segmentID: Self.text(row, 2), offsetMM: Int(sqlite3_column_int64(row, 3)))
            }
            result[id] = .init(hike: hike, capturedAt: Date(timeIntervalSince1970: sqlite3_column_double(row, 1)), position: position)
        }
        return result
    }

    func registerWaypointPhoto(hike: String, id: String, digest: String?) throws {
        try execute("INSERT INTO hike_photo_transfer(hike,photo_id,waypoint,sha256) VALUES(?,?,1,?)",
                    [.text(hike), .text(id), digest.map(Value.text) ?? .null])
    }

    func registerAlbumPhotos(_ ids: [UUID], hike: String) throws {
        var existing = Set<UUID>()
        try query("SELECT photo_id FROM hike_photo_transfer WHERE hike=? AND waypoint=0", [.text(hike)]) {
            if let id = UUID(uuidString: Self.text($0, 0)) { existing.insert(id) }
        }
        let wanted = Set(ids)
        for id in existing.subtracting(wanted) {
            try execute("DELETE FROM hike_photo_transfer WHERE hike=? AND photo_id=? AND waypoint=0",
                        [.text(hike), .text(id.uuidString)])
        }
        for id in wanted.subtracting(existing) {
            let digest = photoFolder(for: hike).flatMap {
                try? String(contentsOf: $0.appendingPathComponent(id.uuidString).appendingPathComponent("sha256"), encoding: .utf8)
            }
            try execute("INSERT INTO hike_photo_transfer(hike,photo_id,waypoint,sha256) VALUES(?,?,0,?)",
                        [.text(hike), .text(id.uuidString), digest.map(Value.text) ?? .null])
        }
    }

    func authorizePublicationSync(_ recordID: String, owner: Int64) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try claimActivityForSync(recordID, ownerID: owner)
            try execute("""
                INSERT OR REPLACE INTO hike_publication_consent(hike,owner,revision)
                SELECT hike_id,owner_id,local_revision FROM hike_sync_activity WHERE hike_id=? AND owner_id=?
                """, [.text(recordID), .text(String(owner))])
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func publicationSyncIDs(owner: Int64) throws -> Set<String> {
        var ids = Set<String>()
        try query("""
            SELECT c.hike FROM hike_publication_consent c JOIN hike_sync_activity s
            ON s.hike_id=c.hike AND s.owner_id=c.owner
            WHERE c.owner=? AND ((c.revision=s.local_revision AND s.local_revision>s.acked_revision) OR (c.revision=1 AND s.local_revision=0)) AND s.deleted=0
            """, [.text(String(owner))]) { ids.insert(Self.text($0, 0)) }
        return ids
    }

    func hasPendingPhotos(owner: Int64, activity: String) throws -> Bool {
        var result = false
        try query("""
            SELECT 1 FROM hike_photo_transfer t JOIN hike_sync_activity s ON s.hike_id=t.hike
            WHERE s.owner_id=? AND s.deleted=0 AND t.hike=? AND t.file_id IS NULL LIMIT 1
            """, [.text(String(owner)), .text(activity)]) { _ in result = true }
        return result
    }

    func unclaimedPhotoCount(_ activity: String) throws -> Int {
        var count = 0
        try query("""
            SELECT count(*) FROM hike_photo_transfer t WHERE t.hike=?
            AND NOT EXISTS(SELECT 1 FROM hike_sync_activity s WHERE s.hike_id=t.hike)
            """, [.text(activity)]) { count = Int(sqlite3_column_int64($0, 0)) }
        return count
    }

    func photoTransfers(owner: Int64, activity: String? = nil, pendingOnly: Bool = false,
                        runnable: Bool = false, consentOnly: Bool = false, teamDraft: String? = nil) throws -> [HikingPhotoTransfer] {
        var rows: [HikingPhotoTransfer] = []
        var sql = """
            SELECT t.hike,t.photo_id,t.waypoint,t.file_id,t.attempts,t.next_at,t.blocked,t.sha256
            FROM hike_photo_transfer t JOIN hike_sync_activity s ON s.hike_id=t.hike
            WHERE s.owner_id=? AND s.deleted=0
            """
        var values: [Value] = [.text(String(owner))]
        if let activity { sql += " AND t.hike=?"; values.append(.text(activity)) }
        if pendingOnly { sql += " AND t.file_id IS NULL" }
        if consentOnly {
            sql += """

                 AND ((t.hike=? AND t.waypoint=1 AND s.local_revision=0) OR EXISTS(
                    SELECT 1 FROM hike_publication_consent c WHERE c.hike=t.hike
                    AND c.owner=s.owner_id AND ((c.revision=s.local_revision AND s.local_revision>s.acked_revision)
                        OR (c.revision=1 AND s.local_revision=0))))
                """
            values.append(teamDraft.map(Value.text) ?? .null)
        }
        // Two active slots plus one lookahead to schedule the next retry.
        if runnable {
            // A published hike jumps ahead of ordinary backups only when due.
            // Future retries must never occupy the slots ahead of runnable work.
            sql += """

                 AND t.blocked=0
                 ORDER BY CASE WHEN COALESCE(t.next_at,0)<=? AND EXISTS(
                    SELECT 1 FROM hike_publication_consent c WHERE c.hike=t.hike
                    AND c.owner=s.owner_id AND ((c.revision=s.local_revision AND s.local_revision>s.acked_revision) OR (c.revision=1 AND s.local_revision=0))
                 ) THEN 0 ELSE 1 END, COALESCE(t.next_at,0), t.rowid LIMIT 3
                """
            values.append(.number(Date().timeIntervalSince1970))
        } else {
            sql += " ORDER BY t.rowid"
        }
        try query(sql, values) { row in
            let hike = Self.text(row, 0)
            guard let id = UUID(uuidString: Self.text(row, 1)), UUID(uuidString: hike) != nil else {
                throw HikingOSSFileError.corruptFile
            }
            let waypoint = sqlite3_column_int(row, 2) != 0
            let file = waypoint ? directory.appendingPathComponent("WaypointPhotos").appendingPathComponent(id.uuidString)
                : photoURL(id, recordID: hike, thumbnail: false)
            guard let file else { throw HikingOSSFileError.unavailable }
            rows.append(.init(id: id, activity: hike, file: file,
                              remoteID: sqlite3_column_type(row, 3) == SQLITE_NULL ? nil : UUID(uuidString: Self.text(row, 3)),
                              attempts: Int(sqlite3_column_int(row, 4)),
                              retryAt: sqlite3_column_type(row, 5) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(row, 5)),
                              blocked: sqlite3_column_int(row, 6) != 0,
                              sha256: sqlite3_column_type(row, 7) == SQLITE_NULL ? nil : Self.text(row, 7)))
        }
        return rows
    }

    func isPending(_ transfer: HikingPhotoTransfer, owner: Int64) throws -> Bool {
        var found = false
        try query("""
            SELECT 1 FROM hike_photo_transfer t JOIN hike_sync_activity s ON s.hike_id=t.hike
            WHERE s.owner_id=? AND s.deleted=0 AND t.hike=? AND t.photo_id=? AND t.file_id IS NULL
            """, [.text(String(owner)), .text(transfer.activity), .text(transfer.id.uuidString)]) { _ in found = true }
        return found
    }

    func rememberDigest(_ digest: String, for transfer: HikingPhotoTransfer, owner: Int64) throws {
        guard try isPending(transfer, owner: owner) else { throw CancellationError() }
        guard transfer.sha256 == nil || transfer.sha256 == digest else { throw HikingOSSFileError.corruptFile }
        try execute("UPDATE hike_photo_transfer SET sha256=? WHERE hike=? AND photo_id=?",
                    [.text(digest), .text(transfer.activity), .text(transfer.id.uuidString)])
    }

    func restoreOriginal(_ transfer: HikingPhotoTransfer, owner: Int64, verifiedData: Data, digest: String) throws {
        guard transfer.sha256 == digest, transfer.blocked, try isPending(transfer, owner: owner) else {
            throw HikingOSSFileError.corruptFile
        }
        try FileManager.default.createDirectory(at: transfer.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try verifiedData.write(to: transfer.file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try execute("UPDATE hike_photo_transfer SET blocked=0,attempts=0,next_at=NULL WHERE hike=? AND photo_id=?",
                    [.text(transfer.activity), .text(transfer.id.uuidString)])
    }

    func acknowledgePhoto(_ transfer: HikingPhotoTransfer, owner: Int64, fileID: UUID) throws {
        guard try isPending(transfer, owner: owner) else { return }
        try execute("""
            UPDATE hike_photo_transfer SET file_id=?,attempts=0,next_at=NULL,blocked=0 WHERE hike=? AND photo_id=?
            """, [.text(fileID.uuidString), .text(transfer.activity), .text(transfer.id.uuidString)])
    }

    func failPhoto(_ transfer: HikingPhotoTransfer, owner: Int64, blocked: Bool, now: Date = .now, retryAfter: TimeInterval? = nil) throws {
        guard try isPending(transfer, owner: owner) else { return }
        let delays = [5.0, 15, 60, 300, 900]
        let delay = delays[min(transfer.attempts, delays.count - 1)] * Double.random(in: 1...1.15)
        try execute("""
            UPDATE hike_photo_transfer SET attempts=attempts+1,next_at=?,blocked=? WHERE hike=? AND photo_id=?
            """, [.number(now.timeIntervalSince1970 + max(delay, retryAfter ?? 0)), .number(blocked ? 1 : 0),
                  .text(transfer.activity), .text(transfer.id.uuidString)])
    }
}

extension HikingTrackStore {
    /// Explicitly authorize this open draft's photos and its first finished snapshot only.
    func authorizeLiveActivity(_ id: String, owner: Int64, publish: Bool = true) throws {
        guard cloudVisibilityOwner == owner, try ownsOpenDraft(id) else { throw HikingOSSFileError.accountChanged }
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("INSERT OR IGNORE INTO hike_sync_activity(hike_id,owner_id,local_revision) VALUES(?,?,0)",
                        [.text(id), .text(String(owner))])
            guard let state = try syncActivityState(recordID: id), state.ownerID == owner,
                  state.localRevision == 0, !state.deleted else { throw HikingOSSFileError.accountChanged }
            // Team consent is in-memory only. Never enqueue a public finished activity.
            if publish {
                try execute("INSERT OR REPLACE INTO hike_publication_consent(hike,owner,revision) VALUES(?,?,1)",
                            [.text(id), .text(String(owner))])
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}
