import Foundation
import MapKit
import SQLite3
import ImageIO

/// Standard raster MBTiles in WGS84/Web Mercator (TMS row order).
nonisolated struct HikingRasterTiles: Equatable, Sendable {
    let url: URL
    let size: Int64
    let minZoom: Int
    let maxZoom: Int
    let tileSize: Int
    let version: UUID

    enum Failure: LocalizedError {
        case invalid, insufficientSpace
        var errorDescription: String? {
            switch self {
            case .invalid: "请选择有效的 TMS 栅格 MBTiles 文件（PNG、JPEG）。"
            case .insufficientSpace: "本机空间不足，无法保存这份离线底图。"
            }
        }
    }

    static func inspect(_ url: URL) throws -> Self {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0 else { throw Failure.invalid }
        let reader = try RasterReader(url)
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
        return Self(url: url, size: Int64(size), minZoom: low, maxZoom: high, tileSize: side, version: UUID())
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
            .volumeAvailableCapacityForImportantUsage, capacity < Int64(size) { throw Failure.insufficientSpace }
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
                    maxZoom: candidate.maxZoom, tileSize: candidate.tileSize, version: candidate.version)
    }
}

private nonisolated final class RasterReader: @unchecked Sendable {
    // SQLite serializes concurrent reads on this immutable connection. Statements are per call.
    private let database: OpaquePointer

    init(_ url: URL) throws {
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
              let stmt = try? statement("SELECT tile_data FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row=? LIMIT 1")
        else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(path.z))
        sqlite3_bind_int64(stmt, 2, Int64(path.x))
        sqlite3_bind_int64(stmt, 3, Int64((1 << path.z) - 1 - path.y))
        return bytes(stmt)
    }
}

nonisolated final class HikingRasterOverlay: MKTileOverlay {
    private let reader: RasterReader
    init(tiles: HikingRasterTiles) throws {
        reader = try RasterReader(tiles.url)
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
