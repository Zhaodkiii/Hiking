import Foundation
import SQLite3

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
        try execute("CREATE INDEX IF NOT EXISTS photo_pending ON hike_photo_transfer(file_id,next_at,hike)")
        try execute("""
            CREATE TABLE IF NOT EXISTS hike_publication_consent (
                hike TEXT PRIMARY KEY REFERENCES hike(id) ON DELETE CASCADE,
                owner INTEGER NOT NULL, revision INTEGER NOT NULL)
            """)
    }

    func registerWaypointPhoto(hike: String, id: String) throws {
        try execute("INSERT INTO hike_photo_transfer(hike,photo_id,waypoint) VALUES(?,?,1)",
                    [.text(hike), .text(id)])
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
            try execute("INSERT INTO hike_photo_transfer(hike,photo_id,waypoint) VALUES(?,?,0)",
                        [.text(hike), .text(id.uuidString)])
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
            WHERE c.owner=? AND c.revision=s.local_revision AND s.local_revision>s.acked_revision AND s.deleted=0
            """, [.text(String(owner))]) { ids.insert(Self.text($0, 0)) }
        return ids
    }

    func photoTransfers(owner: Int64, activity: String? = nil, pendingOnly: Bool = false) throws -> [HikingPhotoTransfer] {
        var rows: [HikingPhotoTransfer] = []
        var sql = """
            SELECT t.hike,t.photo_id,t.waypoint,t.file_id,t.attempts,t.next_at,t.blocked,t.sha256
            FROM hike_photo_transfer t JOIN hike_sync_activity s ON s.hike_id=t.hike
            WHERE s.owner_id=? AND s.deleted=0
            """
        var values: [Value] = [.text(String(owner))]
        if let activity { sql += " AND t.hike=?"; values.append(.text(activity)) }
        if pendingOnly { sql += " AND t.file_id IS NULL" }
        try query(sql + " ORDER BY t.rowid", values) { row in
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

    func acknowledgePhoto(_ transfer: HikingPhotoTransfer, owner: Int64, fileID: UUID) throws {
        guard try isPending(transfer, owner: owner) else { return }
        try execute("""
            UPDATE hike_photo_transfer SET file_id=?,attempts=0,next_at=NULL,blocked=0 WHERE hike=? AND photo_id=?
            """, [.text(fileID.uuidString), .text(transfer.activity), .text(transfer.id.uuidString)])
    }

    func failPhoto(_ transfer: HikingPhotoTransfer, owner: Int64, blocked: Bool, now: Date = .now) throws {
        guard try isPending(transfer, owner: owner) else { return }
        let delays = [5.0, 15, 60, 300, 900]
        let delay = delays[min(transfer.attempts, delays.count - 1)] * Double.random(in: 1...1.15)
        try execute("""
            UPDATE hike_photo_transfer SET attempts=attempts+1,next_at=?,blocked=? WHERE hike=? AND photo_id=?
            """, [.number(now.timeIntervalSince1970 + delay), .number(blocked ? 1 : 0),
                  .text(transfer.activity), .text(transfer.id.uuidString)])
    }
}
