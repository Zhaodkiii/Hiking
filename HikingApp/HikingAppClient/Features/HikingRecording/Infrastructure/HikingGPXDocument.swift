import Foundation
import CoreLocation

nonisolated struct HikingGPXPoint: Sendable {
    var lat: Double
    var lon: Double
    var date: Date?
    var elevation: Double?
    var speed: Double?
    var horizontalAccuracy: Double?
    var verticalAccuracy: Double?

    var validElevation: Double? {
        if let accuracy = verticalAccuracy, !(0...15).contains(accuracy) { return nil }
        return elevation
    }
    var name = ""
    var note = ""

    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }

    @MainActor func waypoint(index: Int) -> HikingWaypoint {
        HikingWaypoint(id: "gpx-\(index)", coordinate: coordinate,
                       title: name.isEmpty ? "航点 \(index + 1)" : name, note: note,
                       createdAt: date ?? .distantPast, photoURL: nil, symbol: "mappin")
    }
}

nonisolated struct HikingGPXSegment: Sendable {
    var name = ""
    var note = ""
    var points: [HikingGPXPoint] = []
    // An export-only horizontal gap can still have valid altitude measurements.
    var continuesElevation = false
    var startsAfterGap = false
}

nonisolated struct HikingGPXDocument: Sendable {
    var tracks: [HikingGPXSegment] = []
    var routes: [HikingGPXSegment] = []
    var markers: [HikingGPXPoint] = []
    var warnings = 0
    var processed = false
    static let privateLimit = 64 * 1024 * 1024

    enum SourceError: LocalizedError {
        case fileTooLarge, invalid, noTrack, tooManyPoints, privateSize, privatePoints, noData, unavailable
        case timeOrder, continuationCapacity, markerSize
        var errorDescription: String? {
            switch self {
            case .fileTooLarge: "公开发布限 50 MiB。可在本机 GPX 文件中打开原件。"
            case .invalid: "GPX 格式或坐标无效，请使用 UTF-8 编码的 GPX 1.0 或 1.1。"
            case .noTrack: "GPX 内没有至少包含两个坐标的连续轨迹段。"
            case .tooManyPoints: "公开发布最多 500,000 个轨迹点。"
            case .privateSize: "个人 GPX 文件大小上限为 64 MiB。"
            case .privatePoints: "个人 GPX 文件最多支持 500,000 个定位点和 10,000 个航点。"
            case .noData: "没有可导出的轨迹点或航点。"
            case .timeOrder: "同一轨迹段的时间出现倒序，请修正后续录，或仅设为参考路线。"
            case .continuationCapacity: "续录文件需少于 500,000 点、4,096 段，最多 1,000 个航点。可改为仅设为参考路线。"
            case .markerSize: "续录的航点名称最多 160 字，说明最多 4,000 字，请精简后重试。"
            case .unavailable: "活动或文件暂时无法访问，请检查账号或结束当前活动。"
            }
        }
    }

    static func readBytes(_ url: URL, limit: Int = privateLimit) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let error = limit == privateLimit ? SourceError.privateSize : .fileTooLarge
        if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > limit { throw error }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var bytes = Data()
        while let block = try file.read(upToCount: 256 * 1024), !block.isEmpty {
            try Task.checkCancellation()
            guard bytes.count + block.count <= limit else { throw error }
            bytes.append(block)
        }
        return bytes
    }

    static func parse(_ text: String) throws -> Self {
        guard !text.localizedCaseInsensitiveContains("<!DOCTYPE"), !text.localizedCaseInsensitiveContains("<!ENTITY"),
              !text.utf8.contains(0) else { throw SourceError.invalid }
        let parser = XMLParser(data: Data(text.utf8))
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = true
        let delegate = Reader()
        parser.delegate = delegate
        let success = parser.parse()
        try Task.checkCancellation()
        if let failure = delegate.failure { throw failure }
        guard success, delegate.validRoot else { throw SourceError.invalid }
        let result = delegate.result
        guard !result.markers.isEmpty || !result.tracks.isEmpty || !result.routes.isEmpty else { throw SourceError.noTrack }
        return result
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var failure: SourceError?
        var validRoot = false
        var result = HikingGPXDocument()
        private var stack: [String] = []
        private var namespace = ""
        private var value = ""
        private var segment = HikingGPXSegment()
        private var sample: HikingGPXPoint?
        private var sampleDepth = 0
        private var count = 0
        private let fractional: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter
        }()
        private let seconds = ISO8601DateFormatter()

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            if Task.isCancelled { parser.abortParsing(); return }
            if stack.isEmpty {
                namespace = namespaceURI ?? ""
                validRoot = element == "gpx" && ["", "http://www.topografix.com/GPX/1/0",
                                                   "http://www.topografix.com/GPX/1/1"].contains(namespace)
            }
            guard validRoot, stack.count < 64 else { failure = .invalid; parser.abortParsing(); return }
            stack.append((namespaceURI ?? "") == namespace ? element : "")
            value = ""
            if stack == ["gpx","trk","trkseg"] {
                segment.continuesElevation = false
                segment.startsAfterGap = false
            }
            if stack == ["gpx","trk"] || stack == ["gpx","rte"] { segment = HikingGPXSegment() }
            guard stack == ["gpx","trk","trkseg","trkpt"] || stack == ["gpx","rte","rtept"] ||
                    stack == ["gpx","wpt"] else { return }
            if element != "wpt" { count += 1 }
            guard count <= 500_000, element != "wpt" || result.markers.count < 10_000 else {
                failure = .privatePoints
                parser.abortParsing()
                return
            }
            guard let lat = attributes["lat"].flatMap(Double.init), (-90...90).contains(lat),
                  let lon = attributes["lon"].flatMap(Double.init), (-180...180).contains(lon) else {
                failure = .invalid
                parser.abortParsing()
                return
            }
            sample = HikingGPXPoint(lat: lat, lon: lon)
            sampleDepth = stack.count
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { value.append(string) }
        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { value.append(String(decoding: CDATABlock, as: UTF8.self)) }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            defer { _ = stack.popLast(); value = "" }
            let field = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if stack == ["gpx","trk","trkseg","extensions",""],
               namespaceURI == "https://hiking.local/gpx/1", field == "true" {
                if element == "continuesElevation" { segment.continuesElevation = true }
                if element == "signalGap" { segment.startsAfterGap = true }
            } else if let point = sample, stack.count == sampleDepth {
                if element == "wpt" { result.markers.append(point) }
                else { segment.points.append(point) }
                sample = nil
            } else if sample != nil {
                if stack.count == sampleDepth + 2, stack[sampleDepth] == "extensions",
                   namespaceURI == "https://hiking.local/gpx/1",
                   element == "horizontalAccuracy" || element == "verticalAccuracy" {
                    guard let meters = Double(field), meters.isFinite, meters >= 0 else {
                        result.warnings += 1
                        return
                    }
                    if element == "horizontalAccuracy" { sample?.horizontalAccuracy = meters }
                    else { sample?.verticalAccuracy = meters }
                    return
                }
                let extensionSpeed = stack.dropFirst(sampleDepth).first == "extensions" &&
                    element == "speed" && (namespaceURI == "http://www.garmin.com/xmlschemas/TrackPointExtension/v2" ||
                                             namespaceURI == "https://hiking.local/gpx/1")
                guard extensionSpeed || (stack.count == sampleDepth + 1 && stack.last == element) else { return }
                switch element {
                case "name": sample?.name = field
                case "desc": sample?.note = field
                case "ele", "speed":
                    guard let number = Double(field), number.isFinite, element == "ele" || number >= 0 else {
                        result.warnings += 1
                        return
                    }
                    if element == "ele" { sample?.elevation = number } else { sample?.speed = number }
                case "time":
                    sample?.date = fractional.date(from: field) ?? seconds.date(from: field)
                    if sample?.date == nil { result.warnings += 1 }
                default: break
                }
            } else if stack.count == 3 && ["trk", "rte"].contains(stack[1]) {
                if stack.last == "name" { segment.name = field }
                if stack.last == "desc" { segment.note = field }
                if stack.last == "trkseg", !segment.points.isEmpty {
                    result.tracks.append(segment)
                    segment.points = []
                }
            } else if stack == ["gpx","rte"], !segment.points.isEmpty {
                result.routes.append(segment)
            }
        }
    }
}

extension Array {
    /// Thin display copies only. Preserve segment endpoints and do not bridge gaps.
    nonisolated func mapPreview<Point>() -> [[Point]] where Element == [Point] {
        let count = reduce(0) { $0 + $1.count }
        guard count > 12_000 else { return self }
        let step = (count + 11_999) / 12_000
        return map { line in
            guard line.count > 2, let last = line.last else { return line }
            return stride(from: 0, to: line.count - 1, by: step).map { line[$0] } + [last]
        }
    }
}

extension HikingGPXDocument {
    nonisolated func optimizedRecording() throws -> Self { try processedRecording() }

    /// Preserve sparse authored geometry, point metadata, segment endpoints and waypoints.
    /// Uploaded bytes are kept separately so processing never rewrites the original.
    nonisolated func processedRecording() throws -> Self {
        guard !processed else { return self }
        var copy = self
        copy.tracks = []
        copy.processed = true
        for source in tracks {
            try Task.checkCancellation()
            let points = source.points
            // Two endpoint-only lines and untimed routes do not establish a cadence.
            guard points.count > 2, points.contains(where: { $0.date != nil }) else {
                copy.tracks.append(source)
                continue
            }
            var locations: [CLLocation] = []
            locations.reserveCapacity(points.count)
            for p in points {
                try Task.checkCancellation()
                guard let date = p.date, locations.last.map({ $0.timestamp < date }) ?? true else { break }
                locations.append(CLLocation(coordinate: p.coordinate, altitude: p.elevation ?? 0,
                                            horizontalAccuracy: p.horizontalAccuracy ?? -1,
                                            verticalAccuracy: p.elevation == nil ? -1 : p.verticalAccuracy ?? 0,
                                            course: -1, speed: p.speed ?? -1, timestamp: date))
            }
            guard locations.count == points.count else {
                // Incomplete timestamps cannot support speed or drift inference.
                // Still split any independently observed long interruption.
                var part = source
                part.points = []
                var prior: Date?
                for p in points {
                    if let date = p.date, let prior, date.timeIntervalSince(prior) > 120 {
                        copy.tracks.append(part)
                        part = HikingGPXSegment(name: source.name, note: source.note, startsAfterGap: true)
                    }
                    part.points.append(p)
                    if let date = p.date { prior = date }
                }
                copy.tracks.append(part)
                continue
            }
            var cursor = 0
            var previous: Date?
            for group in try HikingTrackCleanup.segments(locations) where !group.isEmpty {
                var segment = HikingGPXSegment(name: source.name, note: source.note)
                segment.startsAfterGap = previous != nil || source.startsAfterGap
                if let previous, let first = group.first {
                    let gap = first.timestamp.timeIntervalSince(previous)
                    segment.continuesElevation = (30...120).contains(gap)
                } else {
                    segment.continuesElevation = source.continuesElevation
                }
                segment.points.reserveCapacity(group.count)
                for fix in group {
                    while cursor < points.count, points[cursor].date != fix.timestamp { cursor += 1 }
                    guard cursor < points.count else { throw SourceError.invalid }
                    segment.points.append(points[cursor])
                    cursor += 1
                }
                previous = group.last?.timestamp
                copy.tracks.append(segment)
            }
        }
        return copy
    }
}
