import Foundation
import ImageIO
import SQLite3
import UniformTypeIdentifiers
import zlib

extension HikingTrackStore {
    nonisolated static func backupPhoto(_ id: UUID, url: URL) throws -> HikingOSSFiles.Source {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = props[kCGImagePropertyPixelHeight] as? Int, height > 0,
              let type = CGImageSourceGetType(source),
              let mime = UTType(type as String)?.preferredMIMEType,
              ["image/jpeg", "image/png", "image/heic", "image/heif", "image/webp"].contains(mime) else {
            throw HikingOSSFileError.unsupportedPhoto
        }
        return HikingOSSFiles.Source(fileID: id, url: url, purpose: "activity_photo", mimeType: mime, width: width, height: height)
    }

    nonisolated static func exportTrack(directory: URL, activityID: UUID, recordID: String, to url: URL, markers: [LiveMarker] = []) throws {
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
        var ids = Set<String>()
        var lastTime: Double?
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
            guard total <= 500_000 else { throw HikingTrackCapacityError(limit: L10n.ui("50 万个定位点")) }
            if total % 512 == 0 { try Task.checkCancellation() }
            let id = Int(sqlite3_column_int(row, 0))
            if previous != id {
                segmentCount += 1
                guard segmentCount <= 4096 else { throw HikingTrackCapacityError(limit: L10n.ui("4,096 个轨迹段")) }
                if previous != nil { try writer.append("]},") }
                let fileID = sqlite3_column_type(row, 7) == SQLITE_NULL ? "segment-\(id)" : String(cString: sqlite3_column_text(row, 7))
                guard !fileID.isEmpty, ids.insert(fileID).inserted else { throw HikingOSSFileError.corruptFile }
                lastTime = nil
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
            let lon = sqlite3_column_double(row, 2)
            let lat = sqlite3_column_double(row, 3)
            guard (-180...180).contains(lon), (-90...90).contains(lat) else { throw HikingOSSFileError.corruptFile }
            if let stamp = optional(1) {
                guard stamp.isFinite, lastTime.map({ stamp >= $0 }) ?? true else { throw HikingOSSFileError.corruptFile }
                lastTime = stamp
            } else if !imported { throw HikingOSSFileError.corruptFile }
            let vacc = sqlite3_column_double(row, 6)
            let hacc = sqlite3_column_double(row, 5)
            let point = HikingExportPoint(
                seq: seq, time: optional(1).map { timestamp.string(from: Date(timeIntervalSince1970: $0)) },
                lon: lon, lat: lat,
                altitude_m: vacc >= 0 ? sqlite3_column_double(row, 4) : nil,
                horizontal_accuracy_m: hacc >= 0 ? hacc : nil, vertical_accuracy_m: vacc >= 0 ? vacc : nil,
                speed_mps: optional(9), speed_accuracy_mps: optional(10),
                course_deg: optional(11), course_accuracy_deg: optional(12)
            )
            if seq > 0 { try writer.append(",") }
            try writer.append(encoder.encode(point))
            seq += 1
        }
        guard total > 0 else { throw HikingOSSFileError.corruptFile }
        try writer.append("]}")
        try writer.append("],\"markers\":")
        try writer.append(encoder.encode(markers))
        try writer.append("}")
        try writer.finish()
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: url)
        }
    }
}

nonisolated struct HikingTrackCapacityError: LocalizedError {
    let limit: String
    var errorDescription: String? { L10n.ui("轨迹超过云端单文件上限（{1}），完整记录已保留在本机，可导出 GPX。", "\(limit)") }
}

nonisolated private struct HikingExportPoint: Encodable {
    let seq: Int
    let time: String?
    let lon, lat: Double
    let altitude_m, horizontal_accuracy_m, vertical_accuracy_m: Double?
    let speed_mps, speed_accuracy_mps, course_deg, course_accuracy_deg: Double?
}

nonisolated final class HikingGzipTrackWriter {
    private var stream: gzFile?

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
