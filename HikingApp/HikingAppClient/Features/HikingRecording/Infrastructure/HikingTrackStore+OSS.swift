import Foundation
import ImageIO
import SQLite3
import UniformTypeIdentifiers
import zlib

extension HikingTrackStore {
    /// Export the immutable track and identify photos still awaiting upload receipts.
    func backupSources(recordID id: String, trackURL: URL, includeTrack: Bool = true, preparedTrack: Bool = false, excluding: Set<UUID> = []) throws -> [HikingOSSFiles.Source] {
        guard let activityID = UUID(uuidString: id) else { throw HikingOSSFileError.unavailable }
        try requireFinishedRecord(id)
        var sources: [HikingOSSFiles.Source] = []
        if includeTrack {
            if !preparedTrack {
                try Self.exportTrack(directory: directory, activityID: activityID, recordID: id, to: trackURL)
            }
            sources.append(.init(fileID: activityID, url: trackURL, purpose: "activity_track", mimeType: "application/gzip"))
        }
        for photoID in try album(for: id).photoIDs where !excluding.contains(photoID) {
            guard let url = photoURL(photoID, recordID: id, thumbnail: false) else { throw HikingOSSFileError.unavailable }
            sources.append(try Self.backupPhoto(photoID, url: url))
        }
        for waypoint in try waypoints(for: id) {
            if let url = waypoint.photoURL, let photoID = UUID(uuidString: waypoint.id), !excluding.contains(photoID) {
                sources.append(try Self.backupPhoto(photoID, url: url))
            }
        }
        return sources
    }

    nonisolated static func backupPhoto(_ id: UUID, url: URL) throws -> HikingOSSFiles.Source {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source),
              let mime = UTType(type as String)?.preferredMIMEType,
              ["image/jpeg", "image/png", "image/heic", "image/heif", "image/webp"].contains(mime) else {
            throw HikingOSSFileError.unsupportedPhoto
        }
        return HikingOSSFiles.Source(fileID: id, url: url, purpose: "activity_photo", mimeType: mime)
    }

    nonisolated static func exportTrack(directory: URL, activityID: UUID, recordID: String, to url: URL) throws {
        var db: OpaquePointer?
        defer { sqlite3_close_v2(db) }
        guard sqlite3_open_v2(directory.appending(path: "tracks.sqlite").path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK
        else { throw HikingOSSFileError.unavailable }
        func query(_ sql: String, _ values: [Value], row: (OpaquePointer) throws -> Void) throws {
            try TrackSQL.query(db, sql, values, row: row)
        }
        try query("BEGIN", []) { _ in }
        var imported = false
        try query("SELECT 1 FROM hike_segment WHERE hike=? AND start_reason='imported' LIMIT 1", [.text(recordID)]) { _ in
            imported = true
        }
        let temp = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".part")
        defer { try? FileManager.default.removeItem(at: temp) }
        let writer = try HikingGzipTrackWriter(url: temp)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let timestamp = ISO8601DateFormatter()
        timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let source = imported ? "gpx_import" : "phone_gps"
        try writer.append("""
            {"schema_version":1,"activity_id":"\(activityID.uuidString)","revision":1,"source":"\(source)","coordinate_system":"WGS84","segments":[
            """)
        var previous: Int?
        var segmentCount = 0
        var total = 0
        var seq = 0
        try query("""
            SELECT f.segment, CASE WHEN m.hike IS NULL THEN f.stamp ELSE m.raw_stamp END,
                   f.lon, f.lat, f.altitude, f.hacc, f.vacc, s.file_id, s.start_reason,
                   m.speed, m.speed_accuracy, m.course, m.course_accuracy
            FROM fix f LEFT JOIN hike_segment s ON s.hike=f.hike AND s.segment=f.segment
            LEFT JOIN fix_measurement m ON m.hike=f.hike AND m.stamp=f.stamp
            WHERE f.hike=? ORDER BY f.stamp
            """, [.text(recordID)]) { row in
            total += 1
            guard total <= 500_000 else { throw HikingTrackCapacityError(limit: "50 万个定位点") }
            if total % 512 == 0 { try Task.checkCancellation() }
            let id = Int(sqlite3_column_int(row, 0))
            if previous != id {
                segmentCount += 1
                guard segmentCount <= 4096 else { throw HikingTrackCapacityError(limit: "4,096 个轨迹段") }
                if previous != nil { try writer.append("]},") }
                let fileID = sqlite3_column_type(row, 7) == SQLITE_NULL ? "segment-\(id)" : String(cString: sqlite3_column_text(row, 7))
                let reason = sqlite3_column_type(row, 8) == SQLITE_NULL ? "legacy_unknown" : String(cString: sqlite3_column_text(row, 8))
                try writer.append("{\"id\":")
                try writer.append(encoder.encode(fileID))
                try writer.append(",\"start_reason\":")
                try writer.append(encoder.encode(reason))
                try writer.append(",\"points\":[")
                seq = 0
                previous = id
            }
            func optional(_ column: Int32) -> Double? {
                sqlite3_column_type(row, column) == SQLITE_NULL ? nil : sqlite3_column_double(row, column)
            }
            let vacc = sqlite3_column_double(row, 6)
            let hacc = sqlite3_column_double(row, 5)
            let point = HikingExportPoint(
                seq: seq, time: optional(1).map { timestamp.string(from: Date(timeIntervalSince1970: $0)) },
                lon: sqlite3_column_double(row, 2), lat: sqlite3_column_double(row, 3),
                altitude_m: vacc >= 0 ? sqlite3_column_double(row, 4) : nil,
                horizontal_accuracy_m: hacc >= 0 ? hacc : nil, vertical_accuracy_m: vacc >= 0 ? vacc : nil,
                speed_mps: optional(9), speed_accuracy_mps: optional(10),
                course_deg: optional(11), course_accuracy_deg: optional(12)
            )
            if seq > 0 { try writer.append(",") }
            try writer.append(encoder.encode(point))
            seq += 1
        }
        if previous != nil { try writer.append("]}") }
        try writer.append("]}")
        try writer.finish()
        let size = try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 50 * 1024 * 1024 else { throw HikingTrackCapacityError(limit: "压缩后 50 MiB") }
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: url)
        }
    }
}

nonisolated struct HikingTrackCapacityError: LocalizedError {
    let limit: String
    var errorDescription: String? { "轨迹超过云端单文件上限（\(limit)），完整记录已保留在本机，可导出 GPX。" }
}

nonisolated private struct HikingExportPoint: Encodable {
    let seq: Int
    let time: String?
    let lon, lat: Double
    let altitude_m, horizontal_accuracy_m, vertical_accuracy_m: Double?
    let speed_mps, speed_accuracy_mps, course_deg, course_accuracy_deg: Double?
}

nonisolated private final class HikingGzipTrackWriter {
    private var stream: gzFile?
    private var expanded = 0

    init(url: URL) throws {
        try Data().write(to: url, options: [.completeFileProtectionUntilFirstUserAuthentication])
        guard let file = gzopen(url.path, "wb") else { throw HikingOSSFileError.unavailable }
        stream = file
    }

    deinit { if let stream { gzclose(stream) } }

    func append(_ text: String) throws {
        try append(Data(text.utf8))
    }

    func append(_ data: Data) throws {
        expanded += data.count
        guard expanded <= 160 * 1024 * 1024 else { throw HikingTrackCapacityError(limit: "解压后 160 MiB") }
        guard let stream else { throw HikingOSSFileError.unavailable }
        let written = data.withUnsafeBytes { gzwrite(stream, $0.baseAddress, UInt32($0.count)) }
        guard written == data.count else { throw HikingOSSFileError.unavailable }
    }

    func finish() throws {
        guard let stream else { throw HikingOSSFileError.unavailable }
        self.stream = nil
        guard gzclose(stream) == Z_OK else { throw HikingOSSFileError.unavailable }
    }
}
