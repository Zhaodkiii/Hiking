#!/bin/sh
# Local integration tests with actual package store and filesystem. All transfers stay in this process.
set -eu
cd "$(dirname "$0")/../HikingAppClient"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
routes=Features/HikingRoutes
sed -n '1,/^struct HikingRegion:/{ /^struct HikingRegion:/!p; }; /^struct HikingPublishedRoute:/,/^struct HikingPage</{ /^struct HikingPage</!p; }' \
  "$routes/Domain/HikingDestination.swift" > "$work/Domain.swift"
sed 's/URLSession/FixtureTransfer/g' "$routes/Infrastructure/HikingOfflineRouteStore.swift" > "$work/Store.swift"
cat > "$work/Harness.swift" <<'SWIFT'
import CoreLocation
import Foundation
import CryptoKit
import SQLite3
import AppKit

struct HikingPlaceMatch: Codable {}
enum HikingReferencePath {
    static func isUsable(_ lines: [[CLLocationCoordinate2D]]) -> Bool { lines.contains { $0.count >= 2 } }
}
@MainActor final class HikingRecordingSession { var publishedReference: HikingPublishedRoute? }
enum HikingOSSFileError: Error { case corruptFile, ossStatus(Int) }
@MainActor enum HikingOSSFiles {
    static func makeTransferSession() -> FixtureTransfer { fatalError("unexpected default session") }
    static func signedRequest(_ url: URL, method: String) throws -> URLRequest {
        guard url.host == "fixture.invalid", method == "GET" else { throw HikingOfflineRouteError.response }
        return URLRequest(url: url)
    }
    static func check(_ response: URLResponse) throws { fatalError("unexpected manifest request") }
SWIFT
sed -n '/^    nonisolated static func verify(/,/^    nonisolated private final class NoRedirects:/{ /NoRedirects:/!p; }' \
  Features/HikingRecording/Infrastructure/HikingOSSFiles.swift >> "$work/Harness.swift"
cat >> "$work/Harness.swift" <<'SWIFT'
}
@MainActor final class FixtureTransfer {
    var expected = [UUID:Data]()
    var requests = [UUID]()
    func download(for request: URLRequest) async throws -> (URL, URLResponse) {
        let url = request.url!
        let id = UUID(uuidString: url.lastPathComponent)!
        requests.append(id)
        guard let data = expected[id] else { throw HikingOfflineRouteError.response }
        let tmp = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: tmp)
        return (tmp, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
@MainActor final class DestinationAPI {
    let baseURL = URL(string:"https://fixture.invalid")!
    let transport = FixtureTransfer()
    var signatures = [UUID]()
    func offlineManifest(routeID: String, version: Int) async throws -> HikingOfflineManifestLink {
        fatalError("unexpected manifest request")
    }
    func offlineFileLinks(versionID: String, fileIDs: [UUID]) async throws -> [HikingOfflineFileLink] {
        signatures.append(contentsOf: fileIDs)
        return try fileIDs.map { id in
            guard let bytes = transport.expected[id] else { throw HikingOfflineRouteError.response }
            return .init(fileId: id, url: baseURL.appendingPathComponent(id.uuidString), expiresAt: "",
                         size: bytes.count, sha256: HikingOfflineRouteStore.hash(bytes))
        }
    }
}
@main struct Checks {
    @MainActor static func main() async throws {
        let manager = FileManager.default
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at:root) }
        let api = DestinationAPI()
        let store = HikingOfflineRouteStore(workspace: root, transfer: api.transport)
        let server = api.baseURL
        let routeID = UUID()
        let thumbnail = Data(base64Encoded:"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jAWQAAAAASUVORK5CYII=")!
        func install(_ version: Int, missingThumb: Bool) throws -> (HikingDownloadedRoute, HikingOfflineManifest, UUID, Data) {
            let versionID = UUID(), thumbID = UUID(), originalID = UUID()
            let track = Data(#"{"type":"LineString","coordinates":[[114,27],[114.001,27.02]]}"#.utf8)
            let points = Data("""
            {"route_id":"\(routeID)","version_no":\(version),"waypoints":[],"photos":[{"file_id":"\(originalID)","thumbnail_file_id":"\(thumbID)"}]}
            """.utf8)
            let route = HikingPublishedRoute(id:routeID.uuidString, versionId:versionID.uuidString, versionNo:version,
                title:"Test", description:nil, difficulty:"easy",distanceM:100,ascentM:nil,estimatedDurationS:nil,
                coverage:"complete",destinationId:nil,destinationName:nil,startDistanceM:nil,routeType:nil,
                geometry:nil,demo:false,evidence:nil,assignmentOrigin:nil)
            let dir = root.appendingPathComponent(HikingRouteAccess.namespace(server))
                .appendingPathComponent(routeID.uuidString).appendingPathComponent(versionID.uuidString)
            let folder = dir.appendingPathComponent("files")
            try manager.createDirectory(at:folder,withIntermediateDirectories:true)
            var files = [HikingOfflineManifest.File]()
            for (id, role, payload) in [(UUID(),"track",track),(UUID(),"waypoints",points),
                                      (thumbID,"thumbnail",thumbnail),(originalID,"photo",thumbnail)] {
                files.append(.init(fileId:id,role:role,path:id.uuidString,size:payload.count,
                                    sha256:HikingOfflineRouteStore.hash(payload),required:role != "photo"))
                if role != "photo", !missingThumb || role != "thumbnail" {
                    try payload.write(to:folder.appendingPathComponent(id.uuidString))
                }
            }
            let manifest = HikingOfflineManifest(schemaVersion:1,routeId:routeID,versionId:versionID,versionNo:version,
                bbox:[114,27,114.001,27.02],totalBytes:files.reduce(0){ $0 + $1.size },route:route,files:files)
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            let bytes = try encoder.encode(manifest)
            try bytes.write(to:dir.appendingPathComponent("manifest.json"))
            try HikingOfflineRouteStore.hash(bytes).write(to:dir.appendingPathComponent("ready"), atomically:true,encoding:.utf8)
            return (store.downloaded(route,server:server)!,manifest,thumbID,bytes)
        }
        let (working,_,_,_) = try install(2,missingThumb:false)
        let (damaged,manifest,thumbID,raw) = try install(3,missingThumb:true)
        let content = try await store.open(working)
        precondition(content.photos.count == 1 && content.route.geometry?.lines.count == 1)
        do { _ = try await store.open(damaged); fatalError("accepted missing thumbnail") }
        catch HikingOfflineRouteError.incomplete {}
        precondition(store.damaged.contains(damaged.id))
        let estimate = try await store.estimate(manifest,bytes:raw,key:damaged.id,server:server)
        precondition(estimate.missingCount == 1 && estimate.bytesToTransfer == thumbnail.count)
        api.transport.expected = [thumbID: thumbnail]
        try await store.download(estimate,api:api)
        precondition(api.signatures == [thumbID] && api.transport.requests == [thumbID])
        let restored = store.downloaded(manifest.route,server:server)!
        let repaired = try await store.open(restored)
        precondition(repaired.photos.first?.thumbnailFileId == thumbID && !store.damaged.contains(restored.id))
        print("T053 PASS · optional display absent: opened; thumbnail absent: rejected; exactly one signature and one download; reopened")
        let recording = HikingRecordingSession()
        recording.publishedReference = working.route
        store.recording = recording
        let map = working.directory.appendingPathComponent("basemap.mbtiles")
        let otherMap = restored.directory.appendingPathComponent("basemap.mbtiles")
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 256, pixelsHigh: 256,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = image.representation(using:.png, properties:[:])!
        let hex = png.map { String(format:"%02x", $0) }.joined()
        var db: OpaquePointer?
        precondition(sqlite3_open(map.path, &db) == SQLITE_OK)
        let sql = """
        CREATE TABLE tiles(zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB);
        INSERT INTO tiles VALUES (0,0,0,x'\(hex)');
        """
        precondition(sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK)
        sqlite3_close(db)
        let mapBytes = try Data(contentsOf:map)
        try manager.linkItem(at:map,to:otherMap)
        let record = root.appendingPathComponent("user.gpx")
        try Data([1,2,3]).write(to:record)
        do { try store.remove(working); fatalError("deleted active package") }
        catch HikingOfflineRouteError.inUse {}
        do { try store.remove(restored); fatalError("deleted attached map") }
        catch HikingOfflineRouteError.hasBaseMap {}
        // Follow the explicit remove-map action in HikingOfflineBaseMap.
        try manager.removeItem(at:otherMap)
        try store.remove(restored)
        let retained = try Data(contentsOf:map)
        let remainingMap = try HikingRasterTiles.inspect(map)
        let result = await remainingMap.coverage(of: content.route.geometry!.lines)
        precondition(result == .full)
        let activity = try Data(contentsOf:record)
        precondition(retained == mapBytes && activity == Data([1,2,3]))
        precondition(store.packages(server:server).map(\.id) == [working.id])
        _ = try await store.open(working)
        precondition(api.signatures == [thumbID] && api.transport.requests == [thumbID])
        print("T057 PASS · active and attached packages protected, explicit detach then remove inactive package only, shared map and original untouched")
    }
}
SWIFT
xcrun swiftc -swift-version 6 -default-isolation MainActor -D DEBUG \
  "$work/Domain.swift" "$work/Store.swift" "$work/Harness.swift" \
  "$routes/Domain/HikingOfflineRoute.swift" "$routes/Infrastructure/HikingOfflinePolicy.swift" \
  "$routes/Infrastructure/HikingRasterTiles.swift" Features/DestinationManagement/Infrastructure/HikingRouteGeoJSON.swift Core/Cache/HikingCache.swift -o "$work/check"
"$work/check"
grep -F '离线包不含高清图片，查看大图可能需要联网。' "$routes/Presentation/HikingOfflineRouteView.swift" >/dev/null
