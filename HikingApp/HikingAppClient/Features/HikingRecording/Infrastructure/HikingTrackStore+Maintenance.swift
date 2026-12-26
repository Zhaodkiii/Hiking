import Foundation
import SQLite3

struct HikingRestoreFailure: Identifiable {
    let id: UUID
    let revision: Int64
    let reason: String
    let attempts: Int
}

extension HikingTrackStore {
    func installCleanupQueue() throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS hike_file_cleanup(
                hike TEXT NOT NULL, kind TEXT NOT NULL, resource TEXT NOT NULL,
                owner INTEGER, attempts INTEGER NOT NULL DEFAULT 0, last_error TEXT,
                PRIMARY KEY(hike,kind,resource))
            """)
        try execute("""
            CREATE TRIGGER IF NOT EXISTS hike_schedule_extra_cleanup BEFORE DELETE ON hike BEGIN
              INSERT OR IGNORE INTO hike_file_cleanup(hike,kind,resource)
              SELECT OLD.id,'marker',photo_id FROM hike_waypoint_extra JOIN hike_waypoint ON marker=id WHERE hike=OLD.id;
            END
            """)
        // Capture waypoint names before the cascade removes their rows.
        try execute("""
            CREATE TRIGGER IF NOT EXISTS hike_schedule_cleanup BEFORE DELETE ON hike BEGIN
              INSERT OR IGNORE INTO hike_file_cleanup(hike,kind,resource,owner)
              VALUES(OLD.id,'activity',OLD.id,(SELECT owner_id FROM hike_sync_activity WHERE hike_id=OLD.id));
              INSERT OR IGNORE INTO hike_file_cleanup(hike,kind,resource)
              SELECT OLD.id,'marker',id FROM hike_waypoint WHERE hike=OLD.id AND has_photo=1;
            END
            """)
        try execute("""
            CREATE TABLE IF NOT EXISTS hike_restore_failure(
                owner INTEGER NOT NULL, activity TEXT NOT NULL, revision INTEGER NOT NULL,
                reason TEXT NOT NULL, attempts INTEGER NOT NULL, PRIMARY KEY(owner,activity))
            """)
        try? runPendingCleanup()
    }

    func runPendingCleanup() throws {
        var pending: [(String, String, String, Int64?)] = []
        try query("SELECT hike,kind,resource,owner FROM hike_file_cleanup") { row in
            pending.append((Self.text(row, 0), Self.text(row, 1), Self.text(row, 2),
                            sqlite3_column_type(row, 3) == SQLITE_NULL ? nil : sqlite3_column_int64(row, 3)))
        }
        for (record, kind, name, owner) in pending {
            guard let id = UUID(uuidString: record), UUID(uuidString: name) != nil else { continue }
            let key: [Value] = [.text(record), .text(kind), .text(name)]
            var inUse = false
            let marker = kind == "marker"
            let lookup = marker ? "SELECT 1 FROM (SELECT id FROM hike_waypoint UNION ALL SELECT photo_id FROM hike_waypoint_extra) WHERE id=? COLLATE NOCASE"
                                : "SELECT 1 FROM hike WHERE id=? COLLATE NOCASE"
            try query(lookup, [.text(name)]) { _ in inUse = true }
            if !inUse {
                var urls = [URL]()
                if marker {
                    let photo = directory.appendingPathComponent("WaypointPhotos").appendingPathComponent(name)
                    urls.append(contentsOf: [photo, photo.appendingPathExtension("edits")])
                } else {
                    HikingFixJournal.clear(in: directory, activity: record)
                    if let photos = photoFolder(for: record) { urls.append(photos) }
                    if let owner {
                        urls.append(cloudActivityFolder(owner: owner, activity: id))
                        // Frozen uploads own independent copies until the server acknowledges them.
                        if try syncActivityState(recordID: record)?.isPending != true {
                            urls.append(activityUploadJobFolder(ownerID: owner, activityID: id))
                        }
                    }
                }
                do {
                    for url in urls {
                        do { try FileManager.default.removeItem(at: url) }
                        catch CocoaError.fileNoSuchFile { continue }
                    }
                } catch {
                    try execute("""
                        UPDATE hike_file_cleanup SET attempts=attempts+1,last_error=?
                        WHERE hike=? AND kind=? AND resource=?
                        """, [.text(String((error as NSError).code))] + key)
                    continue
                }
            }
            try execute("DELETE FROM hike_file_cleanup WHERE hike=? AND kind=? AND resource=?", key)
        }
    }

    func restoreFailures(owner: Int64) throws -> [HikingRestoreFailure] {
        var failures: [HikingRestoreFailure] = []
        try query("SELECT activity,revision,reason,attempts FROM hike_restore_failure WHERE owner=? ORDER BY activity",
                  [.text(String(owner))]) { row in
            if let id = UUID(uuidString: Self.text(row, 0)) {
                failures.append(.init(id: id, revision: sqlite3_column_int64(row, 1), reason: Self.text(row, 2),
                                      attempts: Int(sqlite3_column_int(row, 3))))
            }
        }
        return failures
    }

    func deferRestore(owner: Int64, id: UUID, revision: Int64, reason: String) throws {
        try execute("""
            INSERT INTO hike_restore_failure(owner,activity,revision,reason,attempts) VALUES(?,?,?,?,1)
            ON CONFLICT(owner,activity) DO UPDATE SET revision=excluded.revision,reason=excluded.reason,
                attempts=CASE WHEN revision=excluded.revision THEN attempts+1 ELSE 1 END
            WHERE revision<=excluded.revision
            """, [.text(String(owner)), .text(id.uuidString), .text(String(revision)), .text(reason)])
    }

    func resolveRestore(owner: Int64, id: UUID, through revision: Int64) throws {
        try execute("DELETE FROM hike_restore_failure WHERE owner=? AND activity=? AND revision<=?",
                    [.text(String(owner)), .text(id.uuidString), .text(String(revision))])
    }
}
