import Foundation

/// Isolated SQLite connection per account, server, environment and login epoch.
/// Only IDs and sort/index metadata are clear. All display and action data use
/// the same per-directory Keychain and authenticated encryption as ChatStore.
actor NoticeDatabase {
    private let folder: URL?
    private var connection: ChatDatabase?
    private var retired = false
    init(folder: URL?) { self.folder = folder }
    private func store() throws -> ChatDatabase {
        guard !retired else { throw CancellationError() }
        if let connection { return connection }
        let db = try ChatDatabase(
            directory: folder,
            notificationSchema: """
                CREATE TABLE IF NOT EXISTS notice(id TEXT PRIMARY KEY,rev INTEGER,stamp REAL,removed INTEGER,body BLOB);
                CREATE INDEX IF NOT EXISTS by_time ON notice(removed,stamp DESC,id DESC);
                CREATE TABLE IF NOT EXISTS state(key TEXT PRIMARY KEY,body BLOB NOT NULL);
                CREATE TABLE IF NOT EXISTS pending(id TEXT PRIMARY KEY,expires REAL,body BLOB NOT NULL);
                CREATE TABLE IF NOT EXISTS presented(ref TEXT PRIMARY KEY,expires REAL);
                """)
        connection = db
        return db
    }
    func erase() {
        retired = true
        if let connection { connection.erase() } else if let folder { ChatDatabase.removeAccount(at: folder) }
        connection = nil
    }
    func suspend() { connection = nil }
    func put(_ key: String, _ value: NoticeValue) throws {
        let db = try store()
        try db.rows("INSERT OR REPLACE INTO state VALUES (?,?)", [key, try db.seal(value)])
    }
    func get(_ key: String) throws -> NoticeValue {
        let db = try store()
        guard let bytes = try db.rows("SELECT body FROM state WHERE key=?", [key]).first?.first else { return .null }
        return try db.unseal(bytes)
    }
    func recent(_ limit: Int = 90) throws -> [NoticeValue] {
        let db = try store()
        return try db.rows(
            "SELECT body FROM notice WHERE removed=0 AND stamp>? ORDER BY stamp DESC,id DESC LIMIT ?",
            [Date.now.addingTimeInterval(-90 * 86400).timeIntervalSince1970, limit]
        ).map { try db.unseal($0[0]) }
    }
    func merge(_ page: NoticeValue, mode: String) throws {
        let db = try store()
        try db.transaction {
            guard case .list = page["items"], case .list = page["tombstones"],
                !page["next_cursor"].text.isEmpty
            else { throw DestinationAPIError.response }
            if mode == "bootstrap" { try db.rows("DELETE FROM notice") }
            for item in page["items"].values {
                guard let notice = ServiceNotice(item), let revision = Int64(item["revision"].text) else {
                    throw DestinationAPIError.response
                }
                try db.rows(
                    """
                    INSERT INTO notice VALUES (?,?,?,0,?) ON CONFLICT(id) DO UPDATE SET
                        rev=excluded.rev,stamp=excluded.stamp,removed=0,body=excluded.body WHERE excluded.rev > notice.rev
                    """, [notice.id, revision, notice.date.timeIntervalSince1970, try db.seal(item)])
            }
            for item in page["tombstones"].values {
                guard UUID(uuidString: item["id"].text) != nil, let revision = Int64(item["revision"].text) else {
                    throw DestinationAPIError.response
                }
                try db.rows(
                    """
                    INSERT INTO notice VALUES (?,?,?,1,NULL) ON CONFLICT(id) DO UPDATE SET
                        rev=excluded.rev,stamp=excluded.stamp,removed=1,body=NULL WHERE excluded.rev >= notice.rev
                    """, [item["id"].text, revision, Date.now.timeIntervalSince1970])
            }
            if mode != "older" {
                try put("delta", page["delta_cursor"].text.isEmpty ? page["next_cursor"] : page["delta_cursor"])
                if page["snapshot"] != .null { try put("snapshot", page["snapshot"]) }
            }
            if mode != "delta" { try put("older", page["has_more"].bool() ? page["next_cursor"] : .null) }
            if page["counters"]["counter_rev"].integer >= (try get("counters"))["counter_rev"].integer,
                !page["counters"]["counter_rev"].text.isEmpty
            {
                try put("counters", page["counters"])
            }
            try db.rows(
                "DELETE FROM notice WHERE stamp < ?", [Date.now.addingTimeInterval(-90 * 86400).timeIntervalSince1970])
            try db.rows(
                "DELETE FROM notice WHERE id IN (SELECT id FROM notice WHERE removed=0 ORDER BY stamp DESC,id DESC LIMIT -1 OFFSET 2000)"
            )
        }
    }
    func enqueue(_ command: NoticeCommand) throws {
        let db = try store()
        try db.rows(
            "INSERT OR IGNORE INTO pending VALUES (?,?,?)",
            [command.id, command.expires.timeIntervalSince1970, try db.seal(command)])
    }
    func replace(_ command: NoticeCommand) throws {
        let db = try store()
        try db.rows("UPDATE pending SET body=? WHERE id=?", [try db.seal(command), command.id])
    }
    func discardDetailRoutes(through cutoff: Date = .distantFuture) throws {
        for old in try pending() where old.path == "resolve/" && old.issuedAt <= cutoff {
            try remove(old.id)
        }
    }
    func transfer(_ command: NoticeCommand, unique: String?) throws {
        let db = try store()
        try db.transaction {
            if let unique, try !claim(unique) { return }
            if command.path == "resolve/" { try discardDetailRoutes() }
            try enqueue(command)
        }
    }
    func pending() throws -> [NoticeCommand] {
        let db = try store()
        return try db.rows("SELECT body FROM pending ORDER BY rowid").map { try db.unseal($0[0]) }
    }
    func containsCommand(_ id: String) throws -> Bool {
        try !store().rows("SELECT 1 FROM pending WHERE id=?", [id]).isEmpty
    }
    func remove(_ id: String) throws {
        try store().rows("DELETE FROM pending WHERE id=?", [id])
    }
    func claim(_ event: String) throws -> Bool {
        let db = try store()
        let now = Date.now.timeIntervalSince1970
        try db.rows("DELETE FROM presented WHERE expires<=?", [now])
        try db.rows("INSERT OR IGNORE INTO presented VALUES (?,?)", [event, now + 7 * 86400])
        return try db.rows("SELECT changes()").first?.first == "1"
    }
}
