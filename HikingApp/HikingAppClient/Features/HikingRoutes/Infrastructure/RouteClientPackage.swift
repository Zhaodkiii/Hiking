import CoreLocation
import CryptoKit
import Foundation
import ImageIO
import UIKit

/// The only material allowed to cross the publication boundary. No source
/// documents, timestamps, private photo paths or raw track metadata are encoded.
nonisolated struct RouteClientPackage: Codable, Sendable {
    struct Photo: Codable {
        let fileId, thumbnailFileId: String
        let sortOrder: Int
    }
    struct Waypoint: Codable {
        let id, name, description, category: String
        let lon, lat: Double
        var photos: [Photo] = []
    }
    struct Sample: Codable {
        let distanceM, altitudeM: Double
    }
    struct Payload: Codable {
        let routeId, versionId: String
        let versionNo: Int
        let expectedVersionId, activityId: String?
        let sourceRevision: Int?
        let destinationId: String?
        let title, description, difficulty, routeType, coverage: String
        let estimatedDurationS: Int?
        let distanceM, trimStartM, trimEndM: Int
        let segments: [[[Double]]]
        let ascentM: Int?
        let elevationProfile: [[Sample]]
        var waypoints: [Waypoint]
        var photos: [Photo] = []
        var files: [String] = []
    }
    struct File: Codable {
        let fileId, path, sha256, contentMd5: String
        let size: Int
        var mime: String {
            if path.hasSuffix(".jpg") { return "image/jpeg" }
            return path == "track.geojson" ? "application/geo+json" : "application/json"
        }
        var role: String {
            switch path {
            case "track.geojson": "track"
            case "waypoints.json": "waypoints"
            case "offline/manifest.json": "manifest"
            default: path.hasSuffix("thumb.jpg") ? "thumbnail" : "photo"
            }
        }
    }
    struct Authorization: Codable {
        let token: String
        let created: Date

        var uploaded: Bool
    }

    let key: UUID
    var route: Payload
    var files: [File] = []
    var grants: [String: Authorization] = [:]
    var submitted = false

    static func directory(_ base: URL, _ key: UUID) -> URL {
        base.appending(path: key.uuidString, directoryHint: .isDirectory)
    }

    private static func journal(_ folder: URL) -> URL { folder.appending(path: "publication.json") }

    @concurrent static func read(_ folder: URL, key: UUID) async throws -> Self? {
        let file = journal(folder)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let value = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        guard value.key == key else { throw HikingOSSFileError.corruptFile }
        return value
    }

    func checkpoint(_ folder: URL) throws {
        try JSONEncoder().encode(self).write(to: Self.journal(folder), options: [.atomic, .completeFileProtection])
    }

    static func create(_ folder: URL) throws {
        var directory = folder
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try directory.setResourceValues(attributes)
    }

    private mutating func add(_ bytes: Data, path: String, folder: URL) throws -> String {
        try Task.checkCancellation()
        let id = UUID().uuidString.lowercased()
        try bytes.write(to: folder.appending(path: id), options: [.atomic, .completeFileProtection])
        files.append(.init(fileId: id, path: path, sha256: HikingImageDecoder.digest(bytes),
                           contentMd5: HikingDirectUpload.contentMD5(bytes), size: bytes.count))
        return id
    }

    /// Redraw on opaque white to flatten alpha as well as stripping EXIF, GPS,
    /// embedded previews and device metadata. Downsample before decoding pixels.
    private static func photo(_ url: URL, edge: Int, quality: CGFloat) throws -> Data {
        guard url.isFileURL, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw HikingOSSFileError.unavailable
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: edge
        ]
        guard let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw HikingOSSFileError.unsupportedPhoto
        }
        let size = CGSize(width: pixels.width, height: pixels.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let frame = CGRect(origin: .zero, size: size)
        let data = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: quality) {
            UIColor.white.setFill()
            $0.fill(frame)
            UIImage(cgImage: pixels).draw(in: frame)
        }
        guard !data.isEmpty else { throw HikingOSSFileError.unsupportedPhoto }
        return data
    }

    private mutating func addPhotos(_ approved: [HikingRoutePublicationPreview.Photo],
                                    sources: [UUID: URL], approvedHashes: [UUID: String], folder: URL) throws {
        for (offset, item) in approved.enumerated() {
            try Task.checkCancellation()
            guard let url = sources[item.id] else { throw HikingOSSFileError.unavailable }
            if let expected = approvedHashes[item.id] {
                let original = try Data(contentsOf: url, options: .mappedIfSafe)
                guard HikingImageDecoder.digest(original) == expected else { throw HikingOSSFileError.corruptFile }
            }
            let index = offset + 1
            let entry = try autoreleasepool {
                let display = try add(Self.photo(url, edge: 1920, quality: 0.85),
                                      path: "photos/\(index)/display.jpg", folder: folder)
                let thumb = try add(Self.photo(url, edge: 450, quality: 0.78),
                                    path: "photos/\(index)/thumb.jpg", folder: folder)
                return Photo(fileId: display, thumbnailFileId: thumb, sortOrder: index)
            }
            if let marker = item.waypointId {
                guard let i = route.waypoints.firstIndex(where: { $0.id == marker.uuidString.lowercased() }) else {
                    throw HikingOSSFileError.corruptFile
                }
                route.waypoints[i].photos.append(entry)
            } else {
                route.photos.append(entry)
            }
        }
    }

    private static func json(_ raw: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private mutating func writeOffline(lines: [[CLLocationCoordinate2D]], destination: String?, folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        guard var summary = try JSONSerialization.jsonObject(with: encoder.encode(route)) as? [String: Any] else {
            throw HikingOSSFileError.corruptFile
        }
        for field in ["trim_start_m", "trim_end_m", "activity_id", "source_revision", "files",
                      "expected_version_id", "segments", "route_id"] { summary.removeValue(forKey: field) }
        summary["id"] = route.routeId
        summary["destination_name"] = destination
        summary["geometry"] = ["type": "MultiLineString", "coordinates": route.segments] as [String: Any]
        let points: [String: Any] = ["route_id": route.routeId, "version_no": route.versionNo,
                                    "waypoints": summary["waypoints"] ?? [], "photos": summary["photos"] ?? []]
        _ = try add(Self.json(points), path: "waypoints.json", folder: folder)
        var bbox = [180.0, 90.0, -180.0, -90.0]
        for line in lines {
            for p in line {
                bbox[0] = min(bbox[0], p.longitude)
                bbox[1] = min(bbox[1], p.latitude)
                bbox[2] = max(bbox[2], p.longitude)
                bbox[3] = max(bbox[3], p.latitude)
            }
        }
        let track: [String: Any] = ["type": "MultiLineString", "coordinates": Self.geometry(lines, budget: 12_000)]
        _ = try add(Self.json(track), path: "track.geojson", folder: folder)
        let contents = files.map { item -> [String: Any] in
            ["file_id": item.fileId, "role": item.role, "path": item.path, "size": item.size,
             "sha256": item.sha256, "required": item.role != "photo"]
        }
        let manifest: [String: Any] = [
            "schema_version": 1, "route_id": route.routeId, "version_id": route.versionId,
            "version_no": route.versionNo, "route": summary, "bbox": bbox, "files": contents,
            "total_bytes": files.reduce(0) { $0 + $1.size }
        ]
        _ = try add(Self.json(manifest), path: "offline/manifest.json", folder: folder)
    }

    /// Keep both ends of each segment. A display simplification never contributes
    /// to distance, photo offsets or the privacy cut.
    static func geometry(_ lines: [[CLLocationCoordinate2D]], budget: Int) -> [[[Double]]] {
        let inner = lines.reduce(0) { $0 + max(0, $1.count - 2) }
        let room = max(0, budget - 2 * lines.count)
        return lines.compactMap { line -> [[Double]]? in
            guard line.count >= 2 else { return nil }
            let count = inner <= room ? line.count : 2 + room * (line.count - 2) / inner
            return (0..<count).map { i -> [Double] in
                let p = line[i * (line.count - 1) / (count - 1)]
                return [p.longitude, p.latitude]
            }
        }
    }

    /// Only samples strictly inside the approved interval may affect the ascent.
    static func elevation(_ points: [[HikingGPXPoint]], start: Int, end: Int, length: Double) -> (Int?, [[Sample]]) {
        var lines: [[Sample]] = []
        var sum = 0.0, ascent = 0.0
        for segment in points {
            var run: [Sample] = []
            var filter = HikingHeightAccumulator()
            var last: HikingGPXPoint?
            for point in segment {
                if let last, abs(last.lon - point.lon) <= 180 {
                    sum += PublicationPath.meters(last.coordinate, point.coordinate)
                } else {
                    if !run.isEmpty { lines.append(run); run = [] }
                    filter = .init()
                }
                last = point
                guard sum >= Double(start), sum <= length - Double(end),
                      let h = point.validElevation, (-500...9000).contains(h) else {
                    if !run.isEmpty { lines.append(run); run = [] }
                    filter = .init()
                    continue
                }
                ascent += filter.add(h, at: point.date).up
                run.append(.init(distanceM: sum - Double(start), altitudeM: h))
            }
            if !run.isEmpty { lines.append(run) }
        }
        let count = lines.reduce(0) { $0 + $1.count }
        guard count >= 2 else { return (nil, []) }
        let stride = (count + 511) / 512
        var index = 0
        let profile = lines.compactMap { line -> [Sample]? in
            let selected = line.filter { _ in
                defer { index += 1 }
                return index.isMultiple(of: stride)
            }
            return selected.count > 1 ? selected : nil
        }
        return (Int(ascent.rounded()), profile)
    }

    @concurrent static func build(key: UUID, folder: URL, input: HikingRoutePublicationInput,
                                  preview: HikingRoutePublicationPreview, previous: HikingRoutePublicationDraft.Published?,
                                  revision: Int?, samples: [[HikingGPXPoint]], photos: [UUID: URL],
                                  approvedHashes: [UUID: String] = [:]) async throws -> Self {
        try Task.checkCancellation()
        let path = PublicationPath(samples.map { $0.map(\.coordinate) })
        let start = input.trimStartM ?? 0, end = input.trimEndM ?? 0
        let lines = path.cropped(start: start, end: end)
        let length = path.length - Double(start + end)
        guard preview.destinationId != nil || preview.sourceActivityId != nil, !lines.isEmpty, lines.count <= 1024,
              length.isFinite, length >= 1, abs(length - preview.distanceM) < 0.1 else {
            throw HikingOSSFileError.corruptFile
        }
        let profile = elevation(samples, start: start, end: end, length: path.length)
        let body = Payload(routeId: previous?.routeID.lowercased() ?? UUID().uuidString.lowercased(),
                           versionId: UUID().uuidString.lowercased(), versionNo: (previous?.versionNo ?? 0) + 1,
                           expectedVersionId: previous?.versionID.lowercased(),
                           activityId: preview.sourceActivityId?.uuidString.lowercased(), sourceRevision: revision,
                           destinationId: preview.destinationId?.uuidString.lowercased(), title: preview.title,
                           description: input.description, difficulty: input.difficulty, routeType: input.routeType,
                           coverage: input.coverage, estimatedDurationS: input.estimatedDurationMinutes.map { $0 * 60 },
                           distanceM: Int(length.rounded()), trimStartM: start, trimEndM: end,
                           segments: geometry(lines, budget: 2048), ascentM: profile.0, elevationProfile: profile.1,
                           waypoints: preview.waypoints.map { .init(id: $0.id.uuidString.lowercased(),
                               name: $0.name, description: $0.description ?? "", category: $0.category ?? "mappin",
                               lon: $0.lon, lat: $0.lat) })
        var package = Self(key: key, route: body)
        // A partial build has never been granted or uploaded. Start it afresh.
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
        try create(folder)
        try package.addPhotos(preview.photos, sources: photos, approvedHashes: approvedHashes, folder: folder)
        try package.writeOffline(lines: lines, destination: input.destinationName, folder: folder)
        try package.checkpoint(folder)
        return package
    }
}
