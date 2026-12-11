import Foundation

struct HikingRoutePublicationFiles {
    let accountID: Int64
    let activityID: UUID?
    var isRecoveredPublication = false

    private var draftURL: URL {
        let name = isRecoveredPublication ? "Recovered" : activityID?.uuidString ?? "GPX"
        return URL.applicationSupportDirectory
            .appending(path: "HikingPublicationDrafts/\(accountID)", directoryHint: .isDirectory)
            .appending(path: "\(name).json")
    }

    func read() throws -> HikingRoutePublicationDraft? {
        guard FileManager.default.fileExists(atPath: draftURL.path) else { return nil }
        return try JSONDecoder().decode(HikingRoutePublicationDraft.self, from: Data(contentsOf: draftURL))
    }

    func write(_ draft: HikingRoutePublicationDraft) throws {
        var folder = draftURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try JSONEncoder().encode(draft).write(to: draftURL, options: [.atomic, .completeFileProtection])
    }
}

nonisolated struct HikingPublicationGPX: Sendable {
    let text: String
    let segments: [[[Double]]]

    @concurrent static func read(_ url: URL) async throws -> Self {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        let limit = 2 * 1024 * 1024
        let data = try reader.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw SourceError.fileTooLarge }
        guard let text = String(data: data, encoding: .utf8) else { throw SourceError.invalid }
        let segments = try parse(text)
        return Self(text: text, segments: segments)
    }

    @concurrent static func restore(_ text: String) async throws -> Self {
        Self(text: text, segments: try parse(text))
    }

    private static func parse(_ text: String) throws -> [[[Double]]] {
        guard !text.localizedCaseInsensitiveContains("<!DOCTYPE"), !text.localizedCaseInsensitiveContains("<!ENTITY")
        else { throw SourceError.invalid }
        let parser = XMLParser(data: Data(text.utf8))
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = true
        let delegate = GPXDelegate()
        parser.delegate = delegate
        guard parser.parse(), delegate.valid, delegate.isGPX else { throw SourceError.invalid }
        let lines = delegate.tracks.isEmpty ? delegate.routes : delegate.tracks
        guard lines.contains(where: { $0.count > 1 }) else { throw SourceError.noTrack }
        guard lines.reduce(0, { $0 + $1.count }) <= 12_000 else { throw SourceError.invalid }
        return lines
    }

    enum SourceError: LocalizedError {
        case fileTooLarge, invalid, noTrack

        var errorDescription: String? {
            switch self {
            case .fileTooLarge: "GPX 文件超过 2 MB，请选取较小的轨迹文件。"
            case .invalid: "无法读取 GPX。请检查文件格式、坐标，以及点数是否超出 12,000。"
            case .noTrack: "GPX 内没有至少包含两个坐标的连续轨迹段。"
            }
        }
    }

    private final class GPXDelegate: NSObject, XMLParserDelegate {
        var valid = true
        var isGPX = false
        var tracks: [[[Double]]] = []
        var routes: [[[Double]]] = []
        private var stack: [String] = []
        private var segment: [[Double]] = []
        private var gpxNamespace: String?

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            let namespace = namespaceURI ?? ""
            if stack.isEmpty {
                isGPX = element == "gpx" && ["", "http://www.topografix.com/GPX/1/0",
                                             "http://www.topografix.com/GPX/1/1"].contains(namespace)
                gpxNamespace = namespace
            }
            stack.append(namespace == gpxNamespace ? element : "")
            if stack == ["gpx", "trk", "trkseg"] || stack == ["gpx", "rte"] {
                segment = []
            }
            guard stack == ["gpx", "trk", "trkseg", "trkpt"] || stack == ["gpx", "rte", "rtept"]
            else { return }
            guard let lon = attributes["lon"].flatMap(Double.init), (-180...180).contains(lon),
                  let lat = attributes["lat"].flatMap(Double.init), (-90...90).contains(lat)
            else {
                valid = false
                parser.abortParsing()
                return
            }
            segment.append([lon, lat])
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            if stack == ["gpx", "trk", "trkseg"], !segment.isEmpty { tracks.append(segment) }
            if stack == ["gpx", "rte"], !segment.isEmpty { routes.append(segment) }
            _ = stack.popLast()
        }
    }
}
