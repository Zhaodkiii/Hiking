import CoreLocation
import Foundation
import SQLite3

nonisolated enum TrackSQL {
    typealias Value = HikingTrackStore.Value

    static func query(_ db: OpaquePointer?, _ sql: String, _ values: [Value],
                      row: (OpaquePointer) throws -> Void) throws {
        func error() -> TrackStoreError { TrackStoreError(message: String(cString: sqlite3_errmsg(db))) }
        var raw: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &raw, nil) == SQLITE_OK, let statement = raw else { throw error() }
        defer { sqlite3_finalize(statement) }
        try run(statement, values, row: row)
    }

    static func run(_ statement: OpaquePointer, _ values: [Value],
                    row: (OpaquePointer) throws -> Void = { _ in }) throws {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        func error() -> TrackStoreError {
            TrackStoreError(message: String(cString: sqlite3_errmsg(sqlite3_db_handle(statement))))
        }
        defer { sqlite3_reset(statement) }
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
            try row(statement)
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw error() }
    }
}

nonisolated struct TrackSamples: Sendable {
    typealias Value = HikingTrackStore.Value
    let id: String
    let fixes: [(Int, CLLocation)]
    let segmentReasons: [Int: String]
    let counts: [Int: [String: Int]]

    func insert(into db: OpaquePointer?) throws {
        func execute(_ sql: String, _ values: [Value]) throws {
            try TrackSQL.query(db, sql, values) { _ in }
        }
        for (segment, reason) in segmentReasons {
            try execute("INSERT INTO hike_segment(hike, segment, file_id, start_reason) VALUES(?,?,?,?)",
                        [.text(id), .number(Double(segment)), .text(UUID().uuidString), .text(reason)])
        }
        for (segment, reasons) in counts {
            for (reason, count) in reasons {
                try execute("""
                    INSERT INTO hike_filter_summary(hike,segment,reason,count) VALUES(?,?,?,?)
                    ON CONFLICT(hike,segment,reason) DO UPDATE SET count=count+excluded.count
                    """, [.text(id), .number(Double(segment)), .text(reason), .number(Double(count))])
            }
        }
        for (segment, p) in fixes {
            try execute("INSERT INTO fix(hike,segment,stamp,lat,lon,altitude,hacc,vacc) VALUES (?,?,?,?,?,?,?,?)",
                [.text(id), .number(Double(segment)), .number(p.timestamp.timeIntervalSince1970),
                 .number(p.coordinate.latitude), .number(p.coordinate.longitude),
                 .number(p.altitude.isFinite ? p.altitude : 0), .number(p.horizontalAccuracy),
                 .number(p.altitude.isFinite && p.verticalAccuracy.isFinite ? p.verticalAccuracy : -1)])
            let stamp = Value.number(p.timestamp.timeIntervalSince1970)
            func measured(_ value: Double) -> Value { value.isFinite && value >= 0 ? .number(value) : .null }
            try execute("""
                INSERT INTO fix_measurement(hike,stamp,raw_stamp,speed,speed_accuracy,course,course_accuracy)
                VALUES(?,?,?,?,?,?,?)
                """, [.text(id), stamp, stamp, measured(p.speed), measured(p.speedAccuracy),
                      measured(p.course), measured(p.courseAccuracy)])
        }
    }
}

/// The only mutable state (the SQLite connection and last result) is confined to queue.
nonisolated final class HikingRecordingWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Hiking.RecordingWriter", qos: .userInitiated)
    private let path: String
    private var db: OpaquePointer?
    private var failure: Error?

    init(directory: URL) {
        path = directory.appendingPathComponent("tracks.sqlite").path
    }

    deinit { sqlite3_close_v2(db) }

    struct Update: Sendable {
        let samples: TrackSamples
        let meters: Double
        let ascent: Double
        let descent: Double
        let seconds: Double
        let moving: Double?
        let segment: Int
        let checkpoint: Double
    }

    // Session admits a single outstanding batch. Pause and checkpoint use the same barrier.
    func submit(_ update: Update, ready: @escaping @MainActor @Sendable () -> Void) {
        queue.async {
            do {
                try self.write(update)
                self.failure = nil
            } catch { self.failure = error }
            DispatchQueue.main.async { ready() }
        }
    }

    func waitForCommit() throws {
        if let error = queue.sync(execute: { failure }) { throw error }
    }

    private func write(_ update: Update) throws {
        if db == nil {
            var connection: OpaquePointer?
            guard sqlite3_open_v2(path, &connection, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
                sqlite3_close_v2(connection)
                throw TrackStoreError(message: L10n.ui("无法写入轨迹数据库"))
            }
            sqlite3_busy_timeout(connection, 250)
            db = connection
        }
        func execute(_ sql: String, _ values: [TrackSQL.Value] = []) throws {
            try TrackSQL.query(db, sql, values) { _ in }
        }
        try execute("PRAGMA foreign_keys=ON")
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("""
                UPDATE hike SET distance=?,ascent=?,descent=?,seconds=?,moving_s=?,segment=?,checkpoint_at=?
                WHERE id=? AND ended IS NULL AND pause_reason IS NULL
                """, [.number(update.meters), .number(update.ascent), .number(update.descent),
                      .number(update.seconds), update.moving.map(TrackSQL.Value.number) ?? .null,
                      .number(Double(update.segment)), .number(update.checkpoint), .text(update.samples.id)])
            guard sqlite3_changes(db) == 1 else { throw TrackStoreError(message: L10n.ui("活动已结束")) }
            try update.samples.insert(into: db)
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}
