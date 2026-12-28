import Foundation
import MapKit
import SQLite3
import ImageIO

/// Standard raster MBTiles in WGS84/Web Mercator (default TMS, explicit XYZ supported).
nonisolated struct HikingRasterTiles: Equatable, Sendable {
    let url: URL
    let size: Int64
    let minZoom: Int
    let maxZoom: Int
    let tileSize: Int
    let version: UUID
    enum Scheme: String, Sendable { case tms, xyz }
    let scheme: Scheme

    enum Failure: LocalizedError {
        case invalid, insufficientSpace
        var errorDescription: String? {
            switch self {
            case .invalid: L10n.ui("请选择有效的 TMS 或 XYZ 栅格 MBTiles 文件（PNG、JPEG）。")
            case .insufficientSpace: L10n.ui("本机空间不足，无法保存这份离线底图。")
            }
        }
    }

    static func inspect(_ url: URL) throws -> Self {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0 else { throw Failure.invalid }
        let reader = try RasterReader(url)
        var scheme = Scheme.tms
        let table = try reader.statement("SELECT 1 FROM sqlite_master WHERE lower(name)='metadata'")
        defer { sqlite3_finalize(table) }
        let tableResult = sqlite3_step(table)
        guard tableResult == SQLITE_ROW || tableResult == SQLITE_DONE else { throw Failure.invalid }
        if tableResult == SQLITE_ROW {
            let metadata = try reader.statement("SELECT DISTINCT lower(trim(value)) FROM metadata WHERE lower(name)='scheme'")
            defer { sqlite3_finalize(metadata) }
            let status = sqlite3_step(metadata)
            if status == SQLITE_ROW {
                guard let text = sqlite3_column_text(metadata, 0),
                      let declared = Scheme(rawValue: String(cString: text)),
                      sqlite3_step(metadata) == SQLITE_DONE else { throw Failure.invalid }
                scheme = declared
            } else if status != SQLITE_DONE { throw Failure.invalid }
        }
        let stmt = try reader.statement("SELECT min(zoom_level), max(zoom_level) FROM tiles")
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { throw Failure.invalid }
        let low = Int(sqlite3_column_int(stmt, 0))
        let high = Int(sqlite3_column_int(stmt, 1))
        guard (0...22).contains(low), (low...22).contains(high) else { throw Failure.invalid }
        let check = try reader.statement("SELECT tile_data FROM tiles LIMIT 1")
        defer { sqlite3_finalize(check) }
        guard let bytes = reader.bytes(check),
              let image = CGImageSourceCreateWithData(bytes as CFData, nil),
              let type = CGImageSourceGetType(image) as String?, ["public.png", "public.jpeg"].contains(type),
              let props = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let side = props[kCGImagePropertyPixelWidth] as? Int, [256, 512].contains(side),
              props[kCGImagePropertyPixelHeight] as? Int == side else { throw Failure.invalid }
        return Self(url: url, size: Int64(size), minZoom: low, maxZoom: high, tileSize: side, version: UUID(), scheme: scheme)
    }

    @concurrent static func install(from url: URL, destination: URL) async throws -> Self {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let folder = destination.deletingLastPathComponent()
        let source = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard source.isRegularFile == true, source.isSymbolicLink != true, let size = source.fileSize else {
            throw Failure.invalid
        }
        if let capacity = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, capacity < HikingOfflinePolicy.reserve || capacity - HikingOfflinePolicy.reserve < Int64(size) { throw Failure.insufficientSpace }
        let staging = folder.appendingPathComponent(UUID().uuidString + ".partial")
        let manager = FileManager.default
        defer { try? manager.removeItem(at: staging) }
        try manager.copyItem(at: url, to: staging)
        let candidate = try inspect(staging)
        guard candidate.size == size else { throw Failure.invalid }
        try Task.checkCancellation()
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: staging)
        } else {
            try manager.moveItem(at: staging, to: destination)
        }
        return Self(url: destination, size: candidate.size, minZoom: candidate.minZoom,
                    maxZoom: candidate.maxZoom, tileSize: candidate.tileSize, version: candidate.version, scheme: candidate.scheme)
    }
}

private nonisolated final class RasterReader: @unchecked Sendable {
    // SQLite serializes concurrent reads on this immutable connection. Statements are per call.
    private let database: OpaquePointer
    private let scheme: HikingRasterTiles.Scheme

    init(_ url: URL, scheme: HikingRasterTiles.Scheme = .tms) throws {
        self.scheme = scheme
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let handle else {
            sqlite3_close(handle)
            throw HikingRasterTiles.Failure.invalid
        }
        database = handle
        sqlite3_exec(handle, "PRAGMA trusted_schema=OFF", nil, nil, nil)
        sqlite3_limit(handle, SQLITE_LIMIT_LENGTH, 8 * 1024 * 1024)
    }

    deinit { sqlite3_close(database) }

    func statement(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw HikingRasterTiles.Failure.invalid
        }
        return stmt
    }

    func bytes(_ stmt: OpaquePointer) -> Data? {
        guard sqlite3_step(stmt) == SQLITE_ROW, let pointer = sqlite3_column_blob(stmt, 0) else { return nil }
        return Data(bytes: pointer, count: Int(sqlite3_column_bytes(stmt, 0)))
    }

    func tile(_ path: MKTileOverlayPath) -> Data? {
        guard (0...22).contains(path.z),
              (0..<(1 << path.z)).contains(path.x), (0..<(1 << path.z)).contains(path.y),
              let stmt = try? statement("SELECT tile_data FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row=? LIMIT 1")
        else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(path.z))
        sqlite3_bind_int64(stmt, 2, Int64(path.x))
        sqlite3_bind_int64(stmt, 3, Int64(scheme == .xyz ? path.y : (1 << path.z) - 1 - path.y))
        return bytes(stmt)
    }
}

nonisolated final class HikingRasterOverlay: MKTileOverlay {
    private let reader: RasterReader
    init(tiles: HikingRasterTiles) throws {
        reader = try RasterReader(tiles.url, scheme: tiles.scheme)
        super.init(urlTemplate: nil)
        minimumZ = tiles.minZoom
        maximumZ = tiles.maxZoom
        tileSize = CGSize(width: tiles.tileSize, height: tiles.tileSize)
        canReplaceMapContent = true
    }

    override func loadTile(at path: MKTileOverlayPath, result: @escaping @Sendable (Data?, (any Error)?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [reader] in
            result(reader.tile(path), nil)
        }
    }
}

extension HikingRasterTiles {
    enum Coverage: String {
        case full = "线路中心线各级瓦片齐全"
        case partial = "仅覆盖部分路段或层级"
        case missing = "未覆盖这条线路"
        case unknown = "覆盖范围未知"
    }

    /// Trace each independent Mercator segment through the tile grid. Stop instead of inferring
    /// full coverage from a handful of samples or from the rectangular extent of the database.
    @concurrent func coverage(of lines: [[CLLocationCoordinate2D]]) async -> Coverage {
        guard let reader = try? RasterReader(url, scheme: scheme) else { return .unknown }
        var hits = 0
        var inspected = 0
        for z in minZoom...maxZoom {
            let n = 1 << z
            let scale = Double(n) / MKMapSize.world.width
            var visited = Set<Int64>()
            for line in lines where line.count > 1 {
                var previous: MKMapPoint?
                for point in line {
                    guard CLLocationCoordinate2DIsValid(point), abs(point.latitude) <= 85.05112878,
                          !Task.isCancelled else { return .unknown }
                    let world = MKMapPoint(point)
                    let b = MKMapPoint(x: world.x * scale, y: world.y * scale)
                    defer { previous = b }
                    guard let a = previous else { continue }
                    var x = Int(floor(a.x)), y = Int(floor(a.y))
                    var bx = b.x
                    if bx - a.x > Double(n) / 2 { bx -= Double(n) }
                    if bx - a.x < -Double(n) / 2 { bx += Double(n) }
                    let dx = bx - a.x, dy = b.y - a.y
                    let endX = Int(floor(bx)), endY = Int(floor(b.y))
                    let sx = dx > 0 ? 1 : -1, sy = dy > 0 ? 1 : -1
                    while true {
                        guard (0..<n).contains(y), !Task.isCancelled else { return .unknown }
                        let column = (x % n + n) % n
                        let key = Int64(y) * Int64(n) + Int64(column)
                        if visited.insert(key).inserted {
                            guard inspected < 2048 else { return .unknown }
                            inspected += 1
                            let path = MKTileOverlayPath(x: column, y: y, z: z, contentScaleFactor: 1)
                            if let bytes = reader.tile(path),
                               let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                               let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                               props[kCGImagePropertyPixelWidth] as? Int == tileSize,
                               props[kCGImagePropertyPixelHeight] as? Int == tileSize,
                               CGImageSourceCreateImageAtIndex(source, 0, nil) != nil {
                                hits += 1
                            }
                            if hits > 0 && hits < inspected { return .partial }
                        }
                        if x == endX && y == endY { break }
                        let tx = x == endX ? Double.infinity : (Double(x + (sx > 0 ? 1 : 0)) - a.x) / dx
                        let ty = y == endY ? Double.infinity : (Double(y + (sy > 0 ? 1 : 0)) - a.y) / dy
                        if tx <= ty { x += sx }
                        if ty <= tx { y += sy }
                    }
                }
            }
        }
        guard inspected > 0 else { return .unknown }
        return hits == inspected ? .full : .missing
    }
}
