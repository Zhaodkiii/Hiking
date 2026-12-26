import Foundation
import SQLite3

/// Public, versioned catalog only. Never persist user positions or chat previews here.
actor HikingLocalSpatial {
    static let shared = HikingLocalSpatial()
    private let root: URL
    private var current: SpatialDatabase?

    init(root: URL = HikingFiles.root.appending(path: "Public/Spatial-v1", directoryHint: .isDirectory)) {
        self.root = root
    }

    private func folder(_ server: URL) -> URL {
        root.appending(path: HikingRouteAccess.namespace(server), directoryHint: .isDirectory)
    }

    private func database(_ server: URL) throws -> SpatialDatabase {
        let location = folder(server)
        if let current, current.folder == location { return current }
        let db = try SpatialDatabase(folder: location)
        current = db
        return db
    }

    func clear(server: URL) {
        let location = folder(server)
        if current?.folder == location { current = nil }
        try? FileManager.default.removeItem(at: location)
    }

    func clearAll() {
        current = nil
        try? FileManager.default.removeItem(at: root)
    }

    func tokens(server: URL) -> [String: String]? {
        try? database(server).tokens
    }

    func apply(server: URL, manifest: [String: String], updates: [HikingDestination]) throws {
        try database(server).apply(manifest, updates)
    }

    func pending(server: URL, query: [String: String]) -> [HikingDestination]? {
        guard let filter = SpatialRoomFilter(query) else { return nil }
        guard let bounds = filter.bounds else { return [] }
        return try? database(server).items(bounds).filter {
            $0.roomId != nil && $0.boundaryObject != nil && $0.geometry == nil
        }
    }

    func pending(server: URL, segments: [[[Double]]]) -> [HikingDestination]? {
        guard let track = SpatialTrack(segments) else { return nil }
        return try? database(server).items(track.bounds).filter { $0.boundaryObject != nil && $0.geometry == nil }
    }

    func install(server: URL, item: HikingDestination, geometry: HikingGeometry) throws {
        try database(server).install(item, geometry)
    }

    func destination(server: URL, id: String) -> HikingDestination? {
        guard let db = try? database(server), let tokens = db.tokens else { return nil }
        let key = id.lowercased()
        if tokens[key] != nil { return try? db.items(id: key).first }
        guard let match = tokens.keys.first(where: { $0.lowercased() == key }) else { return nil }
        return try? db.items(id: match).first
    }

    func destinations(server: URL, query: String = "", region: String = "") -> [HikingDestination]? {
        try? database(server).items().filter { item in
            (region.isEmpty || item.regionCode == region) && Self.matches(item, query)
        }
    }

    private func matchesID(_ item: HikingDestination, _ id: String?) -> Bool {
        id == nil || id?.lowercased() == item.id.lowercased()
    }

    private static func matches(_ item: HikingDestination, _ query: String) -> Bool {
        query.isEmpty || item.name.localizedCaseInsensitiveContains(query)
            || item.aliases.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    func rooms(server: URL, query: [String: String]) -> [ChatDiscovery]? {
        guard let filter = SpatialRoomFilter(query), let items = try? database(server).items(filter.bounds) else {
            return nil
        }
        var hits = [(Int, Double, ChatDiscovery)]()
        for item in items {
            guard let id = item.roomId, let state = item.roomState, ["open", "read_only"].contains(state),
                  matchesID(item, query["destination_id"]), Self.matches(item, query["q"] ?? ""),
                  let hit = filter.match(item) else { continue }
            let result = ChatDiscovery(roomId: id, destinationId: item.id, title: item.name,
                                       region: item.regionCode, state: state,
                                       boundaryRevision: item.quality == "verified" ? item.boundaryRevision : nil,
                                       match: hit.kind, distanceM: hit.distance)
            hits.append((hit.priority, hit.order, result))
        }
        hits.sort { ($0.0, $0.1, $0.2.destinationId) < ($1.0, $1.1, $1.2.destinationId) }
        return hits.map(\.2)
    }

    func candidates(server: URL, segments: [[[Double]]]) async -> HikingDestinationCandidates? {
        guard let track = SpatialTrack(segments), let items = try? database(server).items(track.bounds) else {
            return nil
        }
        guard !items.contains(where: { $0.geometry == nil && $0.boundaryObject != nil }) else { return nil }
        return await track.match(items)
    }
}

/// One connection per active server, confined to HikingLocalSpatial.
private nonisolated final class SpatialDatabase {
    enum Failure: Error { case storage, incomplete }
    private enum Value { case text(String), number(Double), data(Data) }
    let folder: URL
    private let db: OpaquePointer
    private var cache = [String: HikingDestination]()
    private(set) var tokens: [String: String]?

    init(folder: URL) throws {
        self.folder = folder
        try HikingFiles.prepare(folder)
        var handle: OpaquePointer?
        let status = sqlite3_open(folder.appendingPathComponent("catalog.sqlite").path, &handle)
        guard status == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw Failure.storage
        }
        db = handle
        try run("CREATE TABLE IF NOT EXISTS places (pk INTEGER PRIMARY KEY, id TEXT UNIQUE, token TEXT, data BLOB)")
        try run("CREATE VIRTUAL TABLE IF NOT EXISTS bounds USING rtree(pk, west, east, south, north)")
        try run("PRAGMA user_version") { row in
            if sqlite3_column_int(row, 0) == 1 { self.tokens = [:] }
        }
        try run("SELECT id,token FROM places") { row in
            self.tokens?[Self.string(row, 0)] = Self.string(row, 1)
        }
    }

    deinit { sqlite3_close(db) }

    private static func string(_ row: OpaquePointer, _ index: Int32) -> String {
        String(cString: sqlite3_column_text(row, index))
    }

    private func run(_ sql: String, _ values: [Value] = [], read: (OpaquePointer) throws -> Void = { _ in }) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw Failure.storage }
        defer { sqlite3_finalize(stmt) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            let key = Int32(index + 1)
            let status: Int32
            switch value {
            case .text(let text): status = sqlite3_bind_text(stmt, key, text, -1, copy)
            case .number(let x): status = sqlite3_bind_double(stmt, key, x)
            case .data(let data):
                status = data.withUnsafeBytes { sqlite3_bind_blob(stmt, key, $0.baseAddress, Int32($0.count), copy) }
            }
            guard status == SQLITE_OK else { throw Failure.storage }
        }
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: try read(stmt)
            case SQLITE_DONE: return
            default: throw Failure.storage
            }
        }
    }

    // The downloader verifies the original bytes. A late response must never replace
    // a newer boundary, restore a deleted place or overwrite updated room metadata.
    func install(_ item: HikingDestination, _ geometry: HikingGeometry) throws {
        guard let tokens, let token = item.token, token == tokens[item.id],
              let descriptor = item.boundaryObject, var latest = try items(id: item.id).first,
              latest.boundaryObject?.sha256 == descriptor.sha256,
              latest.boundaryObject?.size == descriptor.size else { throw Failure.incomplete }
        if latest.geometry != nil { return }
        latest.geometry = geometry
        try apply(tokens, [latest], refreshing: item.id)
    }

    func apply(_ manifest: [String: String], _ updates: [HikingDestination], refreshing: String? = nil) throws {
        let prior = tokens ?? [:]
        var next = prior.filter { manifest[$0.key] == $0.value }
        if let refreshing { next[refreshing] = nil }
        var changes = [String: HikingDestination]()
        for var item in updates {
            guard let token = item.token, !token.isEmpty, token == manifest[item.id],
                  item.status == "published", changes[item.id] == nil else { throw Failure.incomplete }
            if next[item.id] == token { continue }
            if item.geometry == nil, let descriptor = item.boundaryObject, prior[item.id] != nil,
               let old = try items(id: item.id).first, old.boundaryObject?.sha256 == descriptor.sha256,
               old.boundaryObject?.size == descriptor.size {
                item.geometry = old.geometry
            }
            changes[item.id] = item
        }
        let encoder = JSONEncoder()
        try run("BEGIN IMMEDIATE")
        do {
            for id in prior.keys where next[id] == nil {
                try run("DELETE FROM bounds WHERE pk=(SELECT pk FROM places WHERE id=?)", [.text(id)])
                try run("DELETE FROM places WHERE id=?", [.text(id)])
            }
            for item in changes.values {
                try Task.checkCancellation()
                guard let token = item.token else { throw Failure.incomplete }
                let bounds = try SpatialBounds(item)
                try run("INSERT INTO places(id, token, data) VALUES(?,?,?)",
                        [.text(item.id), .text(token), .data(try encoder.encode(item))])
                if let b = bounds {
                    try run("INSERT INTO bounds VALUES(last_insert_rowid(),?,?,?,?)",
                            [.number(b.west), .number(b.east), .number(b.south), .number(b.north)])
                }
                next[item.id] = token
            }
            guard next == manifest else { throw Failure.incomplete }
            try Task.checkCancellation()
            try run("PRAGMA user_version=1")
            try run("COMMIT")
            tokens = next
            cache = cache.filter { next[$0.key] == $0.value.token }
            for item in changes.values { cache[item.id] = item }
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    func items(_ bounds: SpatialBounds? = nil, id: String? = nil) throws -> [HikingDestination] {
        guard tokens != nil else { throw Failure.incomplete }
        var sql = "SELECT p.id,p.data FROM places p"
        var args: [Value] = []
        if let b = bounds {
            sql += " JOIN bounds b ON b.pk=p.pk WHERE b.south<=? AND b.north>=? AND b.west<=? AND b.east>=?"
            args = [.number(b.north), .number(b.south), .number(b.east), .number(b.west)]
        } else if let id {
            sql += " WHERE p.id=?"
            args = [.text(id)]
        }
        var results = [HikingDestination]()
        let decoder = JSONDecoder()
        try run(sql + " ORDER BY p.id", args) { row in
            let id = Self.string(row, 0)
            if let item = cache[id] {
                results.append(item)
                return
            }
            guard let pointer = sqlite3_column_blob(row, 1) else { throw Failure.storage }
            let data = Data(bytes: pointer, count: Int(sqlite3_column_bytes(row, 1)))
            let item = try decoder.decode(HikingDestination.self, from: data)
            guard item.id == id, item.token == tokens?[id] else { throw Failure.incomplete }
            cache[id] = item
            results.append(item)
        }
        return results
    }
}
