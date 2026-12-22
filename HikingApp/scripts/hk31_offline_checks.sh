#!/bin/sh
# macOS checks against the current Swift implementation. No running device, network or live data needed.
set -eu
cd "$(dirname "$0")/../HikingAppClient"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
# The archive parser does not use the iOS recording stack. Compile that section unchanged.
sed '/^nonisolated final class HikingKML:/,$d' Features/HikingRecording/Infrastructure/HikingKML.swift > "$work/Archive.swift"
printf '\nnonisolated enum HikingGPXDocument {\n' >> "$work/Archive.swift"
grep 'static let privateLimit =' Features/HikingRecording/Infrastructure/HikingGPXDocument.swift >> "$work/Archive.swift"
printf '}\n' >> "$work/Archive.swift"
cat > "$work/Check.swift" <<'SWIFT'
import Foundation

nonisolated enum HikingOfflineRouteError: Error { case range, space(Int64), locked }

@main struct Checks {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let document = root.appendingPathComponent("sample.kmz")
        let data = Data(base64Encoded: "UEsDBBQAAAAIABY+j10/kNmANQAAAEwAAAAHAAAAZG9jLmttbLPJzs2xs/HJzEsNLinKzEu3s0nOzy9KycxLLEkttjM0NNExMlcAUxY2+shSNvrImvRBxgAAUEsBAhQDFAAAAAgAFj6PXT+Q2YA1AAAATAAAAAcAAAAAAAAAAAAAAIABAAAAAGRvYy5rbWxQSwUGAAAAAAEAAQA1AAAAWgAAAAAA")!
        try data.write(to: document)
        let central = data.range(of: Data([80,75,1,2]))!.lowerBound
        var oversized = data
        oversized.replaceSubrange((central + 24)..<(central + 28), with: [1,0,0,4])
        precondition((try? HikingKMZ.mainDocument(oversized)) == nil)
        let cancelled = Task {
            while !Task.isCancelled { await Task.yield() }
            return try HikingKMZ.mainDocument(data)
        }
        cancelled.cancel()
        do { _ = try await cancelled.value; fatalError("cancelled read succeeded") } catch is CancellationError {}
        let original = try Data(contentsOf: document)
        precondition(original == data)
        let payload = try HikingKMZ.mainDocument(original)
        precondition(payload.count == 76)
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        precondition(files == ["sample.kmz"])
        print("T050 PASS · over limit, cancel, reopen, source unchanged, no extraction")
        try HikingOfflinePolicy.requireSpace(available: 2_000_000_000, peak: 500_000_000, pending: 500_000_000)
        for available: Int64 in [1_999_999_999, 999_999_999, 299_999_999] {
            do {
                try HikingOfflinePolicy.requireSpace(available: available, peak: 500_000_000, pending: 500_000_000)
                fatalError("admitted over budget")
            } catch HikingOfflineRouteError.space(let deficit) {
                precondition(deficit == 2_000_000_000 - available)
            }
        }
        do { try HikingOfflinePolicy.requireSpace(available: nil, peak: 50); fatalError("unknown capacity") }
        catch HikingOfflineRouteError.locked {}
        print("T074 PASS · reservation arithmetic at 2 GB, 1 GB and 300 MB; unknown capacity rejected")
        let link = root.appendingPathComponent("alias")
        try FileManager.default.linkItem(at: document, to: link)
        let foreign = root.appendingPathComponent("foreign")
        try FileManager.default.createSymbolicLink(at: foreign, withDestinationURL: root)
        precondition(HikingOfflinePolicy.bytes(in: root) == data.count)
        precondition(!HikingOfflinePolicy.owned(foreign.appendingPathComponent("alias"), by: root))
        precondition(!HikingOfflinePolicy.owned(foreign.appendingPathComponent("alias"), by: foreign))
        try FileManager.default.removeItem(at: link)
        precondition(HikingOfflinePolicy.bytes(in: root) == data.count)
        print("T078/T081 PASS · aliased directory rejected, hard links counted once")
    }
}
SWIFT
xcrun swiftc -swift-version 6 "$work/Archive.swift" "$work/Check.swift" \
    Features/HikingRoutes/Infrastructure/HikingOfflinePolicy.swift -o "$work/check"
"$work/check"
cat > "$work/Maps.swift" <<'SWIFT'
import AppKit
import Foundation
import SQLite3
import MapKit

nonisolated enum HikingOfflineRouteError: Error { case range, space(Int64), locked }

@main struct Maps {
    static func tile(_ overlay: HikingRasterOverlay, x: Int, y: Int, z: Int) async -> Data? {
        await withCheckedContinuation { continuation in
            overlay.loadTile(at: .init(x: x, y: y, z: z, contentScaleFactor: 1)) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }

    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let a = CLLocationCoordinate2D(latitude: 82, longitude: -150)
        let b = CLLocationCoordinate2D(latitude: -82, longitude: 150)
        let gap = CLLocationCoordinate2D(latitude: 82, longitude: -50)
        var last: UUID?
        for scheme in ["tms", "xyz", "tms"] {
            let source = root.appendingPathComponent(UUID().uuidString)
            var database: OpaquePointer?
            precondition(sqlite3_open(source.path, &database) == SQLITE_OK)
            let schema = """
            CREATE TABLE tiles(zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB);
            CREATE TABLE metadata(name TEXT, value TEXT);
            INSERT INTO metadata VALUES ('scheme','\(scheme)');
            """
            precondition(sqlite3_exec(database, schema, nil, nil, nil) == SQLITE_OK)
            var samples = [(x: Int, y: Int, z: Int, data: Data)]()
            for zoom in 1...3 {
                let max = (1 << zoom) - 1
                for position in [0, max] {
                    let row = scheme == "tms" ? max - position : position
                    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 256, pixelsHigh: 256, bitsPerSample: 8,
                        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                    let offset = image.bytesPerRow * position + 4 * zoom
                    let pixels = image.bitmapData!
                    pixels[offset] = scheme == "xyz" ? 255 : 0
                    pixels[offset + 1] = scheme == "xyz" ? 0 : 255
                    pixels[offset + 3] = 255
                    let payload = image.representation(using: .png, properties: [:])!
                    samples.append((position, position, zoom, payload))
                    let hex = payload.map { String(format:"%02x", $0) }.joined()
                    let sql = "INSERT INTO tiles VALUES (\(zoom),\(position),\(row),x'\(hex)');"
                    precondition(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
                }
            }
            sqlite3_close(database)
            precondition(Set(samples.map { $0.data }).count == 6)
            let map = try HikingRasterTiles.inspect(source)
            precondition(map.scheme.rawValue == scheme && map.version != last)
            last = map.version
            let overlay = try HikingRasterOverlay(tiles: map)
            for row in samples {
                let bytes = await tile(overlay, x: row.x, y: row.y, z: row.z)
                precondition(bytes == row.data)
                let absent = await tile(overlay, x: row.x, y: (1 << row.z) - 1 - row.y, z: row.z)
                precondition(absent == nil)
            }
            let full = await map.coverage(of: [[a, a], [b, b]])
            let partial = await map.coverage(of: [[a, gap]])
            let unknown = await map.coverage(of: [])
            precondition(full == .full && partial == .partial && unknown == .unknown)
            print("T051 PASS", scheme, "two regions, three zoom levels, distinct tiles, gaps, unknown")
        }
    }
}
SWIFT
xcrun swiftc -swift-version 6 "$work/Maps.swift" \
    Features/HikingRoutes/Infrastructure/HikingOfflinePolicy.swift \
    Features/HikingRoutes/Infrastructure/HikingRasterTiles.swift -o "$work/maps"
"$work/maps"
