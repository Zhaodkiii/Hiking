import XCTest
@testable import HikingApp

nonisolated final class HikingOfflineRouteStoreTests: XCTestCase {
    @MainActor func testIncompleteUpgradeDoesNotReplaceReadyVersionAndOfflineContentHasTwoSegments() async throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let server = try XCTUnwrap(URL(string: "https://hiking.example"))
        let routeID = UUID()
        let first = try installVersion(1, routeID: routeID, server: server, in: workspace, completed: true)
        _ = try installVersion(2, routeID: routeID, server: server, in: workspace, completed: false)

        // A new store represents a cold start. Reading the completed version makes no network calls.
        let store = HikingOfflineRouteStore(workspace: workspace)
        let packages = store.packages(server: server)
        XCTAssertEqual(packages.map(\.route.versionNo), [1])
        let package = try XCTUnwrap(packages.first)
        let content = try await store.open(package)
        XCTAssertEqual(content.route.geometry?.lines.map(\.count), [2, 2])
        XCTAssertEqual(content.route.versionId, first.manifest.versionId.uuidString)
        XCTAssertEqual(content.waypoints.map(\.name), ["岔路"])

        let file = package.file(first.trackID)
        var corrupt = try Data(contentsOf: file)
        corrupt[corrupt.startIndex] ^= 1
        try corrupt.write(to: file)
        do {
            _ = try await store.open(package)
            XCTFail("Changed track must fail the offline check")
        } catch HikingOfflineRouteError.incomplete {
            // A byte mismatch cannot be used as a recording reference.
        }
    }

    @MainActor func testRejectsDuplicatePathAndDifferentRouteVersion() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let server = try XCTUnwrap(URL(string: "https://hiking.example"))
        let first = try installVersion(1, routeID: UUID(), server: server, in: workspace, completed: true)
        let manifest = first.manifest
        let key = try XCTUnwrap(HikingOfflineRouteKey(route: manifest.route))
        XCTAssertNoThrow(try manifest.validate(for: key))

        let duplicate = HikingOfflineManifest(
            schemaVersion: 1, routeId: manifest.routeId, versionId: manifest.versionId, versionNo: 1,
            bbox: manifest.bbox, totalBytes: manifest.totalBytes, route: manifest.route,
            files: [manifest.files[0], .init(fileId: manifest.files[1].id, role: "waypoints",
                                            path: manifest.files[0].path, size: manifest.files[1].size,
                                            sha256: manifest.files[1].sha256, required: true)]
        )
        XCTAssertThrowsError(try duplicate.validate(for: key))
        let different = HikingOfflineManifest(schemaVersion: 1, routeId: manifest.routeId, versionId: UUID(), versionNo: 1,
                                               bbox: manifest.bbox, totalBytes: manifest.totalBytes,
                                               route: manifest.route, files: manifest.files)
        XCTAssertThrowsError(try different.validate(for: key))
    }

    @MainActor func testAlbumIncludesMarkerPhotosOnceAndLargePackagesValidateBothVariants() throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let server = try XCTUnwrap(URL(string: "https://hiking.example"))
        let base = try installVersion(1, routeID: UUID(), server: server, in: workspace, completed: true).manifest
        typealias Point = HikingOfflineWaypoints.Waypoint
        let photos = (0..<1000).map { Point.Photo(fileId: UUID(), thumbnailFileId: UUID(), sortOrder: $0) }
        var route = base.route
        let marker = Point(id: UUID(), name: "山顶", lon: 114, lat: 27, category: "scenic",
                           description: nil, photos: [photos[1]])
        route.waypoints = [marker]
        route.photos = photos
        XCTAssertEqual(route.publicAlbum.map(\.fileId), photos.map(\.fileId))
        var files = base.files
        for photo in photos {
            for thumbnail in [true, false] {
                let id = thumbnail ? photo.thumbnailFileId : photo.fileId
                files.append(.init(fileId: id, role: thumbnail ? "thumbnail" : "photo", path: id.uuidString,
                                   size: thumbnail ? 23000 : 345000, sha256: base.files[0].sha256, required: thumbnail))
            }
        }
        route.photos = photos.filter { $0.id != photos[1].id }
        let manifest = HikingOfflineManifest(schemaVersion: 1, routeId: base.routeId, versionId: base.versionId,
                                              versionNo: 1, bbox: base.bbox, totalBytes: files.reduce(0) { $0 + $1.size },
                                              route: route, files: files)
        try manifest.validate(for: XCTUnwrap(HikingOfflineRouteKey(route: route)))
        try HikingOfflineWaypoints(routeId: base.routeId, versionNo: 1, waypoints: [marker],
                                   photos: route.photos).validate(manifest)
        route.photos?[0] = .init(fileId: UUID(), thumbnailFileId: photos[0].thumbnailFileId)
        XCTAssertThrowsError(try HikingOfflineWaypoints(routeId: base.routeId, versionNo: 1, waypoints: [marker],
                                                       photos: route.photos).validate(manifest))
    }

    @MainActor private func installVersion(
        _ version: Int, routeID: UUID, server: URL, in workspace: URL, completed: Bool
    ) throws -> (manifest: HikingOfflineManifest, trackID: UUID) {
        let versionID = UUID()
        let route = HikingPublishedRoute(id: routeID.uuidString, versionId: versionID.uuidString, versionNo: version,
                                         title: "测试线路", description: nil, difficulty: "moderate", distanceM: 2000,
                                         ascentM: nil, estimatedDurationS: nil, coverage: "complete",
                                         destinationId: nil, destinationName: "目的地", startDistanceM: nil,
                                         routeType: nil, geometry: nil, demo: false, evidence: nil, assignmentOrigin: nil)
        let trackID = UUID()
        let pointsID = UUID()
        let track = Data("""
        {"type":"FeatureCollection","features":[
          {"type":"Feature","geometry":{"type":"LineString","coordinates":[[114,27],[114.01,27.01]]}},
          {"type":"Feature","geometry":{"type":"LineString","coordinates":[[114.1,27.1],[114.11,27.11]]}}
        ]}
        """.utf8)
        let waypoints = Data("""
        {"route_id":"\(routeID)","version_no":\(version),"photos":[],"waypoints":[
          {"id":"\(UUID())","name":"岔路","lon":114.01,"lat":27.01,"category":"junction","photos":[]}
        ]}
        """.utf8)
        let manifest = HikingOfflineManifest(
            schemaVersion: 1, routeId: routeID, versionId: versionID, versionNo: version,
            bbox: [114, 27, 114.11, 27.11], totalBytes: track.count + waypoints.count, route: route,
            files: [
                .init(fileId: trackID, role: "track", path: "track.geojson", size: track.count,
                      sha256: HikingOfflineRouteStore.hash(track), required: true),
                .init(fileId: pointsID, role: "waypoints", path: "waypoints.json", size: waypoints.count,
                      sha256: HikingOfflineRouteStore.hash(waypoints), required: true)
            ]
        )
        let directory = workspace.appendingPathComponent(HikingOfflineRouteStore.hash(Data(server.absoluteString.utf8)))
            .appendingPathComponent(routeID.uuidString)
            .appendingPathComponent(versionID.uuidString + (completed ? "" : ".partial"))
        let files = directory.appendingPathComponent("files")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        try track.write(to: files.appendingPathComponent(trackID.uuidString))
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let encoded = try encoder.encode(manifest)
        try encoded.write(to: directory.appendingPathComponent("manifest.json"))
        if completed {
            try waypoints.write(to: files.appendingPathComponent(pointsID.uuidString))
            try HikingOfflineRouteStore.hash(encoded).write(to: directory.appendingPathComponent("ready"),
                                                             atomically: true, encoding: .utf8)
        }
        return (manifest, trackID)
    }
}
