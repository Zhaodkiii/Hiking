#if DEBUG
import Foundation
import ImageIO

/// Extra fields from 两步路 placemarks. Keep the index of each original Point.
nonisolated final class HikingDebugMarkers {
    private var field = ""
    private var descriptionText = ""
    private var time: Date?
    private var note = ""
    private var index: Int?
    var photos = [Int: String]()
    var dates = [Int: Date]()
    var notes = [Int: String]()

    func start(_ element: String, attributes: [String: String]) {
        if element == "Placemark" {
            descriptionText = ""
            time = nil
            index = nil
            note = ""
        }
        if element == "Data" { field = attributes["name"] ?? "" }
    }

    func end(_ element: String, parent: String?, value: String, count: Int) {
        switch (parent, element) {
        case ("Placemark", "description"): descriptionText = value
        case ("Data", "value"):
            if field == "Time", let stamp = Double(value), stamp.isFinite {
                time = Date(timeIntervalSince1970: stamp > 1e11 ? stamp / 1000 : stamp)
            }
            if field == "description" { note = value }
        case (_, "Point"): index = count
        case (_, "Placemark"):
            guard let index, index < count else { return }
            dates[index] = time
            if let match = descriptionText.firstMatch(of: /(?i)<img\b[^>]*?\bsrc\s*=\s*["']([^"']+)["']/) {
                photos[index] = String(match.1)
            }
            if note.isEmpty {
                note = descriptionText.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            }
            notes[index] = String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4000))
        default: break
        }
    }
}

@MainActor @Observable final class HikingDebugImport {
    static let shared = HikingDebugImport(root: URL.applicationSupportDirectory.appending(path: "DebugHikes"))
    private let root: URL
    private var pointer: URL { root.appending(path: "current") }
    private(set) var session: HikingRecordingSession?
    private(set) var busy = false

    init(root: URL) {
        self.root = root
        if let value = try? String(contentsOf: pointer, encoding: .utf8), let id = UUID(uuidString: value) {
            session = HikingRecordingSession(storeDirectory: root.appending(path: id.uuidString))
        }
    }

    func clear() throws {
        guard !busy else { return }
        if FileManager.default.fileExists(atPath: pointer.path) { try FileManager.default.removeItem(at: pointer) }
        let old = session?.store?.directory
        session = nil
        if let old { try FileManager.default.removeItem(at: old) }
    }

    func replace(with url: URL, recording: HikingRecordingSession? = nil) async throws {
        let target = recording?.debugTargetID
        if recording != nil && target == nil { throw HikingGPXDocument.SourceError.unavailable }
        guard !busy else { return }
        busy = true
        defer { busy = false }
        // Build a complete private store before switching the pointer.
        let id = UUID().uuidString
        let directory = root.appending(path: id)
        do {
            var privateRoot = root
            try FileManager.default.createDirectory(at: privateRoot, withIntermediateDirectories: true)
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try privateRoot.setResourceValues(attributes)
            let store = try HikingTrackStore(directory: directory)
            let photos = try await Self.prepare(url, directory: directory)
            guard let record = try store.records().first else { throw HikingImportError.empty }
            var ids = [String]()
            try store.query("SELECT id FROM hike_waypoint WHERE hike=? ORDER BY rowid", [.text(record.id)]) {
                ids.append(HikingTrackStore.text($0, 0))
            }
            for index in photos {
                guard ids.indices.contains(index) else { throw HikingImportError.kml }
                let folder = directory.appending(path: "WaypointPhotos")
                try FileManager.default.moveItem(at: folder.appending(path: String(index)), to: folder.appending(path: ids[index]))
                try store.execute("UPDATE hike_waypoint SET has_photo=1,symbol='camera.fill' WHERE id=?", [.text(ids[index])])
            }
            let next = HikingRecordingSession(storeDirectory: directory)
            guard next.records.first != nil else { throw HikingGPXDocument.SourceError.unavailable }
            try Task.checkCancellation()
            try id.write(to: pointer, atomically: true, encoding: .utf8)
            let old = session?.store?.directory
            if let recording, let target {
                do { try recording.replaceRecording(with: next, target: target) }
                catch {
                    if let old { try old.lastPathComponent.write(to: pointer, atomically: true, encoding: .utf8) }
                    else { try FileManager.default.removeItem(at: pointer) }
                    throw error
                }
            }
            session = next
            if let old { try? FileManager.default.removeItem(at: old) }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    @concurrent private static func prepare(_ url: URL, directory: URL) async throws -> [Int] {
        let ext = url.pathExtension.lowercased()
        let bytes = try HikingGPXDocument.readBytes(url)
        let extra = HikingDebugMarkers()
        var doc: HikingGPXDocument
        if ext == "kmz" || ext == "kml" {
            let reader = HikingKML()
            reader.debugMarkers = extra
            doc = try reader.decode(ext == "kmz" ? HikingKMZ.mainDocument(bytes) : bytes)
        } else {
            guard let text = String(data: bytes, encoding: .utf8) else { throw HikingGPXDocument.SourceError.invalid }
            doc = try HikingGPXDocument.parse(text)
        }
        doc = try await doc.normalized(system: .wgs84, routesOnly: doc.tracks.isEmpty)
        let points = doc.tracks.flatMap(\.points)
        guard points.count > 1 else { throw HikingImportError.empty }
        guard doc.markers.count <= 1000 else { throw HikingGPXDocument.SourceError.continuationCapacity }
        let times = points.compactMap(\.date)
        let timed = times.count == points.count && times.last! > times.first! && !zip(times, times.dropFirst()).contains { $0 > $1 }
        let duration = timed ? times.last!.timeIntervalSince(times.first!) : max(1, ImportSummary(doc, origin: "Debug").distance * 0.9)
        let now = Date()
        let start = max(Calendar.current.startOfDay(for: now), now.addingTimeInterval(-duration))
        var ordinal = 0
        for line in doc.tracks.indices {
            for i in doc.tracks[line].points.indices {
                let offset = timed ? times[ordinal].timeIntervalSince(times[0]) : duration * Double(ordinal) / Double(points.count - 1)
                doc.tracks[line].points[i].date = start.addingTimeInterval(offset)
                ordinal += 1
            }
        }
        var photos = [Int]()
        let folder = directory.appending(path: "WaypointPhotos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in doc.markers.indices {
            try Task.checkCancellation()
            var marker = doc.markers[i]
            marker.note = extra.notes[i] ?? marker.note
            if timed, let date = extra.dates[i] ?? marker.date {
                marker.date = start.addingTimeInterval(min(duration, max(0, date.timeIntervalSince(times[0]))))
            } else {
                let fraction = marker.name == "起点" ? 0 : marker.name == "终点" ? 1 : Double(i + 1) / Double(doc.markers.count + 1)
                marker.date = start.addingTimeInterval(duration * fraction)
            }
            if ext == "kmz", let path = extra.photos[i], !path.contains("://") {
                let data = try HikingKMZ.read(bytes, named: path)
                guard let image = CGImageSourceCreateWithData(data as CFData, nil),
                      CGImageSourceCopyPropertiesAtIndex(image, 0, nil) != nil else { throw HikingWaypointError.invalidPhoto }
                try data.write(to: folder.appending(path: String(i)))
                photos.append(i)
                if marker.name.isEmpty { marker.name = "照片 \(photos.count)" }
            }
            doc.markers[i] = marker
        }
        let entry = HikingGPXFiles.Entry(id: UUID(), name: url.lastPathComponent, digest: UUID().uuidString,
                                         bytes: bytes.count, date: now, system: .wgs84)
        try await HikingHistoryImport.save(.init(entry: entry, bytes: bytes, document: doc), in: directory, owner: nil)
        return photos
    }
}
#endif
