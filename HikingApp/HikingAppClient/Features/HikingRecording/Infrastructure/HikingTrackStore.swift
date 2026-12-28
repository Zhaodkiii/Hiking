import CoreLocation
import Foundation
import SQLite3

nonisolated struct TrackStoreError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

final class HikingTrackStore {
    let directory: URL
    var cloudVisibilityOwner: Int64?
    var pendingPhotos: Set<UUID> = []
    private var db: OpaquePointer?
    nonisolated enum Value: Sendable {
        case text(String), number(Double), null
    }

    init(directory suppliedDirectory: URL? = nil) throws {
        let directory = suppliedDirectory ?? HikingFiles.root.appending(path: "Tracks", directoryHint: .isDirectory)
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var privateDirectory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try privateDirectory.setResourceValues(values)
        guard sqlite3_open(directory.appendingPathComponent("tracks.sqlite").path, &db) == SQLITE_OK
        else { throw error() }
        sqlite3_busy_timeout(db, 100)
        try execute("PRAGMA foreign_keys = ON")
        try execute("PRAGMA journal_mode = WAL")
        try execute("""
            CREATE TABLE IF NOT EXISTS hike (
            id TEXT PRIMARY KEY, activity TEXT NOT NULL, route INTEGER NOT NULL,
            started REAL NOT NULL, ended REAL, seconds REAL NOT NULL, distance REAL NOT NULL,
            ascent REAL NOT NULL, descent REAL NOT NULL, segment INTEGER NOT NULL)
            """)
        var columns = Set<String>()
        try query("PRAGMA table_info(hike)") { columns.insert(Self.text($0,1)) }
        // Identity is captured on insertion, independently of backup consent. Never
        // infer an owner for legacy rows from whoever signs in after an upgrade.
        if !columns.contains("local_owner") { try execute("ALTER TABLE hike ADD COLUMN local_owner INTEGER") }
        if !columns.contains("stats_version") {
            try execute("ALTER TABLE hike ADD COLUMN stats_version TEXT NOT NULL DEFAULT '1'")
        }
        if !columns.contains("moving_s") { try execute("ALTER TABLE hike ADD COLUMN moving_s REAL") }
        if !columns.contains("checkpoint_at") { try execute("ALTER TABLE hike ADD COLUMN checkpoint_at REAL") }
        if !columns.contains("pause_reason") {
            // Legacy rows have no reliable evidence of how recording stopped.
            try execute("ALTER TABLE hike ADD COLUMN pause_reason TEXT DEFAULT 'unknown'")
        }
        if !columns.contains("reference_id") {
            try execute("ALTER TABLE hike ADD COLUMN reference_id TEXT REFERENCES hike(id) ON DELETE SET NULL")
        }
        if !columns.contains("published_reference") { try execute("ALTER TABLE hike ADD COLUMN published_reference TEXT") }
        if !columns.contains("reference_reversed") {
            try execute("ALTER TABLE hike ADD COLUMN reference_reversed INTEGER NOT NULL DEFAULT 0")
        }
        if !columns.contains("plan_context") { try execute("ALTER TABLE hike ADD COLUMN plan_context TEXT") }
        try execute("""
            CREATE TABLE IF NOT EXISTS fix (
            hike TEXT NOT NULL REFERENCES hike(id) ON DELETE CASCADE, segment INTEGER NOT NULL,
            stamp REAL NOT NULL, lat REAL NOT NULL, lon REAL NOT NULL, altitude REAL NOT NULL,
            hacc REAL NOT NULL, vacc REAL NOT NULL, PRIMARY KEY(hike, stamp))
            """)
        try execute("""
            CREATE TABLE IF NOT EXISTS hike_segment (
                hike TEXT NOT NULL REFERENCES hike(id) ON DELETE CASCADE,
                segment INTEGER NOT NULL, file_id TEXT NOT NULL, start_reason TEXT NOT NULL,
                PRIMARY KEY(hike, segment), UNIQUE(hike, file_id))
            """)
        var segmentColumns = Set<String>()
        try query("PRAGMA table_info(hike_segment)") { segmentColumns.insert(Self.text($0, 1)) }
        for column in ["signal_gap", "continues_elevation"] where !segmentColumns.contains(column) {
            try execute("ALTER TABLE hike_segment ADD COLUMN \(column) INTEGER NOT NULL DEFAULT 0")
        }
        try execute("""
            CREATE TABLE IF NOT EXISTS fix_measurement (
                hike TEXT NOT NULL, stamp REAL NOT NULL, raw_stamp REAL, speed REAL, speed_accuracy REAL,
                course REAL, course_accuracy REAL, PRIMARY KEY(hike, stamp),
                FOREIGN KEY (hike, stamp) REFERENCES fix(hike, stamp) ON DELETE CASCADE)
            """)
        try execute("""
            CREATE TABLE IF NOT EXISTS hike_filter_summary (
                hike TEXT NOT NULL REFERENCES hike(id) ON DELETE CASCADE, segment INTEGER NOT NULL,
                reason TEXT NOT NULL, count INTEGER NOT NULL, PRIMARY KEY(hike, segment, reason))
            """)
        try execute("""
            CREATE TABLE IF NOT EXISTS hike_stats_history (
                hike TEXT NOT NULL REFERENCES hike(id) ON DELETE CASCADE, updated_at REAL NOT NULL,
                version TEXT NOT NULL, distance REAL NOT NULL, moving_s REAL, ascent REAL NOT NULL, descent REAL NOT NULL)
            """)
        try installReviewStorage()
        try installDestinationStorage()
        try installWaypointStorage()
        try installActivityOutbox()
        try installDraftOwnership()
        // Keep receipts after deletion so migration never resurrects removed hikes.
        try execute("CREATE TABLE IF NOT EXISTS hike_import (entry TEXT PRIMARY KEY, activity TEXT NOT NULL, owner TEXT NOT NULL)")
        try execute("CREATE INDEX IF NOT EXISTS hike_import_activity ON hike_import(activity)")
        try installPhotoOutbox()
        try installCloudRestoreStorage()
        try installCleanupQueue()
        HikingFixJournal.prune(in: directory)
    }

    isolated deinit { sqlite3_close_v2(db) }

    private func error() -> TrackStoreError {
        TrackStoreError(message: String(cString: sqlite3_errmsg(db)))
    }

    func query(_ sql: String, _ values: [Value] = [], row: (OpaquePointer) throws -> Void) throws {
        try TrackSQL.query(db, sql, values, row: row)
    }

    func execute(_ sql: String, _ values: [Value] = []) throws { try query(sql, values) { _ in } }

    func save(_ h: HikingTrackHeader, fixes: [(Int, CLLocation)] = [],
              segmentReasons: [Int: String] = [:], counts: [Int: [String: Int]] = [:],
              updateCheckpoint: Bool = true, updateReference: Bool = false) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("""
                INSERT INTO hike (id,activity,route,started,ended,seconds,distance,ascent,descent,segment,reference_id,moving_s,checkpoint_at,stats_version,pause_reason,local_owner) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET activity=excluded.activity, route=excluded.route,
                ended=excluded.ended, seconds=excluded.seconds, distance=excluded.distance,
                ascent=excluded.ascent, descent=excluded.descent, segment=excluded.segment, reference_id=excluded.reference_id,
                pause_reason=excluded.pause_reason, stats_version=excluded.stats_version, moving_s=excluded.moving_s, checkpoint_at=coalesce(excluded.checkpoint_at,hike.checkpoint_at)
                """, [.text(h.id), .text(h.activity), .number(h.referenceID == nil && h.publishedReference == nil ? 0 : 1),
                      .number(h.startedAt.timeIntervalSince1970), h.endedAt.map { .number($0.timeIntervalSince1970) } ?? .null,
                      .number(h.seconds), .number(h.distance), .number(h.ascent), .number(h.descent), .number(Double(h.segment)),
                      h.referenceID.map(Value.text) ?? .null, h.movingSeconds.map(Value.number) ?? .null,
                      updateCheckpoint ? .number(Date().timeIntervalSince1970) : .null, .text(h.statsVersion),
                      h.endedAt == nil ? h.pauseReason.map { .text($0.rawValue) } ?? .null : .null, localOwnerValue])
            if updateReference {
                let payload = try h.publishedReference.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
                try execute("UPDATE hike SET published_reference=?,reference_reversed=? WHERE id=?",
                            [payload.map(Value.text) ?? .null, .number(h.referenceReversed ? 1 : 0), .text(h.id)])
            }
            if updateReference, let plan = h.plan { try savePlanContext(plan, activityID: h.id) }
            let samples = TrackSamples(id: h.id, fixes: fixes, segmentReasons: segmentReasons, counts: counts)
            try samples.insert(into: db)
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    static func text(_ s: OpaquePointer, _ i: Int32) -> String { String(cString: sqlite3_column_text(s,i)) }

    // Old installations allowed a single open hike across all accounts. The
    // old constraint remains in force until the replacement is safely built.
    private func installDraftOwnership() throws {
        var installed = false
        try query("SELECT 1 FROM sqlite_master WHERE type='index' AND name='one_open_hike_per_owner'") { _ in
            installed = true
        }
        guard !installed else { return }
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("""
                UPDATE hike SET local_owner=(SELECT owner_id FROM hike_sync_activity WHERE hike_id=hike.id)
                WHERE ended IS NULL AND local_owner IS NULL
                """)
            try execute("""
                CREATE UNIQUE INDEX IF NOT EXISTS one_open_hike_per_owner
                ON hike (coalesce(local_owner,'guest')) WHERE ended IS NULL
                """)
            try execute("DROP INDEX IF EXISTS one_open_hike")
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func ownsOpenDraft(_ id: String) throws -> Bool {
        var visible = false
        try query("SELECT 1 FROM hike WHERE id=? AND ended IS NULL AND local_owner IS ?", [.text(id), localOwnerValue]) {
            _ in visible = true
        }
        return visible
    }

    func unfinished() throws -> HikingTrackHeader? {
        var header: HikingTrackHeader?
        try query("SELECT id,activity,reference_id,started,seconds,distance,ascent,descent,segment,moving_s,published_reference,plan_context,stats_version,pause_reason,reference_reversed FROM hike WHERE ended IS NULL AND local_owner IS ?", [localOwnerValue]) { s in
            let raw = sqlite3_column_type(s,10) == SQLITE_NULL ? nil : Self.text(s,10)
            let reference = raw.flatMap { try? JSONDecoder().decode(HikingPublishedReference.self, from: Data($0.utf8)) }
            let plan = sqlite3_column_type(s,11) == SQLITE_NULL ? nil :
                try? JSONDecoder().decode(HikingPlanRecordingContext.self, from: Data(Self.text(s,11).utf8))
            header = HikingTrackHeader(id: Self.text(s,0), activity: Self.text(s,1),
                referenceID: sqlite3_column_type(s,2) == SQLITE_NULL ? nil : Self.text(s,2),
                publishedReference: reference, referenceReversed: sqlite3_column_int(s, 14) != 0,
                plan: plan, startedAt: Date(timeIntervalSince1970: sqlite3_column_double(s,3)),
                seconds: sqlite3_column_double(s,4), distance: sqlite3_column_double(s,5), ascent: sqlite3_column_double(s,6),
                descent: sqlite3_column_double(s,7), movingSeconds: sqlite3_column_type(s,9) == SQLITE_NULL ? nil : sqlite3_column_double(s,9), segment: Int(sqlite3_column_int(s,8)), statsVersion: Self.text(s, 12),
                pauseReason: sqlite3_column_type(s,13) == SQLITE_NULL ? nil : HikingPauseReason(rawValue: Self.text(s,13)) ?? .unknown)
        }
        return header
    }

    // A draft left running by an interrupted process recovers as paused.
    // Do not advance checkpoint_at or change the last durable elapsed time.
    func recoverUnfinished() throws -> HikingTrackHeader? {
        guard var open = try unfinished() else { return nil }
        if open.pauseReason == nil {
            try execute("UPDATE hike SET pause_reason='interrupted' WHERE id=? AND ended IS NULL AND pause_reason IS NULL",
                        [.text(open.id)])
            open.pauseReason = .interrupted
        }
        return open
    }

    func readPublishedReference(for id: String) throws -> HikingPublishedReference? {
        var data: Data?
        try query("SELECT published_reference FROM hike WHERE id=? AND published_reference IS NOT NULL", [.text(id)]) {
            data = Data(Self.text($0, 0).utf8)
        }
        guard let data else { return nil }
        return try JSONDecoder().decode(HikingPublishedReference.self, from: data)
    }

    func readPlanContext(for id: String) throws -> HikingPlanRecordingContext? {
        var data: Data?
        try query("SELECT plan_context FROM hike WHERE id=? AND plan_context IS NOT NULL", [.text(id)]) {
            data = Data(Self.text($0, 0).utf8)
        }
        guard let data else { return nil }
        return try JSONDecoder().decode(HikingPlanRecordingContext.self, from: data)
    }

    func savePlanContext(_ plan: HikingPlanRecordingContext?, activityID: String) throws {
        let payload = try plan.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        try execute("UPDATE hike SET plan_context=? WHERE id=? AND plan_context IS NOT ?", [
            payload.map(Value.text) ?? .null, .text(activityID), payload.map(Value.text) ?? .null
        ])
    }

    func lastCheckpoint(for id: String) throws -> Date? {
        var date: Date?
        try query("""
            SELECT checkpoint_at FROM hike
            WHERE id=? AND checkpoint_at >= started + seconds - 0.001
            """, [.text(id)]) {
            date = Date(timeIntervalSince1970: sqlite3_column_double($0,0))
        }
        return date
    }

    /// Read the same display boundaries for the map, its color samples and elevation chart.
    /// Legacy imports may have a long interruption inside a single stored segment.
    /// Never renumber persisted segments or move photo/waypoint anchors.
    func forEachDisplayFix(_ id: String, _ visit: (CLLocation, Date?, Int, String?) -> Void) throws {
        var previousSegment: Int?
        var previous: CLLocation?
        var cadence = HikingHeightAccumulator()
        var display = -1
        try query("""
            SELECT f.segment,f.lat,f.lon,f.altitude,f.hacc,f.vacc,
                   CASE WHEN m.hike IS NULL THEN f.stamp ELSE m.raw_stamp END,
                   s.start_reason,s.signal_gap,h.stats_version,h.ended
            FROM fix f JOIN hike h ON f.hike=h.id
            LEFT JOIN fix_measurement m ON f.hike=m.hike AND f.stamp=m.stamp
            LEFT JOIN hike_segment s ON f.hike=s.hike AND f.segment=s.segment
            WHERE f.hike=? ORDER BY f.stamp
            """, [.text(id)]) { row in
            let segment = Int(sqlite3_column_int(row, 0))
            let date = sqlite3_column_type(row, 6) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(row, 6))
            let fix = CLLocation(coordinate: .init(latitude: sqlite3_column_double(row, 1), longitude: sqlite3_column_double(row, 2)),
                                 altitude: sqlite3_column_double(row, 3), horizontalAccuracy: sqlite3_column_double(row, 4),
                                 verticalAccuracy: sqlite3_column_double(row, 5), timestamp: date ?? .distantPast)
            var reason: String?
            if segment != previousSegment {
                display += 1
                cadence = HikingHeightAccumulator()
                if sqlite3_column_type(row, 7) != SQLITE_NULL { reason = Self.text(row, 7) }
                if sqlite3_column_int(row, 8) != 0 { reason = "signal_recovered" }
            } else if let previous, let date, previous.timestamp != .distantPast,
                      sqlite3_column_type(row, 10) != SQLITE_NULL, Self.text(row, 9) != HikingTrackHeader.currentStatsVersion {
                let gap = date.timeIntervalSince(previous.timestamp)
                if gap > 120 || (gap > 30 && cadence.isGap(seconds: gap, meters: fix.distance(from: previous))) {
                    display += 1
                    reason = "signal_recovered"
                    cadence = HikingHeightAccumulator()
                }
            }
            _ = cadence.add(nil, at: date)
            previousSegment = segment
            previous = fix
            visit(fix, date, display, reason)
        }
    }

    func segments(for id: String) throws -> [[CLLocationCoordinate2D]] {
        var result: [[CLLocationCoordinate2D]] = []
        try forEachDisplayFix(id) { fix, _, segment, _ in
            if result.count == segment { result.append([]) }
            result[segment].append(fix.coordinate)
        }
        return result
    }

    func elevationProfile(for id: String) throws -> HikingElevationProfile {
        var profile = HikingElevationProfile()
        try forEachDisplayFix(id) { fix, _, segment, _ in profile.append(fix, segment: segment) }
        return profile
    }

    var localOwnerValue: Value { cloudVisibilityOwner.map { .text(String($0)) } ?? .null }

    func requireLocalOwner(_ id: String, owner: Int64?) throws {
        var mismatch = false
        try query("""
            SELECT 1 FROM hike WHERE id=? AND local_owner IS NOT NULL AND local_owner IS NOT ?
            UNION ALL SELECT 1 FROM hike_import WHERE activity=? AND owner != 'guest' AND owner != ?
            """, [.text(id), owner.map { .text(String($0)) } ?? .null, .text(id), .text(owner.map(String.init) ?? "guest")]) {
                _ in mismatch = true
            }
        guard !mismatch else { throw HikingOSSFileError.anotherAccount }
    }

    /// Presented sheets may retain a record across account transitions.
    func requireVisibleRecord(_ id: String) throws {
        try requireLocalOwner(id, owner: cloudVisibilityOwner)
        if let state = try syncActivityState(recordID: id), state.ownerID != cloudVisibilityOwner {
            throw HikingOSSFileError.anotherAccount
        }
    }

    func records(matching id: String? = nil) throws -> [HikingSavedRecord] {
        var result: [HikingSavedRecord] = []
        let scope = id == nil ? "" : "AND id = ? COLLATE NOCASE"
        try query("""
            SELECT id,activity,started,ended,seconds,distance,ascent,descent,
            (SELECT count(*) FROM fix WHERE fix.hike=hike.id),
            moving_s, EXISTS(SELECT 1 FROM fix WHERE fix.hike=hike.id AND vacc BETWEEN 0 AND 15), stats_version, EXISTS(SELECT 1 FROM hike_import i WHERE i.activity=hike.id), plan_context
            FROM hike WHERE ended IS NOT NULL AND (local_owner IS NULL OR local_owner=?)
            AND NOT EXISTS(SELECT 1 FROM hike_import i WHERE i.activity=hike.id AND i.owner != ?)
            AND NOT EXISTS(SELECT 1 FROM hike_sync_activity sync WHERE sync.hike_id=hike.id COLLATE NOCASE
                AND (sync.owner_id IS NOT ? OR sync.deleted=1))
            \(scope) ORDER BY ended DESC
            """, [localOwnerValue, .text(cloudVisibilityOwner.map(String.init) ?? "guest"), localOwnerValue] + (id.map { [.text($0)] } ?? [])) { s in
            result.append(HikingSavedRecord(id: Self.text(s,0), activity: Self.text(s,1),
                startedAt: Date(timeIntervalSince1970: sqlite3_column_double(s,2)), endedAt: Date(timeIntervalSince1970: sqlite3_column_double(s,3)),
                seconds: Int(sqlite3_column_double(s,4)), distanceMeters: sqlite3_column_double(s,5),
                ascentMeters: sqlite3_column_double(s,6), descentMeters: sqlite3_column_double(s,7), pointCount: Int(sqlite3_column_int64(s,8)),
                importedHistory: sqlite3_column_int(s,12) != 0, hasElevation: sqlite3_column_int(s,10) != 0 || (Self.text(s,11) == "healthkit" && sqlite3_column_double(s,6) > 0),
                movingSeconds: sqlite3_column_type(s,9) == SQLITE_NULL || sqlite3_column_int64(s,8) < 2 ? nil : min(Int(sqlite3_column_double(s,4)), Int(sqlite3_column_double(s,9))),
                statsVersion: Self.text(s,11),
                planID: sqlite3_column_type(s,13) == SQLITE_NULL ? nil :
                    (try? JSONDecoder().decode(HikingPlanRecordingContext.self, from: Data(Self.text(s,13).utf8)))?.planID))
        }
        return result
    }

    private static let noRecordedPoints = """
        NOT EXISTS (SELECT 1 FROM fix f LEFT JOIN hike_segment s ON s.hike=f.hike AND s.segment=f.segment
        WHERE f.hike=hike.id AND s.start_reason IS NOT 'imported')
        """

    func hasOnlyImportedPoints(_ id: String) throws -> Bool {
        var result = false
        try query("SELECT 1 FROM hike WHERE id=? AND ended IS NULL AND " + Self.noRecordedPoints, [.text(id)]) { _ in result = true }
        return result
    }

    #if DEBUG
    func removeDebugDraft(_ id: String) throws {
        try execute("DELETE FROM hike WHERE id=? AND ended IS NULL AND local_owner IS ?", [.text(id), localOwnerValue])
        guard sqlite3_changes(db) == 1 else { throw TrackStoreError(message: L10n.ui("当前记录已改变，无法覆盖。")) }
        HikingFixJournal.clear(in: directory, activity: id)
        try? runPendingCleanup()
    }
    #endif

    func delete(_ id: String, discardUntracked: Bool = false) throws {
        try requireLocalOwner(id, owner: cloudVisibilityOwner)
        let condition = discardUntracked ? "ended IS NULL AND " + Self.noRecordedPoints : "ended IS NOT NULL"
        try execute("DELETE FROM hike WHERE id=? AND " + condition, [.text(id)])
        guard sqlite3_changes(db) > 0 else { throw TrackStoreError(message: L10n.ui("活动状态已改变，请重新打开记录。")) }
        HikingFixJournal.clear(in: directory, activity: id)
        try? runPendingCleanup()
    }
}
