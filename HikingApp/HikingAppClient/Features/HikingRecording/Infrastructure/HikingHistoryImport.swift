import CryptoKit
import Foundation
import SQLite3

extension HikingGPXFiles {
    @concurrent func historyCandidates() async throws -> [Entry] {
        try list().filter(\.automaticHistory)
    }
}

extension HikingGPXFiles.Entry {
    nonisolated var automaticHistory: Bool {
        guard sourceActivityID == nil else { return false }
        if let importAsHistory { return importAsHistory }
        // Older versions stored no purpose. Only infer it for walking / hiking workouts.
        return workoutID != nil && (name.hasPrefix("步行 · ") || name.hasPrefix("徒步 · "))
    }
}

extension HikingTrackStore {
    func remainingImports(_ entries: [HikingGPXFiles.Entry]) throws -> [HikingGPXFiles.Entry] {
        var done = Set<String>()
        try query("SELECT entry FROM hike_import") { done.insert(Self.text($0, 0)) }
        return entries.filter { $0.sourceActivityID == nil && !done.contains($0.id.uuidString) }
    }
}

extension HikingRecordingSession {
    func addHistory(_ entries: [HikingGPXFiles.Entry], files: HikingGPXFiles) async -> [String] {
        guard let store else { return [L10n.ui("无法打开徒步记录")] }
        let owner = Int64(files.folder.lastPathComponent)
        var issues = [String]()
        var changed = false
        defer {
            if changed {
                reloadVisibleRecords()
                activitySyncDidChange?()
            }
        }
        for entry in entries {
            guard !Task.isCancelled else { break }
            guard store.cloudVisibilityOwner == owner else {
                issues.append(L10n.ui("账号已切换，未完成的线路可在原账号的「我的线路」中补录。"))
                break
            }
            do {
                let source = try await HikingGPXFiles.open(files.original(entry), entry: entry)
                guard store.cloudVisibilityOwner == owner else { throw HikingOSSFileError.accountChanged }
                try await HikingHistoryImport.save(source, in: store.directory, owner: owner)
                changed = true
            } catch {
                issues.append("\(entry.name) · \(error.localizedDescription)")
            }
        }
        return issues
    }
}

nonisolated enum HikingHistoryImport {
    typealias Value = TrackSQL.Value

    // Stable across devices and file renames. Never share a private activity ID across accounts.
    static func identifier(_ entry: HikingGPXFiles.Entry, owner: String) -> String {
        let origin = entry.workoutID?.uuidString ?? entry.digest
        var bytes = Array(SHA256.hash(data: Data("hike/\(owner)/\(origin)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 15) | 0x80
        bytes[8] = (bytes[8] & 63) | 0x80
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)).uuidString }
    }

    @concurrent static func save(_ source: HikingGPXFiles.Source, in directory: URL, owner: Int64?) async throws {
        let entry = source.entry
        guard entry.sourceActivityID == nil else { return }
        let doc = try await source.document.normalized(system: entry.system, routesOnly: source.document.tracks.isEmpty)
        let workout = entry.workoutID == nil ? nil : entry.summary
        let summary = workout.flatMap { $0.workoutDuration == nil ? nil : $0 } ?? ImportSummary(doc, origin: "GPX")
        guard summary.distance.isFinite, summary.distance > 0 else { throw HikingImportError.empty }
        guard doc.tracks.count <= 4096, doc.markers.count <= 1000 else {
            throw TrackStoreError(message: L10n.ui("历史活动最多支持 4,096 段、1,000 个航点，原线路已保留。"))
        }
        var first: Date?, last: Date?
        let descent = summary.descent ?? 0
        for segment in doc.tracks {
            var prior: Date?
            for point in segment.points {
                if let date = point.date {
                    if let prior, date < prior { throw HikingGPXDocument.SourceError.timeOrder }
                    prior = date
                    first = min(first ?? date, date)
                    last = max(last ?? date, date)
                }
            }
        }
        guard descent.isFinite, (summary.ascent ?? 0).isFinite else { throw HikingGPXDocument.SourceError.invalid }
        guard let first = workout?.workoutStart ?? first, let last = workout?.workoutEnd ?? last, first < last else {
            throw TrackStoreError(message: L10n.ui("缺少有效起止时间，已保留线路，未计入徒步。"))
        }
        let elapsed = last.timeIntervalSince(first)
        let duration = workout?.workoutDuration.flatMap { $0 > 0 && $0 <= elapsed ? $0 : nil } ?? elapsed
        let start = first.timeIntervalSince1970
        let key = owner.map(String.init) ?? "guest"
        let id = identifier(entry, owner: key)
        var db: OpaquePointer?
        defer { sqlite3_close_v2(db) }
        guard sqlite3_open_v2(directory.appending(path: "tracks.sqlite").path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK
        else { throw HikingGPXDocument.SourceError.unavailable }
        sqlite3_busy_timeout(db, 3000)
        func execute(_ sql: String, _ values: [Value] = []) throws {
            try TrackSQL.query(db, sql, values) { _ in }
        }
        try execute("PRAGMA foreign_keys=ON")
        try Task.checkCancellation()
        try execute("BEGIN IMMEDIATE")
        var committed = false
        defer { if !committed { try? execute("ROLLBACK") } }
        try TrackSQL.query(db, "SELECT account_id FROM hike_sync_context WHERE account_id IS NOT NULL", []) { row in
            guard owner == sqlite3_column_int64(row, 0) else { throw HikingOSSFileError.accountChanged }
        }
        var exists = false
        try TrackSQL.query(db, """
            SELECT 1 FROM hike_import WHERE entry=? OR activity=?
            UNION ALL SELECT 1 FROM hike WHERE id=? COLLATE NOCASE
            UNION ALL SELECT 1 FROM hike_sync_activity WHERE hike_id=? COLLATE NOCASE
            """, [.text(entry.id.uuidString), .text(id), .text(id), .text(id)]) { _ in exists = true }
        try execute("INSERT OR IGNORE INTO hike_import(entry,activity,owner) VALUES(?,?,?)",
                    [.text(entry.id.uuidString), .text(id), .text(key)])
        if !exists {
            try execute("""
                INSERT INTO hike(id,activity,route,started,ended,seconds,distance,ascent,descent,segment,stats_version)
                VALUES(?,'徒步',0,?,?,?,?,?,?,?,?)
                """, [.text(id), .number(start), .number(last.timeIntervalSince1970), .number(duration),
                      .number(summary.distance), .number(summary.ascent ?? 0), .number(descent), .number(Double(doc.tracks.count - 1)),
                      .text(workout?.workoutDuration == nil ? HikingTrackHeader.currentStatsVersion : "healthkit")])
            if owner != nil {
                // Bind even while paused. The existing queue enforces the account's sync switch.
                try execute("INSERT OR IGNORE INTO hike_sync_activity(hike_id,owner_id,local_revision) VALUES(?,?,1)",
                            [.text(id), .text(key)])
            }
            try insertPoints(doc, id: id, start: start, db: db)
            for (index, point) in doc.markers.enumerated() {
                guard point.name.unicodeScalars.count <= 160, point.note.unicodeScalars.count <= 4000 else {
                    throw HikingGPXDocument.SourceError.markerSize
                }
                try execute("""
                    INSERT INTO hike_waypoint(id,hike,lat,lon,title,note,created,symbol,has_photo)
                    VALUES(?,?,?,?,?,?,?,'mappin',0)
                    """, [.text(UUID().uuidString), .text(id), .number(point.lat), .number(point.lon),
                          .text(point.name.isEmpty ? "航点 \(index+1)" : point.name), .text(point.note),
                          .number(point.date?.timeIntervalSince1970 ?? start)])
            }
        }
        try Task.checkCancellation()
        try execute("COMMIT")
        committed = true
    }

    private static func insertPoints(_ doc: HikingGPXDocument, id: String, start: Double, db: OpaquePointer?) throws {
        var fix: OpaquePointer?, measurement: OpaquePointer?
        defer { sqlite3_finalize(fix); sqlite3_finalize(measurement) }
        let a = "INSERT INTO fix(hike,segment,stamp,lat,lon,altitude,hacc,vacc) VALUES(?,?,?,?,?,?,?,?)"
        let b = "INSERT INTO fix_measurement(hike,stamp,raw_stamp,speed) VALUES(?,?,?,?)"
        guard sqlite3_prepare_v2(db, a, -1, &fix, nil) == SQLITE_OK, let fix,
              sqlite3_prepare_v2(db, b, -1, &measurement, nil) == SQLITE_OK, let measurement else {
            throw HikingGPXDocument.SourceError.unavailable
        }
        var order = start - 0.001
        for (index, segment) in doc.tracks.enumerated() {
            try TrackSQL.query(db, "INSERT INTO hike_segment(hike,segment,file_id,start_reason,signal_gap,continues_elevation) VALUES(?,?,?,'imported',?,?)",
                               [.text(id), .number(Double(index)), .text("segment-\(index)"),
                                .number(segment.startsAfterGap ? 1 : 0), .number(segment.continuesElevation ? 1 : 0)]) { _ in }
            for point in segment.points {
                try Task.checkCancellation()
                let raw = point.date?.timeIntervalSince1970
                order = max(order + 0.001, raw ?? start)
                try TrackSQL.run(fix, [.text(id), .number(Double(index)), .number(order), .number(point.lat),
                                       .number(point.lon), .number(point.elevation ?? 0), .number(point.horizontalAccuracy ?? -1),
                                       .number(point.elevation == nil ? -1 : point.verticalAccuracy ?? 0)])
                try TrackSQL.run(measurement, [.text(id), .number(order), raw.map(Value.number) ?? .null,
                                              point.speed.map(Value.number) ?? .null])
            }
        }
    }
}
