import Foundation
import ImageIO
import SQLite3
import UniformTypeIdentifiers
import zlib

extension HikingTrackStore {
    /// Collect the initial backup's original bytes. The transfer service freezes them before the first API request.
    func backupSources(recordID id: String, trackURL: URL, includeTrack: Bool = true) throws -> [HikingOSSFiles.Source] {
        guard let activityID = UUID(uuidString: id) else { throw HikingOSSFileError.unavailable }
        try requireFinishedRecord(id)
        var sources: [HikingOSSFiles.Source] = []
        if includeTrack {
            try exportTrack(activityID: activityID, recordID: id, to: trackURL)
            sources.append(.init(fileID: activityID, url: trackURL, purpose: "activity_track", mimeType: "application/gzip"))
        }
        for photoID in try album(for: id).photoIDs {
            guard let url = photoURL(photoID, recordID: id, thumbnail: false) else { throw HikingOSSFileError.unavailable }
            sources.append(try backupPhoto(photoID, url: url))
        }
        for waypoint in try waypoints(for: id) {
            if let url = waypoint.photoURL, let photoID = UUID(uuidString: waypoint.id) {
                sources.append(try backupPhoto(photoID, url: url))
            }
        }
        return sources
    }

    private func backupPhoto(_ id: UUID, url: URL) throws -> HikingOSSFiles.Source {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source),
              let mime = UTType(type as String)?.preferredMIMEType,
              ["image/jpeg", "image/png", "image/heic", "image/heif", "image/webp"].contains(mime) else {
            throw HikingOSSFileError.unsupportedPhoto
        }
        return HikingOSSFiles.Source(fileID: id, url: url, purpose: "activity_photo", mimeType: mime)
    }

    private func exportTrack(activityID: UUID, recordID: String, to url: URL) throws {
        var segments: [HikingTrackExport.Segment] = []
        var previous: Int?
        let timestamp = ISO8601DateFormatter()
        timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        try query("""
            SELECT segment, stamp, lon, lat, altitude, hacc, vacc
            FROM fix WHERE hike=? ORDER BY stamp
            """, [.text(recordID)]) { row in
            let id = Int(sqlite3_column_int(row, 0))
            if previous != id {
                segments.append(.init(id: "segment-\(id)"))
                previous = id
            }
            let verticalAccuracy = sqlite3_column_double(row, 6)
            let horizontalAccuracy = sqlite3_column_double(row, 5)
            let index = segments.count - 1
            segments[index].points.append(.init(
                seq: segments[index].points.count,
                time: timestamp.string(from: Date(timeIntervalSince1970: sqlite3_column_double(row, 1))),
                lon: sqlite3_column_double(row, 2), lat: sqlite3_column_double(row, 3),
                altitudeM: verticalAccuracy >= 0 ? sqlite3_column_double(row, 4) : nil,
                horizontalAccuracyM: horizontalAccuracy >= 0 ? horizontalAccuracy : nil,
                verticalAccuracyM: verticalAccuracy >= 0 ? verticalAccuracy : nil
            ))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(HikingTrackExport(activityID: activityID, segments: segments))
        try Self.gzipTrack(data).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static func gzipTrack(_ input: Data) throws -> Data {
        guard input.count < Int(UInt32.max) else { throw HikingOSSFileError.unavailable }
        var stream = z_stream()
        guard deflateInit2_(
            &stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        ) == Z_OK else { throw HikingOSSFileError.unavailable }
        defer { deflateEnd(&stream) }

        var output = Data(count: Int(deflateBound(&stream, uLong(input.count))))
        let status = output.withUnsafeMutableBytes { buffer in
            input.withUnsafeBytes { source in
                stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(source.count)
                stream.next_out = buffer.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(buffer.count)
                return deflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END else { throw HikingOSSFileError.unavailable }
        output.removeSubrange(Int(stream.total_out)..<output.count)
        return output
    }
}

private struct HikingTrackExport: Encodable {
    let schema_version = 1
    let activityID: UUID
    let revision = 1
    let source = "phone_gps"
    let coordinateSystem = "WGS84"
    let segments: [Segment]

    enum CodingKeys: String, CodingKey {
        case schema_version
        case activityID = "activity_id"
        case coordinateSystem = "coordinate_system"
        case revision, source, segments
    }

    struct Segment: Encodable {
        let id: String
        // Existing SQLite rows retain segment IDs, without the reason for each split.
        let start_reason = "legacy_unknown"
        var points: [Point] = []
    }

    struct Point: Encodable {
        let seq: Int
        let time: String
        let lon: Double
        let lat: Double
        let altitudeM: Double?
        let horizontalAccuracyM: Double?
        let verticalAccuracyM: Double?

        enum CodingKeys: String, CodingKey {
            case seq, time, lon, lat
            case altitudeM = "altitude_m"
            case horizontalAccuracyM = "horizontal_accuracy_m"
            case verticalAccuracyM = "vertical_accuracy_m"
        }
    }
}
