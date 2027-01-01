import Foundation
import SQLite3

// One protected database per store. A cache hit never grants access to a new session.
actor CrewReplayCache {
    static let shared = CrewReplayCache()
    typealias Item = CrewPage.Item

    private func database(_ root: URL) throws -> OpaquePointer {
        var db: OpaquePointer?
        var url = root.appendingPathComponent("crew-cache.sqlite")
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE |
            SQLITE_OPEN_FILEPROTECTION_COMPLETE, nil) == SQLITE_OK, let handle = db else {
            sqlite3_close(db)
            throw HikingOSSFileError.unavailable
        }
        do {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
            try TrackSQL.query(handle, """
                CREATE TABLE IF NOT EXISTS peer(scope TEXT, id TEXT, expires REAL, body TEXT,
                PRIMARY KEY(scope,id))
                """, []) { _ in }
            try TrackSQL.query(handle, "DELETE FROM peer WHERE expires<=?",
                               [.number(Date().timeIntervalSince1970)]) { _ in }
            return handle
        } catch { sqlite3_close(handle); throw error }
    }

    func load(_ root: URL, _ scope: String) throws -> [Item] {
        let db = try database(root)
        defer { sqlite3_close(db) }
        var result = [Item]()
        try TrackSQL.query(db, "SELECT body FROM peer WHERE scope=?", [.text(scope)]) { stmt in
            let data = Data(bytes: sqlite3_column_blob(stmt, 0), count: Int(sqlite3_column_bytes(stmt, 0)))
            result.append(try JSONDecoder().decode(Item.self, from: data))
        }
        return result
    }

    func save(_ root: URL, _ scope: String, items: [Item], expires: Double) throws {
        let db = try database(root)
        defer { sqlite3_close(db) }
        try TrackSQL.query(db, "BEGIN IMMEDIATE", []) { _ in }
        var old = Set<String>()
        try TrackSQL.query(db, "SELECT id FROM peer WHERE scope=?", [.text(scope)]) {
            old.insert(String(cString: sqlite3_column_text($0, 0)))
        }
        for item in items {
            let id = item.id.uuidString + ":" + String(item.version)
            if old.remove(id) != nil { continue }
            let body = String(decoding: try JSONEncoder().encode(item), as: UTF8.self)
            try TrackSQL.query(db, "INSERT INTO peer VALUES(?,?,?,?)",
                               [.text(scope),.text(id),.number(min(expires,item.expires ?? expires)),.text(body)]) { _ in }
        }
        for id in old {
            try TrackSQL.query(db, "DELETE FROM peer WHERE scope=? AND id=?", [.text(scope),.text(id)]) { _ in }
        }
        try Task.checkCancellation()
        try TrackSQL.query(db, "COMMIT", []) { _ in }
    }
}

extension CrewPage {
    nonisolated static func merge(_ page: CrewPage, into cache: [Item], tracks: [CrewTrack]) throws -> ([Item],[CrewTrack]) {
        guard page.active else { return ([],[]) }
        var rows = [Item](), result = [CrewTrack]()
        for var item in page.items {
            let old = cache.first { $0.id == item.id }
            if item.points == nil {
                guard let old, old.version == item.version else { throw HikingOSSFileError.badResponse }
                rows.append(old)
                if let ready = tracks.first(where: { $0.id == item.id && $0.version == item.version }) {
                    result.append(ready)
                } else if let track = CrewTrack(item: old) { result.append(track) }
                continue
            }
            if let base = item.base {
                guard let old, old.version == base, let prefix = old.points else { throw HikingOSSFileError.badResponse }
                item.points = prefix + (item.points ?? [])
                item.base = nil
            }
            rows.append(item)
            if let track = CrewTrack(item: item) { result.append(track) }
        }
        return (rows,result)
    }
}
