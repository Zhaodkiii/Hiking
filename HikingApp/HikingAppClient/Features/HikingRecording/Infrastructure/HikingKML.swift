import Foundation
import CoreLocation
import zlib

nonisolated enum HikingImportError: LocalizedError {
    case kml, archive, empty, limit, health, full
    var errorDescription: String? {
        switch self {
        case .kml: L10n.ui("KML 格式或坐标无效。")
        case .archive: L10n.ui("KMZ 损坏、加密或没有可读取的 KML。")
        case .empty: L10n.ui("没有包含至少两个有效坐标的线路。")
        case .limit: L10n.ui("一次最多选 20 条线路，共 50 万个点。请分批导入。")
        case .health: L10n.ui("设备不支持健康数据或无法读取训练路线。请检查健康权限。")
        case .full: L10n.ui("轨迹点数超过 50 万，请拆分文件。")
        }
    }
}

/// Read entries in memory. Archive names are never used as filesystem paths.
nonisolated enum HikingKMZ {
    static func mainDocument(_ data: Data) throws -> Data {
        try read(data, named: nil)
    }

    static func read(_ data: Data, named target: String?) throws -> Data {
        let bad = HikingImportError.archive
        func number(_ offset: Int, _ count: Int = 2) throws -> Int {
            guard offset >= 0, offset + count <= data.count else { throw bad }
            return (0..<count).reduce(0) { $0 | (Int(data[offset + $1]) << ($1 * 8)) }
        }
        guard data.count >= 22 else { throw bad }
        var end = data.count - 22
        while try number(end, 4) != 0x06054b50 || end + 22 + number(end + 20) != data.count {
            end -= 1
            guard end >= max(0, data.count - 65557) else { throw bad }
        }
        let count = try number(end + 10)
        var cursor = try number(end + 16, 4)
        guard count <= 4096, try number(end + 4, 4) == 0,
              try cursor + number(end + 12, 4) == end else { throw bad }
        var selected: Int?
        for _ in 0..<count {
            try Task.checkCancellation()
            guard try number(cursor, 4) == 0x02014b50 else { throw bad }
            let start = cursor + 46
            let stop = try start + number(cursor + 28)
            let next = try stop + number(cursor + 30) + number(cursor + 32)
            guard next <= end else { throw bad }
            let name = String(decoding: data[start..<stop], as: UTF8.self).lowercased()
            if let target {
                if name == target.lowercased() { selected = cursor }
            } else if name.hasSuffix(".kml"), !name.hasPrefix("__macosx/"), selected == nil || name == "doc.kml" {
                selected = cursor
            }
            cursor = next
        }
        guard let c = selected, try number(c + 8) & 1 == 0 else { throw bad }
        let local = try number(c + 42, 4), method = try number(c + 10)
        let size = try number(c + 24, 4), length = try number(c + 20, 4)
        let start = try local + 30 + number(local + 26) + number(local + 28)
        guard try number(local, 4) == 0x04034b50, try number(local + 8) == method,
              size > 0, size <= 64 * 1024 * 1024, length > 0, start + length <= cursor else { throw bad }
        let result: Data
        switch method {
        case 0:
            guard length == size else { throw bad }
            result = data.subdata(in: start..<start+length)
        case 8:
            var output = Data(count: size)
            var stream = z_stream()
            guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw bad }
            defer { inflateEnd(&stream) }
            let status = data.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
                output.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
                    stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress!.advanced(by: start))
                    stream.avail_in = UInt32(length)
                    stream.next_out = buffer.bindMemory(to: UInt8.self).baseAddress!
                    stream.avail_out = UInt32(size)
                    return inflate(&stream, Z_FINISH)
                }
            }
            guard status == Z_STREAM_END, stream.total_out == size, stream.total_in == length else { throw bad }
            result = output
        default: throw bad
        }
        let checksum = result.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32(size)) }
        guard try number(c + 16, 4) == checksum else { throw bad }
        return result
    }
}

nonisolated final class HikingKML: NSObject, XMLParserDelegate {
    private var doc = HikingGPXDocument()
    private var stack = [String]()
    private var value = ""
    private var name = ""
    private var points = [HikingGPXPoint]()
    private var times = [Date?]()
    private var count = 0
    private var failure: Error?
    private let clock = ISO8601DateFormatter()
    private let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func parse(_ bytes: Data) throws -> HikingGPXDocument {
        try HikingKML().decode(bytes)
    }


    #if DEBUG
    var debugMarkers: HikingDebugMarkers?
    #endif

    func decode(_ bytes: Data) throws -> HikingGPXDocument {
        guard let xml = String(data: bytes, encoding: .utf8), !xml.utf8.contains(0),
              !xml.localizedCaseInsensitiveContains("<!DOCTYPE"), !xml.localizedCaseInsensitiveContains("<!ENTITY") else {
            throw HikingImportError.kml
        }
        let parser = XMLParser(data: bytes)
        let reader = self
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        let ok = parser.parse()
        try Task.checkCancellation()
        if let failure = reader.failure { throw failure }
        guard ok else { throw HikingImportError.kml }
        guard !reader.doc.tracks.isEmpty else { throw HikingImportError.empty }
        return reader.doc
    }

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        guard stack.count < 64, !stack.isEmpty || element == "kml", !Task.isCancelled else {
            failure = HikingImportError.kml
            parser.abortParsing()
            return
        }
        #if DEBUG
        debugMarkers?.start(element, attributes: attributes)
        #endif
        stack.append(element)
        value = ""
        if element == "Placemark" { name = "" }
        if ["LineString", "Track", "Point"].contains(element) { points = []; times = [] }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { value += string }
    func parser(_ parser: XMLParser, foundCDATA data: Data) { value += String(decoding: data, as: UTF8.self) }

    private func add(_ tuple: Substring, gx: Bool) throws {
        try Task.checkCancellation()
        count += 1
        guard count <= 500_000 else { throw HikingImportError.full }
        let parts = gx ? tuple.split(whereSeparator: \.isWhitespace) : tuple.split(separator: ",", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), let lon = Double(parts[0]), let lat = Double(parts[1]),
              CLLocationCoordinate2DIsValid(.init(latitude: lat, longitude: lon)) else { throw HikingImportError.kml }
        let elevation = parts.count == 3 ? Double(parts[2]) : nil
        points.append(.init(lat: lat, lon: lon, elevation: elevation?.isFinite == true ? elevation : nil))
    }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        _ = stack.popLast()
        #if DEBUG
        debugMarkers?.end(element, parent: stack.last, value: value, count: doc.markers.count)
        #endif
        defer { value = "" }
        do {
            switch (stack.last, element) {
            case ("Placemark", "name"): name = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
            case ("Track", "when"):
                guard times.count < 500_000 else { throw HikingImportError.full }
                times.append(clock.date(from: value) ?? fractional.date(from: value))
            case ("Track", "coord"): try add(value[...], gx: true)
            case ("LineString", "coordinates"), ("Point", "coordinates"):
                var rest = value[...]
                while let first = rest.firstIndex(where: { !$0.isWhitespace }) {
                    let end = rest[first...].firstIndex(where: \.isWhitespace) ?? rest.endIndex
                    try add(rest[first..<end], gx: false)
                    rest = rest[end...]
                }
            case (_, "LineString"), (_, "Track"):
                if points.count > 1 {
                    if times.count == points.count { for i in points.indices { points[i].date = times[i] } }
                    doc.tracks.append(.init(name: name, points: points))
                }
                points = []
            case (_, "Point"):
                if var marker = points.first { marker.name = name; doc.markers.append(marker) }
                points = []
            default: break
            }
        } catch { failure = error; parser.abortParsing() }
    }
}
