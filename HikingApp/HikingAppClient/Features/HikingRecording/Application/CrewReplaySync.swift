import SQLite3
import Foundation
import Observation
import CoreLocation

nonisolated struct CrewMarker: Codable, Sendable {
    let title: String
    let time, lat, lon: Double
    var photos: [UUID]
    var group: Bool
}

nonisolated struct CrewUpload: Encodable, Sendable {
    let plan: String
    let grant: UUID
    let look: TrailLook
    let finished: Bool
    let points: [[Double]]
    let markers: [CrewMarker]
}

nonisolated struct CrewGrant: Codable, Sendable {
    let plan: String
    let grant: UUID
    let look: TrailLook
    let since: Double
    var photos = false
    var until: Double?
    var revoked = false
    var synced = false
}

nonisolated struct CrewPage: Decodable, Sendable {
    struct Item: Decodable, Sendable {
        let id: UUID
        let name: String
        let look: TrailLook
        let version: Int
        let finished: Bool
        let points: [[Double]]?
        let markers: [CrewMarker]?
    }
    @concurrent static func decode(_ data: Data) async throws -> Self {
        struct Envelope: Decodable { let code: Int; let data: CrewPage }
        let response = try JSONDecoder().decode(Envelope.self, from: data)
        guard response.code == 0 else { throw HikingOSSFileError.badResponse }
        return response.data
    }
    let active: Bool
    let look: TrailLook?
    let items: [Item]
}

/// One object per account + recording, retained from finger-down through the completion sheet.
@MainActor @Observable final class CrewReplaySync {
    let id: UUID
    let api: HikingOSSBackend
    let localID: String
    private let root: URL
    private let key: String
    private(set) var grant: CrewGrant? {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(grant), forKey: key) }
    }
    private(set) var peers: [CrewTrack] = []
    private(set) var delayed = false
    private(set) var authorized = false
    private(set) var pending = 0
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var writing: Task<Void, Never>?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var cursor = 0.0
    @ObservationIgnored private var lastSuccess = Date.distantPast
    @ObservationIgnored private var warming = false
    @ObservationIgnored private var preparing: Task<Void,Never>?
    @ObservationIgnored private(set) var prepared: CrewTrack?
    var enabled: Bool { grant?.revoked == false && Date().timeIntervalSince1970 - (grant?.since ?? 0) < 604800 }
    var active: Bool { enabled && grant?.until == nil }

    init?(id: String, api: HikingOSSBackend, root: URL) {
        guard let uuid = UUID(uuidString: id) else { return nil }
        self.id = uuid
        localID = id
        self.api = api
        self.root = root
        key = "crew.v1.\(api.baseURL.absoluteString).\(api.accountID).\(uuid)"
        if let data = UserDefaults.standard.data(forKey: key) {
            grant = try? JSONDecoder().decode(CrewGrant.self, from: data)
        }
    }

    func enable(plan: String, look: TrailLook) {
        guard grant == nil else { return }
        grant = CrewGrant(plan: plan, grant: UUID(), look: look, since: Date().timeIntervalSince1970)
        upload()
    }

    func includePhotos(_ value: Bool) {
        guard active else { return }
        grant?.photos = value
        upload()
    }

    func finish() {
        warming = false
        if active { grant?.until = Date().timeIntervalSince1970 }
        upload()
    }

    func revoke() {
        guard enabled else { return }
        grant?.revoked = true
        grant?.synced = false
        invalidate()
        upload()
    }

    func invalidate() {
        cancelWarmup()
        revision += 1
        reading?.cancel()
        reading = nil
        peers = []
        pending = 0
        authorized = false
    }

    func warmup() {
        guard enabled else { return }
        warming = true
        preparing?.cancel()
        prepared = nil
        let name = L10n.ui("我")
        if let look = grant?.look {
            preparing = Task { [weak self, root, localID, id] in
                let result = try? await Self.prepareMine(root, localID, id, name, look)
                if !Task.isCancelled { self?.prepared = result }
            }
        }
        if lastSuccess.timeIntervalSinceNow < -15 {
            authorized = false
            peers = []
        }
        fetch()
    }

    // Independent read connection. The paused recording is never locked by the network.
    @concurrent private static func prepareMine(_ root: URL, _ record: String, _ id: UUID,
                                                _ name: String, _ look: TrailLook) async throws -> CrewTrack? {
        var db: OpaquePointer?
        defer { sqlite3_close_v2(db) }
        guard sqlite3_open_v2(root.appending(path: "tracks.sqlite").path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK
        else { return nil }
        var rows = [[Double]]()
        try TrackSQL.query(db, """
            SELECT CASE WHEN m.hike IS NULL THEN f.stamp ELSE m.raw_stamp END,
                   f.lat, f.lon, CASE WHEN f.vacc BETWEEN 0 AND 15 THEN f.altitude ELSE -10000 END, f.segment
            FROM fix f LEFT JOIN fix_measurement m ON m.hike=f.hike AND m.stamp=f.stamp
            WHERE f.hike=? ORDER BY f.stamp
            """, [.text(record)]) { stmt in
            if rows.count.isMultiple(of: 512) { try Task.checkCancellation() }
            rows.append((0...4).map { sqlite3_column_double(stmt,Int32($0)) })
        }
        return CrewTrack(item: .init(id: id, name: name, look: look, version: 1, finished: true,
                                     points: rows, markers: []))
    }

    func cancelWarmup() {
        guard warming else { return }
        preparing?.cancel()
        prepared = nil
        warming = false
        revision += 1
        reading?.cancel()
        reading = nil
    }

    func fetch() {
        guard enabled, reading == nil else { return }
        let token = revision
        reading = Task { [weak self] in
            guard let self else { return }
            defer { if token == revision { reading = nil } }
            let cache = peers
            do {
                let known = cache.map { "\($0.id.uuidString.lowercased()):\($0.version)" }.joined(separator: ",")
                let page: CrewPage = try await api.crew(id, known: known)
                let result = await Task.detached(priority: .userInitiated) {
                    page.items.compactMap { item in
                        if item.points == nil { return cache.first { $0.id == item.id && $0.version == item.version } }
                        return CrewTrack(item: item)
                    }
                }.value
                guard token == revision, !Task.isCancelled else { return }
                authorized = page.active
                peers = page.active ? result : []
                pending = page.items.count - result.count
                lastSuccess = Date()
            } catch {
                // A failed permission refresh invalidates only remote data. The
                // independent local warmup must still finish when offline.
                if token == revision, Date().timeIntervalSince(lastSuccess) > 15 {
                    peers = []
                    pending = 0
                    authorized = false
                }
            }
        }
    }

    func upload() {
        guard let grant, !grant.synced, grant.revoked || Date().timeIntervalSince1970 - grant.since < 604800 else { return }
        if writing != nil { needsWrite = true; return }
        writing = Task {
            defer {
                writing = nil
                if needsWrite { needsWrite = false; upload() }
            }
            for delay in [0, 2, 6, 20] {
                if delay > 0 {
                    try? await Task.sleep(for: .seconds(delay))
                    if needsWrite { return }
                }
                do {
                    if grant.revoked {
                        struct Removed: Decodable { let ok: Bool }
                        let _: Removed = try await api.crew(id, method: "DELETE")
                    } else {
                        let body = try await Self.snapshot(root, localID, grant, cursor)
                        guard self.grant?.revoked == false else { return }
                        struct Ack: Decodable { let last: Double }
                        let ack: Ack = try await api.crew(id, method: "POST", body: body)
                        cursor = ack.last
                    }
                    if grant.revoked || (grant.until != nil && self.grant?.revoked == false) {
                        self.grant?.synced = true
                    }
                    delayed = false
                    if warming || grant.until != nil { fetch() }
                    return
                } catch { delayed = true }
            }
        }
    }

    @ObservationIgnored private var needsWrite = false

    @concurrent private static func snapshot(_ root: URL, _ id: String,
                                           _ grant: CrewGrant, _ cursor: Double) async throws -> CrewUpload {
        var db: OpaquePointer?
        defer { sqlite3_close_v2(db) }
        guard sqlite3_open_v2(root.appending(path: "tracks.sqlite").path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK
        else { throw HikingOSSFileError.unavailable }
        sqlite3_busy_timeout(db, 500)
        try TrackSQL.query(db, "BEGIN", []) { _ in }
        let end = grant.until ?? Date().timeIntervalSince1970
        var points: [[Double]] = []
        var tail: [Double]?
        var last = cursor
        try TrackSQL.query(db, """
            SELECT CASE WHEN m.hike IS NULL THEN f.stamp ELSE m.raw_stamp END,
                   f.lat, f.lon, CASE WHEN f.vacc>=0 THEN f.altitude ELSE -10000 END, f.segment
            FROM fix f LEFT JOIN fix_measurement m ON m.hike=f.hike AND m.stamp=f.stamp
            WHERE f.hike=? AND f.stamp>=? ORDER BY f.stamp
            """, [.text(id),.number(max(grant.since,cursor)-60)]) { stmt in
            let t = sqlite3_column_double(stmt,0)
            guard t >= grant.since, t <= end, t > last else { return }
            let row = (0...4).map { sqlite3_column_double(stmt,Int32($0)) }
            if t - last >= 5 || points.last?.last != row.last {
                points.append(row)
                last = t
                tail = nil
            } else { tail = row }
        }
        if let tail { points.append(tail) }
        var markers = [CrewMarker]()
        try TrackSQL.query(db, """
            SELECT w.title,w.created,w.lat,w.lon,
              (SELECT group_concat(t.photo_id) FROM hike_photo_transfer t WHERE t.hike=w.hike AND
               (t.photo_id=w.id OR t.photo_id IN (SELECT photo_id FROM hike_waypoint_extra WHERE marker=w.id)))
            FROM hike_waypoint w WHERE w.hike=? AND w.created BETWEEN ? AND ? ORDER BY w.created LIMIT 128
            """, [.text(id),.number(grant.since),.number(end)]) { stmt in
            let title = String(cString: sqlite3_column_text(stmt,0))
            var photos = [UUID]()
            if grant.photos, let ids = sqlite3_column_text(stmt,4) {
                photos = String(cString: ids).split(separator: ",").compactMap { UUID(uuidString: String($0)) }
            }
            markers.append(CrewMarker(title: String(title.prefix(100)), time: sqlite3_column_double(stmt,1),
                                      lat: sqlite3_column_double(stmt,2), lon: sqlite3_column_double(stmt,3),
                                      photos: photos, group: title.contains("合影") ||
                                        title.localizedCaseInsensitiveContains("group photo")))
        }
        return CrewUpload(plan: grant.plan, grant: grant.grant, look: grant.look, finished: grant.until != nil,
                          points: points, markers: markers)
    }
}
