import CryptoKit
import Foundation
import SQLite3

nonisolated enum HikingCacheConfiguration {
    // New read paths roll out independently. No production enablement before staged acceptance.
    #if DEBUG
    static let enabled = true
    #else
    static let enabled = false
    #endif
    static let readEnabled = enabled
    static let writeEnabled = enabled
    static let etagEnabled = enabled
    static let backgroundRefresh = enabled
    static let imagePrefetchEnabled = false
    static let imagePrefetchBudget = 16_000_000 // admitted thumbnail bytes per 5 minutes
    static let decodedImageLimit = 65_000_000
    static let memoryLimitMB = 15 // compressed API/resource bytes; decoded image budgets are separate
    static let reservedBytes: Int64 = 1_000_000_000
    static let limits: [HikingCacheCategory: Int] = [
        .api: 100_000_000, .image: 500_000_000, .resource: 500_000_000, .tile: 1_000_000_000
    ]
}

nonisolated extension Notification.Name {
    static let hikingCacheDidClear = Notification.Name("hiking.cache.clear")
    static let hikingDestinationAccessRevoked = Notification.Name("hiking.destination.revoked")
    static let hikingRouteAccessRevoked = Notification.Name("hiking.route.revoked")
    static let hikingDiscoveryChanged = Notification.Name("hiking.discovery.changed")
}

nonisolated enum HikingCacheCategory: String, CaseIterable, Sendable {
    case api, image, resource, tile
}

nonisolated struct HikingCacheKey: Hashable, Sendable {
    let category: HikingCacheCategory
    let scope: String
    let id: String
    let group: String

    init(_ category: HikingCacheCategory, scope: String, parts: [String]) {
        self.category = category
        self.scope = scope
        id = Self.digest([category.rawValue, scope] + parts)
        group = Self.digest(Array(parts.prefix(3)))
    }

    static func digest(_ parts: [String]) -> String {
        let source = parts.map { "\($0.utf8.count):\($0)" }.joined()
        return SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

nonisolated struct HikingCacheEntry: Sendable {
    let data: Data
    let storedAt: Date
    let metadata: [String: String]
}

nonisolated struct HikingCacheMetrics: Sendable {
    var hits = 0, misses = 0, writes = 0, rejected = 0
    var network = 0, validated = 0, coalesced = 0, repaired = 0
}

private nonisolated final class HotEntry {
    let value: HikingCacheEntry
    init(_ value: HikingCacheEntry) { self.value = value }
}

/// Only rebuildable public data enters this store. SQLite commits metadata, validator and bytes together.
/// No path from a server, account, or cache key is used as a filesystem path.
actor HikingCache {
    static let shared = HikingCache()
    private let root: URL
    private let limits: [HikingCacheCategory: Int]
    private let enabled: Bool
    private var epochs: [HikingCacheCategory: UInt64] = [:]
    private var stores: [HikingCacheCategory: CacheDatabase] = [:]
    private let hot = NSCache<NSString, HotEntry>()
    private(set) var metrics = HikingCacheMetrics()

    init(root: URL = URL.cachesDirectory.appending(path: "HikingCache/v1"),
         limits: [HikingCacheCategory: Int] = HikingCacheConfiguration.limits,
         enabled: Bool = HikingCacheConfiguration.enabled) {
        self.root = root
        self.limits = limits
        self.enabled = enabled
        hot.totalCostLimit = HikingCacheConfiguration.memoryLimitMB * 1_000_000
        hot.countLimit = 128
    }

    func generation(for key: HikingCacheKey) -> UInt64 { epochs[key.category, default: 0] }
    func memoryWarning() { hot.removeAllObjects() }
    func networkRequest() { metrics.network += 1 }
    func merged() { metrics.coalesced += 1 }
    func validated() { metrics.validated += 1 }
    func repaired() { metrics.repaired += 1 }

    private func database(_ category: HikingCacheCategory) throws -> CacheDatabase {
        if let db = stores[category], db.exists { return db }
        stores[category] = nil
        let db = try CacheDatabase(root: root, category: category)
        stores[category] = db
        return db
    }

    func read(_ key: HikingCacheKey) -> HikingCacheEntry? {
        guard enabled, HikingCacheConfiguration.readEnabled, key.scope == "public" else { return nil }
        if let value = hot.object(forKey: key.id as NSString)?.value {
            metrics.hits += 1
            return value
        }
        guard let value = try? database(key.category).read(key.id) else {
            metrics.misses += 1
            return nil
        }
        metrics.hits += 1
        remember(value, key)
        return value
    }

    private func remember(_ value: HikingCacheEntry, _ key: HikingCacheKey) {
        if key.category != .image && value.data.count < 2_000_000 {
            hot.setObject(HotEntry(value), forKey: key.id as NSString, cost: value.data.count)
        }
    }

    @discardableResult
    func store(_ data: Data, for key: HikingCacheKey, generation: UInt64, metadata: [String: String] = [:],
               storedAt: Date = Date()) -> Bool {
        guard enabled, HikingCacheConfiguration.writeEnabled, !Task.isCancelled, key.scope == "public",
              generation == self.generation(for: key), let limit = limits[key.category],
              !data.isEmpty, data.count <= min(limit, 32_000_000) else { return false }
        do {
            let db = try database(key.category)
            let space = try root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
            guard let space, Int64(space) > HikingCacheConfiguration.reservedBytes + Int64(data.count * 3) else {
                metrics.rejected += 1
                return false
            }
            let entry = HikingCacheEntry(data: data, storedAt: storedAt, metadata: metadata)
            if try db.put(key, entry, limit: limit) { hot.removeAllObjects() }
            remember(entry, key)
            metrics.writes += 1
            return true
        } catch {
            metrics.rejected += 1
            return false
        }
    }

    func remove(_ key: HikingCacheKey) {
        hot.removeObject(forKey: key.id as NSString)
        try? database(key.category).delete(key.id)
    }

    /// Only evict representations containing a changed public identifier.
    @discardableResult
    func invalidateAPI(_ ids: Set<UUID>) throws -> Bool {
        guard !ids.isEmpty else { return false }
        let changed = try database(.api).invalidate(ids)
        if changed {
            epochs[.api, default: 0] &+= 1
            hot.removeAllObjects()
        }
        return changed
    }

    func usage(_ category: HikingCacheCategory) throws -> Int64 {
        try database(category).bytes()
    }

    @discardableResult
    func clear(_ category: HikingCacheCategory, group: String? = nil) throws -> Int64 {
        epochs[category, default: 0] &+= 1
        hot.removeAllObjects()
        let db = try database(category)
        let before = try db.bytes()
        try db.clear(group: group)
        return max(0, before - (try db.bytes()))
    }
}

private nonisolated final class CacheDatabase {
    private let file: URL
    private var db: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    var exists: Bool { FileManager.default.fileExists(atPath: file.path) }

    init(root: URL, category: HikingCacheCategory) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        guard let resolved = realpath(root.path, nil) else { throw CocoaError(.fileReadUnknown) }
        defer { free(resolved) }
        file = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent(category.rawValue + ".sqlite")
        guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
              sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK
        else { throw CocoaError(.fileWriteUnknown) }
        try execute("""
        PRAGMA foreign_keys=ON;
        PRAGMA auto_vacuum=FULL;
        PRAGMA journal_mode=DELETE;
        CREATE TABLE IF NOT EXISTS entries(
          id TEXT PRIMARY KEY, bucket TEXT NOT NULL, stored REAL NOT NULL, used REAL NOT NULL,
          metadata BLOB NOT NULL, bytes BLOB NOT NULL, digest BLOB NOT NULL);
        CREATE INDEX IF NOT EXISTS recently_used ON entries(used);
        CREATE INDEX IF NOT EXISTS by_bucket ON entries(bucket);
        CREATE TABLE IF NOT EXISTS dependencies(
          target TEXT NOT NULL, entry TEXT NOT NULL REFERENCES entries(id) ON DELETE CASCADE,
          PRIMARY KEY(target,entry)) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS by_entry ON dependencies(entry);
        CREATE TABLE IF NOT EXISTS totals(id INTEGER PRIMARY KEY, size INTEGER NOT NULL);
        INSERT OR IGNORE INTO totals SELECT 1, COALESCE(SUM(length(bytes)),0) FROM entries;
        PRAGMA recursive_triggers=ON;
        CREATE TRIGGER IF NOT EXISTS account_write AFTER INSERT ON entries
          BEGIN UPDATE totals SET size=size+length(new.bytes) WHERE id=1; END;
        CREATE TRIGGER IF NOT EXISTS account_delete AFTER DELETE ON entries
          BEGIN UPDATE totals SET size=size-length(old.bytes) WHERE id=1; END;
        """)
    }

    deinit { sqlite3_close(db) }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
    }

    private func statement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw CocoaError(.fileReadCorruptFile) }
        defer { sqlite3_finalize(stmt) }
        return try body(stmt)
    }

    private func done(_ stmt: OpaquePointer) throws {
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw CocoaError(.fileWriteUnknown) }
    }

    func bytes() throws -> Int64 {
        try statement("SELECT size FROM totals WHERE id=1") {
            guard sqlite3_step($0) == SQLITE_ROW else { throw CocoaError(.fileReadCorruptFile) }
            return sqlite3_column_int64($0, 0)
        }
    }

    func read(_ id: String) throws -> HikingCacheEntry? {
        let now = Date().timeIntervalSince1970
        let entry: HikingCacheEntry? = try statement("SELECT stored,metadata,bytes,digest FROM entries WHERE id=?") { stmt in
            sqlite3_bind_text(stmt, 1, id, -1, transient)
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
            func blob(_ index: Int32) -> Data {
                guard let p = sqlite3_column_blob(stmt, index) else { return Data() }
                return Data(bytes: p, count: Int(sqlite3_column_bytes(stmt, index)))
            }
            let data = blob(2)
            let meta = blob(1)
            let time = sqlite3_column_double(stmt, 0)
            guard time <= now + 5, !data.isEmpty, Self.checksum(id, time, meta, data) == blob(3) else { return nil }
            return HikingCacheEntry(data: data, storedAt: Date(timeIntervalSince1970: time),
                                    metadata: try JSONDecoder().decode([String: String].self, from: meta))
        }
        if entry != nil {
            try? statement("UPDATE entries SET used=? WHERE id=? AND used<?") {
                sqlite3_bind_double($0, 1, now)
                sqlite3_bind_text($0, 2, id, -1, transient)
                sqlite3_bind_double($0, 3, now - 60)
                try done($0)
            }
        }
        return entry
    }

    private static func checksum(_ id: String, _ time: Double, _ meta: Data, _ data: Data) -> Data {
        var digest = SHA256()
        digest.update(data: Data("\(id):\(time.bitPattern):\(meta.count)".utf8))
        digest.update(data: meta)
        digest.update(data: data)
        return Data(digest.finalize())
    }

    func put(_ key: HikingCacheKey, _ entry: HikingCacheEntry, limit: Int) throws -> Bool {
        let meta = try JSONEncoder().encode(entry.metadata)
        let time = entry.storedAt.timeIntervalSince1970
        try execute("BEGIN IMMEDIATE")
        do {
            try statement("INSERT OR REPLACE INTO entries VALUES(?,?,?,?,?,?,?)") { s in
                sqlite3_bind_text(s, 1, key.id, -1, transient)
                sqlite3_bind_text(s, 2, key.group, -1, transient)
                sqlite3_bind_double(s, 3, time)
                sqlite3_bind_double(s, 4, time)
                for (i, blob) in [meta, entry.data, Self.checksum(key.id, time, meta, entry.data)].enumerated() {
                    let result = blob.withUnsafeBytes { sqlite3_bind_blob(s, Int32(i+5), $0.baseAddress, Int32(blob.count), transient) }
                    guard result == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
                }
                try done(s)
            }
            if key.category == .api, let json = try? JSONSerialization.jsonObject(with: entry.data) {
                var targets = Set<UUID>()
                func collect(_ value: Any) {
                    if let fields = value as? [String: Any] {
                        for field in fields.values { collect(field) }
                    } else if let items = value as? [Any] {
                        for item in items { collect(item) }
                    } else if let raw = value as? String, raw.utf8.count == 36, let id = UUID(uuidString: raw) {
                        targets.insert(id)
                    }
                }
                collect(json)
                try statement("INSERT INTO dependencies(target,entry) VALUES(?,?)") { s in
                    for target in targets {
                        sqlite3_reset(s)
                        sqlite3_bind_text(s, 1, target.uuidString, -1, transient)
                        sqlite3_bind_text(s, 2, key.id, -1, transient)
                        try done(s)
                    }
                }
            }
            let overflow = try bytes() > limit
            if overflow {
                try statement("""
                    DELETE FROM entries WHERE id IN (
                      SELECT id FROM (SELECT id, sum(length(bytes)) OVER (ORDER BY used DESC, rowid DESC) AS total
                        FROM entries WHERE id<>?) WHERE total>?)
                    """) { s in
                    sqlite3_bind_text(s, 1, key.id, -1, transient)
                    sqlite3_bind_int64(s, 2, Int64(max(0, limit * 8 / 10 - entry.data.count)))
                    try done(s)
                }
            }
            try execute("COMMIT")
            return overflow
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func invalidate(_ ids: Set<UUID>) throws -> Bool {
        // Split large batches to remain below SQLite's host parameter limit.
        let list = Array(ids)
        var changed = false
        for start in stride(from: 0, to: ids.count, by: 100) {
            let batch = list[start..<min(start + 100, ids.count)]
            let binds = Array(repeating: "?", count: batch.count).joined(separator: ",")
            try statement("DELETE FROM entries WHERE id IN (SELECT entry FROM dependencies WHERE target IN (\(binds)))") { s in
                for (i, id) in batch.enumerated() {
                    sqlite3_bind_text(s, Int32(i+1), id.uuidString, -1, transient)
                }
                try done(s)
                if sqlite3_changes(db) > 0 { changed = true }
            }
        }
        return changed
    }

    func delete(_ id: String) throws {
        try statement("DELETE FROM entries WHERE id=?") {
            sqlite3_bind_text($0, 1, id, -1, transient)
            try done($0)
        }
    }

    func clear(group: String?) throws {
        guard let group else { return try execute("DELETE FROM entries") }
        try statement("DELETE FROM entries WHERE bucket=?") {
            sqlite3_bind_text($0, 1, group, -1, transient)
            try done($0)
        }
    }
}
