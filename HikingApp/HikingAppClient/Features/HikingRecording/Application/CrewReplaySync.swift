import zlib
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
    var points: [[Double]]
    var markers: [CrewMarker]
    var blob: LiveUpdate.Blob?
    var first: Double?
    var receipt: String?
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
    struct Item: Codable, Sendable {
        let id: UUID
        let name: String
        let look: TrailLook
        let version: Int
        let finished: Bool
        var points: [[Double]]?
        var base: Int? = nil
        var expires: Double? = nil
        var markers: [CrewMarker]?
        struct Link: Codable, Sendable {
            let url: URL
            let sha: String
            let size: Int
        }
        var link: Link? = nil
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
    @ObservationIgnored private var snapshots: [CrewPage.Item] = []
    @ObservationIgnored private var nextSync = Date.distantPast
    private(set) var declined = false

    func decline() {
        declined = true
        UserDefaults.standard.set(true, forKey: key + ".declined")
    }

    func tick() {
        guard active, Date() >= nextSync else { return }
        nextSync = Date().addingTimeInterval(60)
        upload()
    }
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
    @ObservationIgnored private var lastSuccess = Date.distantPast
    @ObservationIgnored private var warming = false
    @ObservationIgnored private var stagedMap: CrewCanvas?

    func takeMap(_ timeline: CrewTimeline) -> CrewCanvas {
        defer { stagedMap = nil }
        if let stagedMap {
            stagedMap.install(timeline)
            return stagedMap
        }
        return CrewCanvas(timeline)
    }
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
        declined = UserDefaults.standard.bool(forKey: key + ".declined")
        if let data = UserDefaults.standard.data(forKey: key) {
            grant = try? JSONDecoder().decode(CrewGrant.self, from: data)
        }
    }

    func enable(plan: String, look: TrailLook) {
        guard grant == nil else { return }
        grant = CrewGrant(plan: plan, grant: UUID(), look: look, since: Date().timeIntervalSince1970)
        nextSync = Date().addingTimeInterval(60)
        upload()
    }

    func includePhotos(_ value: Bool) {
        guard active else { return }
        guard grant?.photos != value else { return }
        grant?.photos = value
        // Opting out removes the previous photo grant immediately. New photos ride the next snapshot.
        if !value { upload() }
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
        Task { [root,key] in try? await CrewReplayCache.shared.save(root,key,items: [],expires: 0) }
        upload()
    }

    func invalidate() {
        cancelWarmup()
        stagedMap = nil
        revision += 1
        reading?.cancel()
        reading = nil
        peers = []
        snapshots = []
        pending = 0
        authorized = false
    }

    func warmup() {
        guard enabled else { return }
        if Date().timeIntervalSince(lastSuccess) > 60 {
            authorized = false
            peers = []
        }
        warming = true
        preparing?.cancel()
        stagedMap = nil
        prepared = nil
        let name = L10n.ui("我")
        if let look = grant?.look {
            preparing = Task { [weak self, root, localID, id] in
                let result = try? await Self.prepareMine(root, localID, id, name, look)
                guard !Task.isCancelled, let self else { return }
                prepared = result
                // MapKit startup must overlap the network request, even on a cold OSS connection.
                guard let result, warming else { return }
                let canvas = CrewCanvas(nil)
                stagedMap = canvas
                canvas.prime(result)
                await Task.yield()
                guard warming, !Task.isCancelled else { return }
                canvas.stage(result)
                await reading?.value
                guard warming, !Task.isCancelled, authorized else { return }
                for actor in peers.prefix(5) {
                    try? await Task.sleep(for: .milliseconds(70))
                    guard warming, !Task.isCancelled else { return }
                    canvas.stage(actor)
                }
            }
        }
        // A cancelled press must not start a second upload/retry queue.
        // The ticker publishes active samples and finish() commits the last batch.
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
        stagedMap = nil
        prepared = nil
        warming = false
        revision += 1
        reading?.cancel()
        reading = nil
    }

    func fetch() {
        guard enabled else {
            if authorized { invalidate() }
            return
        }
        guard reading == nil else { return }
        let token = revision
        reading = Task { [weak self] in
            guard let self else { return }
            defer { if token == revision { reading = nil } }
            let ready = peers
            var cache = snapshots
            if cache.isEmpty {
                cache = (try? await CrewReplayCache.shared.load(root, key)) ?? []
            }
            guard token == revision, enabled, let grant else { return }
            do {
                let known = cache.map { item in
                    let last = item.points?.last?.first ?? 0
                    return "\(item.id.uuidString.lowercased()):\(item.version):\(last)"
                }.joined(separator: ",")
                let index: CrewPage = try await api.crew(id, known: known)
                let page = await index.downloadTracks()
                let failed = index.items.count - page.items.count
                let previous = cache
                let (rows, tracks) = try await Task.detached(priority: .userInitiated) {
                    try CrewPage.merge(page, into: previous, tracks: ready)
                }.value
                guard token == revision, !Task.isCancelled, enabled else { return }
                snapshots = rows
                authorized = page.active
                peers = tracks
                pending = failed + page.items.count - tracks.count
                lastSuccess = Date()
                try? await CrewReplayCache.shared.save(root,key,items: rows,expires: grant.since + 604800)
            } catch {
                guard token == revision else { return }
                // Only a recently validated in-memory session can bridge a brief outage.
                let denied: Bool
                switch error {
                case HikingOSSFileError.apiStatus(401), HikingOSSFileError.apiStatus(403),
                     HikingOSSFileError.accountChanged: denied = true
                default: denied = false
                }
                if denied || Date().timeIntervalSince(lastSuccess) > 60 || !enabled {
                    authorized = false
                    peers = []
                    snapshots = []
                    pending = 0
                    if denied { try? await CrewReplayCache.shared.save(root,key,items: [],expires: 0) }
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
                        let body = try await Self.snapshot(root, localID, grant, 0)
                        guard self.grant?.revoked == false else { return }
                        try await Self.send(body, api: api, id: id)
                    }
                    if grant.revoked || (grant.until != nil && self.grant?.revoked == false) {
                        self.grant?.synced = true
                    }
                    delayed = false
                    if !grant.revoked && (warming || grant.until != nil) { fetch() }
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
            if t - last >= 5 || points.last?.last != row.last ||
                (points.last.map { abs($0[1]-row[1]) + abs($0[2]-row[2]) > 0.00045 } ?? false) {
                points.append(row)
                last = t
                tail = nil
            } else { tail = row }
        }
        if let tail { points.append(tail) }
        var markers = [CrewMarker]()
        try TrackSQL.query(db, """
            SELECT w.title,w.created,w.lat,w.lon,
              (SELECT group_concat(COALESCE(t.file_id,t.photo_id)) FROM hike_photo_transfer t WHERE t.hike=w.hike AND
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


extension CrewReplaySync {
    nonisolated struct BundleData: Codable, Sendable {
        let id: UUID
        let points: [[Double]]
        let markers: [CrewMarker]
    }

    @concurrent private static func send(_ snapshot: CrewUpload, api: HikingOSSBackend, id: UUID) async throws {
        struct Ack: Decodable {
            let url: URL?
            let headers: [String:String]?
            let receipt: String?
            let last: Double?
        }
        var index = snapshot
        guard let start = snapshot.points.first?.first else {
            let _: Ack = try await api.crew(id, method: "POST", body: index)
            return
        }
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let writer = try HikingGzipTrackWriter(url: file)
        let bundle = BundleData(id: id, points: snapshot.points, markers: snapshot.markers)
        try writer.append(JSONEncoder().encode(bundle))
        try writer.finish()
        index.blob = try LiveUpdate.Blob(file)
        index.first = start
        index.points = []
        index.markers = []
        let grant: Ack = try await api.crew(id, method: "POST", body: index)
        if grant.last != nil { return }
        guard let url = grant.url, let headers = grant.headers, let receipt = grant.receipt,
              headers["Content-MD5"] == index.blob?.md5, headers["x-oss-object-acl"] == "private" else {
            throw HikingOSSFileError.badResponse
        }
        var request = try await HikingOSSFiles.signedRequest(url, method: "PUT")
        request.allHTTPHeaderFields = headers
        let transfer = await HikingOSSFiles.makeTransferSession()
        defer { transfer.finishTasksAndInvalidate() }
        let (_, response) = try await transfer.upload(for: request, fromFile: file)
        try await HikingOSSFiles.check(response)
        index.receipt = receipt
        index.markers = snapshot.markers.filter { !$0.photos.isEmpty }.map {
            CrewMarker(title: "", time: $0.time, lat: 0, lon: 0, photos: $0.photos, group: false)
        }
        let ack: Ack = try await api.crew(id, method: "POST", body: index)
        guard ack.last != nil else { throw HikingOSSFileError.badResponse }
    }
}

extension CrewPage {
    nonisolated func downloadTracks() async -> Self {
        guard active, items.contains(where: { $0.link != nil }) else { return self }
        let session = await HikingOSSFiles.makeTransferSession()
        defer { session.finishTasksAndInvalidate() }
        return await withTaskGroup(of: (Int, Item?).self) { group in
            for (i, row) in items.enumerated() {
                group.addTask {
                    guard let link = row.link else { return (i, row) }
                    do {
                        let request = try await HikingOSSFiles.signedRequest(link.url, method: "GET")
                        let (file, response) = try await session.download(for: request)
                        defer { try? FileManager.default.removeItem(at: file) }
                        try await HikingOSSFiles.check(response)
                        return (i, try Self.read(row, file, link))
                    } catch { return (i, nil) }
                }
            }
            var result = Array<Item?>(repeating: nil, count: items.count)
            for await (i, row) in group { result[i] = row }
            return Self(active: active, look: look, items: result.compactMap { $0 })
        }
    }

    nonisolated static func read(_ row: Item, _ file: URL, _ link: Item.Link) throws -> Item {
        let (size, sha, _) = try HikingOSSFiles.inspect(file, withMD5: false)
        guard size == link.size, size <= 8 << 20, sha == link.sha, let stream = gzopen(file.path, "rb")
        else { throw HikingOSSFileError.corruptFile }
        defer { gzclose(stream) }
        var bytes = Data(), chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            try Task.checkCancellation()
            let n = gzread(stream, &chunk, 65536)
            guard n >= 0, bytes.count + Int(n) <= 16 << 20 else { throw HikingOSSFileError.corruptFile }
            if n == 0 { break }
            bytes.append(contentsOf: chunk.prefix(Int(n)))
        }
        let bundle = try JSONDecoder().decode(CrewReplaySync.BundleData.self, from: bytes)
        guard bundle.id == row.id, bundle.points.count <= 30000, bundle.markers.count <= 128,
              bundle.points.allSatisfy({ $0.count == 5 && abs($0[4]) < 1000000 }),
              bundle.markers.allSatisfy({ abs($0.lat) <= 90 && abs($0.lon) <= 180 && $0.photos.count <= 9 })
        else { throw HikingOSSFileError.corruptFile }
        var item = row
        item.link = nil
        item.points = bundle.points
        item.markers = bundle.markers
        return item
    }
}
