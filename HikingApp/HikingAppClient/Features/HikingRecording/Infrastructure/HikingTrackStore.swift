import CoreLocation
import Foundation
import SQLite3

private struct TrackStoreError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

final class HikingTrackStore {
    let directory: URL
    var pendingPhotos: Set<UUID> = []
    private var db: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    enum Value {
        case text(String), number(Double), null
    }

    init(directory suppliedDirectory: URL? = nil) throws {
        let directory = try suppliedDirectory ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true)
            .appendingPathComponent("HikingTracks", isDirectory: true)
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var privateDirectory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try privateDirectory.setResourceValues(values)
        guard sqlite3_open(directory.appendingPathComponent("tracks.sqlite").path, &db) == SQLITE_OK
        else { throw error() }
        sqlite3_busy_timeout(db, 2000)
        try execute("PRAGMA foreign_keys = ON")
        try execute("PRAGMA journal_mode = WAL")
        try execute("""
            CREATE TABLE IF NOT EXISTS hike (
            id TEXT PRIMARY KEY, activity TEXT NOT NULL, route INTEGER NOT NULL,
            started REAL NOT NULL, ended REAL, seconds REAL NOT NULL, distance REAL NOT NULL,
            ascent REAL NOT NULL, descent REAL NOT NULL, segment INTEGER NOT NULL)
            """)
        var hasReference = false
        try query("PRAGMA table_info(hike)") { if Self.text($0,1) == "reference_id" { hasReference = true } }
        if !hasReference {
            try execute("ALTER TABLE hike ADD COLUMN reference_id TEXT REFERENCES hike(id) ON DELETE SET NULL")
        }
        try execute("CREATE UNIQUE INDEX IF NOT EXISTS one_open_hike ON hike ((1)) WHERE ended IS NULL")
        try execute("""
            CREATE TABLE IF NOT EXISTS fix (
            hike TEXT NOT NULL REFERENCES hike(id) ON DELETE CASCADE, segment INTEGER NOT NULL,
            stamp REAL NOT NULL, lat REAL NOT NULL, lon REAL NOT NULL, altitude REAL NOT NULL,
            hacc REAL NOT NULL, vacc REAL NOT NULL, PRIMARY KEY(hike, stamp))
            """)
        try installReviewStorage()
        try installWaypointStorage()
    }

    isolated deinit { sqlite3_close_v2(db) }

    private func error() -> TrackStoreError {
        TrackStoreError(message: String(cString: sqlite3_errmsg(db)))
    }

    func query(_ sql: String, _ values: [Value] = [], row: (OpaquePointer) -> Void) throws {
        var raw: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &raw, nil) == SQLITE_OK, let statement = raw else { throw error() }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let code: Int32
            switch value {
            case let .text(text): code = sqlite3_bind_text(statement, index, text, -1, transient)
            case let .number(number): code = sqlite3_bind_double(statement, index, number)
            case .null: code = sqlite3_bind_null(statement, index)
            }
            guard code == SQLITE_OK else { throw error() }
        }
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            row(statement)
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw error() }
    }

    func execute(_ sql: String, _ values: [Value] = []) throws { try query(sql, values) { _ in } }

    func save(_ h: HikingTrackHeader, fixes: [(Int, CLLocation)] = []) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("""
                INSERT INTO hike (id,activity,route,started,ended,seconds,distance,ascent,descent,segment,reference_id) VALUES (?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET activity=excluded.activity, route=excluded.route,
                ended=excluded.ended, seconds=excluded.seconds, distance=excluded.distance,
                ascent=excluded.ascent, descent=excluded.descent, segment=excluded.segment, reference_id=excluded.reference_id
                """, [.text(h.id), .text(h.activity), .number(h.referenceID == nil ? 0 : 1),
                      .number(h.startedAt.timeIntervalSince1970), h.endedAt.map { .number($0.timeIntervalSince1970) } ?? .null,
                      .number(h.seconds), .number(h.distance), .number(h.ascent), .number(h.descent), .number(Double(h.segment)),
                      h.referenceID.map(Value.text) ?? .null])
            for (segment, p) in fixes {
                try execute("INSERT INTO fix VALUES (?,?,?,?,?,?,?,?)",
                    [.text(h.id), .number(Double(segment)), .number(p.timestamp.timeIntervalSince1970),
                     .number(p.coordinate.latitude), .number(p.coordinate.longitude),
                     .number(p.altitude), .number(p.horizontalAccuracy), .number(p.verticalAccuracy)])
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    static func text(_ s: OpaquePointer, _ i: Int32) -> String { String(cString: sqlite3_column_text(s,i)) }

    func unfinished() throws -> HikingTrackHeader? {
        var header: HikingTrackHeader?
        try query("SELECT id,activity,reference_id,started,seconds,distance,ascent,descent,segment FROM hike WHERE ended IS NULL") { s in
            header = HikingTrackHeader(id: Self.text(s,0), activity: Self.text(s,1),
                referenceID: sqlite3_column_type(s,2) == SQLITE_NULL ? nil : Self.text(s,2), startedAt: Date(timeIntervalSince1970: sqlite3_column_double(s,3)),
                seconds: sqlite3_column_double(s,4), distance: sqlite3_column_double(s,5), ascent: sqlite3_column_double(s,6),
                descent: sqlite3_column_double(s,7), segment: Int(sqlite3_column_int(s,8)))
        }
        return header
    }

    func segments(for id: String) throws -> [[CLLocationCoordinate2D]] {
        var result: [[CLLocationCoordinate2D]] = []
        var previous: Int?
        try query("SELECT segment,lat,lon FROM fix WHERE hike=? ORDER BY stamp", [.text(id)]) { s in
            let segment = Int(sqlite3_column_int(s,0))
            if previous != segment { result.append([]); previous = segment }
            result[result.count - 1].append(CLLocationCoordinate2D(latitude: sqlite3_column_double(s,1), longitude: sqlite3_column_double(s,2)))
        }
        return result
    }

    func elevationProfile(for id: String) throws -> HikingElevationProfile {
        var profile = HikingElevationProfile()
        try query("SELECT segment,lat,lon,altitude,hacc,vacc,stamp FROM fix WHERE hike=? ORDER BY stamp", [.text(id)]) { row in
            let coordinate = CLLocationCoordinate2D(latitude: sqlite3_column_double(row, 1), longitude: sqlite3_column_double(row, 2))
            let fix = CLLocation(coordinate: coordinate, altitude: sqlite3_column_double(row, 3),
                                 horizontalAccuracy: sqlite3_column_double(row, 4), verticalAccuracy: sqlite3_column_double(row, 5),
                                 timestamp: Date(timeIntervalSince1970: sqlite3_column_double(row, 6)))
            profile.append(fix, segment: Int(sqlite3_column_int(row, 0)))
        }
        return profile
    }

    func records(matching id: String? = nil) throws -> [HikingSavedRecord] {
        var result: [HikingSavedRecord] = []
        let scope = id == nil ? "" : "AND id = ?"
        try query("""
            SELECT id,activity,started,ended,seconds,distance,ascent,descent,
            (SELECT count(*) FROM fix WHERE fix.hike=hike.id),
            (SELECT sum(span) FROM
                (SELECT max(stamp)-min(stamp) AS span FROM fix WHERE fix.hike=hike.id GROUP BY segment))
            FROM hike WHERE ended IS NOT NULL \(scope) ORDER BY ended DESC
            """, id.map { [.text($0)] } ?? []) { s in
            result.append(HikingSavedRecord(id: Self.text(s,0), activity: Self.text(s,1),
                startedAt: Date(timeIntervalSince1970: sqlite3_column_double(s,2)), endedAt: Date(timeIntervalSince1970: sqlite3_column_double(s,3)),
                seconds: Int(sqlite3_column_double(s,4)), distanceMeters: sqlite3_column_double(s,5),
                ascentMeters: sqlite3_column_double(s,6), descentMeters: sqlite3_column_double(s,7), pointCount: Int(sqlite3_column_int64(s,8)),
                movingSeconds: min(Int(sqlite3_column_double(s,4)), Int(sqlite3_column_double(s,9)))))
        }
        return result
    }

    func delete(_ id: String) throws {
        let markerPhotos = try waypoints(for: id).compactMap(\.photoURL)
        try execute("DELETE FROM hike WHERE id=? AND ended IS NOT NULL", [.text(id)])
        guard sqlite3_changes(db) > 0 else { return }
        for url in markerPhotos { try? FileManager.default.removeItem(at: url) }
        if let folder = photoFolder(for: id) {
            try? FileManager.default.removeItem(at: folder)
        }
    }
}
