import Foundation
import CoreLocation
import CryptoKit
import SQLite3

nonisolated struct HikingGPXFiles: Sendable {
    let folder: URL

    struct Entry: Codable, Identifiable, Sendable {
        let id: UUID
        var name: String
        let digest: String
        let bytes: Int
        let date: Date
        let system: CoordinateSystem
        var summary: ImportSummary? = nil
        var workoutID: UUID? = nil
        var starred: Bool? = nil
        var sourceActivityID: String? = nil
        var importAsHistory: Bool? = nil
    }

    struct Source: Identifiable, Sendable {
        var id: UUID { entry.id }
        var entry: Entry
        let bytes: Data
        let document: HikingGPXDocument
    }

    func original(_ entry: Entry) -> URL {
        folder.appending(path: entry.id.uuidString).appending(path: "original.gpx")
    }

    static func safeName(_ name: String) -> String {
        let excluded = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
        let cleaned = name.components(separatedBy: excluded).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return cleaned.isEmpty ? "Hiking" : String(cleaned.prefix(55))
    }

    @concurrent static func open(_ url: URL, entry: Entry? = nil) async throws -> Source {
        let data = try HikingGPXDocument.readBytes(url)
        guard let text = String(data: data, encoding: .utf8) else { throw HikingGPXDocument.SourceError.invalid }
        let document = try HikingGPXDocument.parse(text).processedRecording()
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if let entry, digest != entry.digest { throw HikingGPXDocument.SourceError.invalid }
        var metadata = entry ?? Entry(id: UUID(), name: safeName(url.deletingPathExtension().lastPathComponent),
                                       digest: digest, bytes: data.count, date: Date(), system: .wgs84)
        var summary = ImportSummary(document, origin: metadata.summary?.origin ?? "GPX")
        if let saved = metadata.summary, metadata.workoutID != nil || metadata.sourceActivityID != nil {
            summary.retainTotals(from: saved)
        }
        metadata.summary = summary
        return Source(entry: metadata, bytes: data, document: document)
    }

    /// Refresh only derived previews from older versions. A missing original
    /// must not hide the rest of the library or discard its training totals.
    @concurrent func refreshedEntries() async throws -> [Entry] {
        var entries = try list()
        for index in entries.indices {
            try Task.checkCancellation()
            let item = entries[index]
            guard item.summary?.processingVersion != HikingTrackHeader.currentStatsVersion else { continue }
            do {
                let source = try await Self.open(original(item), entry: item)
                try Task.checkCancellation()
                let meta = folder.appending(path: item.id.uuidString).appending(path: "metadata.json")
                var latest = try JSONDecoder().decode(Entry.self, from: Data(contentsOf: meta))
                guard latest.id == item.id, latest.digest == item.digest else { continue }
                latest.summary = source.entry.summary
                entries[index] = latest
                try update(latest)
            } catch is CancellationError { throw CancellationError() }
            catch { continue }
        }
        return entries
    }

    func list() throws -> [Entry] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .compactMap { url -> Entry? in
                guard let id = UUID(uuidString: url.lastPathComponent) else { return nil }
                let data = try Data(contentsOf: url.appending(path: "metadata.json"))
                let item = try JSONDecoder().decode(Entry.self, from: data)
                guard item.id == id else { throw HikingGPXDocument.SourceError.invalid }
                return item
            }.sorted { $0.date > $1.date }
    }

    func save(_ source: Source, system: CoordinateSystem) throws -> Entry {
        let meta = source.entry
        if let match = try list().first(where: { entry in
            if let activity = meta.sourceActivityID { return entry.sourceActivityID == activity }
            return entry.digest == meta.digest || (meta.workoutID != nil && entry.workoutID == meta.workoutID)
        }) { return match }
        let temp = folder.appending(path: ".pending-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true,
                                               attributes: [.protectionKey: FileProtectionType.complete])
        defer { try? FileManager.default.removeItem(at: temp) }
        var local = temp
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try local.setResourceValues(flags)
        let entry = Entry(id: meta.id, name: meta.name, digest: meta.digest, bytes: meta.bytes, date: .now, system: system, summary: meta.summary, workoutID: meta.workoutID, sourceActivityID: meta.sourceActivityID, importAsHistory: meta.importAsHistory)
        try source.bytes.write(to: temp.appending(path: "original.gpx"), options: [.atomic, .completeFileProtection])
        try JSONEncoder().encode(entry).write(to: temp.appending(path: "metadata.json"), options: [.atomic, .completeFileProtection])
        try FileManager.default.moveItem(at: temp, to: folder.appending(path: entry.id.uuidString))
        return entry
    }

    func rename(_ item: Entry, to name: String) throws {
        var updated = item
        updated.name = Self.safeName(name)
        try update(updated)
    }

    func toggleStar(_ item: Entry) throws {
        var updated = item
        updated.starred = item.starred != true
        try update(updated)
    }

    private func update(_ updated: Entry) throws {
        try JSONEncoder().encode(updated).write(to: folder.appending(path: updated.id.uuidString).appending(path: "metadata.json"),
                                               options: [.atomic, .completeFileProtection])
    }

    func remove(_ item: Entry) throws {
        try FileManager.default.removeItem(at: folder.appending(path: item.id.uuidString))
    }
}

extension HikingGPXDocument {
    @concurrent func normalized(system: CoordinateSystem, routesOnly: Bool) async throws -> Self {
        func convert(_ item: HikingGPXPoint) throws -> HikingGPXPoint {
            try Task.checkCancellation()
            guard system != .wgs84 else { return item }
            let coordinate = HikingCoordinates.wgs84(item.coordinate, from: system)
            var point = item
            point.lat = coordinate.latitude
            point.lon = coordinate.longitude
            return point
        }
        let selected = routesOnly ? routes : try processedRecording().tracks
        return try Self(tracks: selected.map { line in
            HikingGPXSegment(name: line.name, note: line.note, points: try line.points.map(convert), continuesElevation: line.continuesElevation, startsAfterGap: line.startsAfterGap)
        }, markers: markers.map(convert), warnings: warnings, processed: true)
    }

    var length: Double {
        tracks.reduce(0) { total, segment in
            total + zip(segment.points, segment.points.dropFirst()).reduce(0.0) { sum, pair in
                let a = CLLocation(latitude: pair.0.lat, longitude: pair.0.lon)
                return sum + a.distance(from: CLLocation(latitude: pair.1.lat, longitude: pair.1.lon))
            }
        }
    }

    @MainActor func reference(name: String, libraryID: UUID? = nil) throws -> HikingPublishedReference {
        let lines = tracks.map { $0.points.map { [$0.lon, $0.lat] } }
        let data = try JSONSerialization.data(withJSONObject: ["type": "MultiLineString", "coordinates": lines])
        let key = "local-gpx-\((libraryID ?? UUID()).uuidString)"
        return HikingPublishedReference(id: key, versionId: key, versionNo: 1, title: name,
                                        geometry: try JSONDecoder().decode(HikingGeometry.self, from: data),
                                        markers: markers.enumerated().map { index, point in
                                            HikingReferenceMarker(point.name.isEmpty ? "航点 \(index + 1)" : point.name,
                                                                  at: point.coordinate)
                                        })
    }
}

extension HikingTrackStore {
    func gpxDocument(for record: HikingSavedRecord) throws -> HikingGPXDocument {
        guard try records(matching: record.id).first != nil else { throw HikingGPXDocument.SourceError.unavailable }
        var result = HikingGPXDocument()
        var last: Int?
        try query("""
            SELECT f.segment, f.lat, f.lon, f.altitude, f.vacc,
                   CASE WHEN m.hike IS NULL THEN f.stamp ELSE m.raw_stamp END, m.speed, f.hacc,
                   s.signal_gap, s.continues_elevation, coalesce(s.start_reason,'')
            FROM fix f LEFT JOIN fix_measurement m ON f.hike=m.hike AND f.stamp=m.stamp
            LEFT JOIN hike_segment s ON s.hike=f.hike AND s.segment=f.segment
            WHERE f.hike=? ORDER BY f.stamp
            """, [.text(record.id)]) { row in
            let index = Int(sqlite3_column_int(row, 0))
            if index != last {
                let gap = sqlite3_column_int(row, 8) == 1 || Self.text(row, 10) == "signal_recovered"
                result.tracks.append(.init(continuesElevation: sqlite3_column_int(row, 9) == 1, startsAfterGap: gap))
                last = index
            }
            let timestamp = sqlite3_column_type(row, 5) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(row, 5))
            let altitude = sqlite3_column_double(row, 4) >= 0 ? sqlite3_column_double(row, 3) : nil
            let speed = sqlite3_column_type(row, 6) == SQLITE_NULL ? nil : sqlite3_column_double(row, 6)
            let sample = HikingGPXPoint(lat: sqlite3_column_double(row, 1), lon: sqlite3_column_double(row, 2),
                                        date: timestamp, elevation: altitude, speed: speed,
                                        horizontalAccuracy: sqlite3_column_double(row, 7) >= 0 ? sqlite3_column_double(row, 7) : nil,
                                        verticalAccuracy: sqlite3_column_double(row, 4) > 0 ? sqlite3_column_double(row, 4) : nil)
            result.tracks[result.tracks.count - 1].points.append(sample)
        }
        result.markers = try waypoints(for: record.id).map {
            HikingGPXPoint(lat: $0.coordinate.latitude, lon: $0.coordinate.longitude, date: $0.createdAt,
                           name: $0.title, note: $0.note)
        }
        return result
    }

    // A continuation owns its geometry. Removing the library original never removes activity points.
    func createGPXContinuation(_ input: HikingGPXDocument) throws -> HikingTrackHeader {
        let gpx = try input.processedRecording()
        guard gpx.tracks.contains(where: { $0.points.count > 1 }), try unfinished() == nil else {
            throw HikingGPXDocument.SourceError.unavailable
        }
        guard gpx.markers.count <= 1_000, gpx.tracks.count < 4_096,
              gpx.tracks.reduce(0, { $0 + $1.points.count }) < 500_000 else {
            throw HikingGPXDocument.SourceError.continuationCapacity
        }
        guard gpx.markers.allSatisfy({ $0.name.unicodeScalars.count <= 160 && $0.note.unicodeScalars.count <= 4_000 }) else {
            throw HikingGPXDocument.SourceError.markerSize
        }
        for segment in gpx.tracks {
            var last: Date?
            for point in segment.points {
                guard let date = point.date else { continue }
                if let last, date < last { throw HikingGPXDocument.SourceError.timeOrder }
                last = date
            }
        }
        var header = HikingTrackHeader(activity: "徒步", referenceID: nil)
        header.segment = gpx.tracks.count - 1
        let start = header.startedAt.timeIntervalSince1970
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("""
                INSERT INTO hike(id,activity,route,started,seconds,distance,ascent,descent,segment,moving_s,checkpoint_at,stats_version,pause_reason,local_owner)
                VALUES(?,?,0,?,0,0,0,0,?,0,?,?,'imported',?)
                """, [.text(header.id), .text(header.activity), .number(start), .number(Double(header.segment)), .number(start), .text(header.statsVersion), localOwnerValue])
            for index in gpx.tracks.indices {
                try execute("INSERT INTO hike_segment(hike,segment,file_id,start_reason,signal_gap,continues_elevation) VALUES(?,?,?,'imported',?,?)",
                            [.text(header.id), .number(Double(index)), .text("segment-\(index)"),
                             .number(gpx.tracks[index].startsAfterGap ? 1 : 0), .number(gpx.tracks[index].continuesElevation ? 1 : 0)])
            }
            // Keep imported measurements in file order, before the current session, even for missing/future dates.
            var order = start - Double(gpx.tracks.reduce(0) { $0 + $1.points.count } + 1)
            for (index, segment) in gpx.tracks.enumerated() {
                for p in segment.points {
                    order += 1
                    try execute("INSERT INTO fix(hike,segment,stamp,lat,lon,altitude,hacc,vacc) VALUES(?,?,?,?,?,?,?,?)",
                                [.text(header.id), .number(Double(index)), .number(order), .number(p.lat), .number(p.lon),
                                 .number(p.elevation ?? 0), .number(p.horizontalAccuracy ?? -1),
                                 .number(p.elevation == nil ? -1 : p.verticalAccuracy ?? 0)])
                    try execute("INSERT INTO fix_measurement(hike,stamp,raw_stamp,speed) VALUES(?,?,?,?)",
                                [.text(header.id), .number(order), p.date.map { .number($0.timeIntervalSince1970) } ?? .null,
                                 p.speed.map(Value.number) ?? .null])
                }
            }
            for (index, point) in gpx.markers.enumerated() {
                let title = point.name.isEmpty ? L10n.ui("航点 {1}", "\(index + 1)") : point.name
                try execute("""
                    INSERT INTO hike_waypoint(id,hike,lat,lon,title,note,created,symbol,has_photo)
                    VALUES(?,?,?,?,?,?,?,'mappin',0)
                    """, [.text(UUID().uuidString), .text(header.id), .number(point.lat), .number(point.lon),
                          .text(title), .text(point.note), .number(point.date?.timeIntervalSince1970 ?? start)])
            }
            try execute("COMMIT")
            return header
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}

extension HikingGPXFiles {
    static func library(owner: Int64?) -> Self {
        let base = owner.map(HikingFiles.account) ?? HikingFiles.root.appending(path: "guest")
        return Self(folder: base.appending(path: "GPX", directoryHint: .isDirectory))
    }

    @concurrent static func activitySource(_ document: HikingGPXDocument, name: String, id: String,
                                    record: HikingSavedRecord? = nil) async throws -> Source {
        let tracks = try document.processedRecording().tracks.filter { $0.points.count > 1 }.map { segment in
            HikingGPXSegment(points: segment.points.map {
                HikingGPXPoint(lat: $0.lat, lon: $0.lon, elevation: $0.elevation)
            }, startsAfterGap: segment.startsAfterGap)
        }
        guard !tracks.isEmpty else { throw HikingGPXDocument.SourceError.noTrack }
        var source = try await converted(.init(tracks: tracks), name: safeName(name), origin: "徒步生成")
        if let record, record.id == id {
            source.entry.summary?.distance = record.distanceMeters
            source.entry.summary?.ascent = record.hasElevation ? record.ascentMeters : nil
            source.entry.summary?.descent = record.hasElevation ? record.descentMeters : nil
        }
        source.entry.sourceActivityID = id
        source.entry.name = safeName(name)
        return source
    }
}
