import XCTest
@testable import HikingApp

nonisolated final class HikingOfflineRouteStoreTests: XCTestCase {
    @MainActor func testOwnerPreviewRequiresExactSignedThumbnailAndNeverAcceptsAnOriginal() throws {
        let id = UUID()
        let url = "https://route.oss-cn-hangzhou.aliyuncs.com/photo.jpg?"
        let transform = "x-oss-process=image/auto-orient,1/resize,l_450/quality,Q_78/format,jpg"
        let signed = "Signature=test&" + transform
        var photo = HikingRoutePublicationPreview.Photo(id: id, waypointId: nil, thumbnailUrl: URL(string: url + signed))
        XCTAssertTrue(HikingPreviewThumbnails.isOwnerThumbnail(photo))
        photo.thumbnailSize = 123
        XCTAssertFalse(HikingPreviewThumbnails.isOwnerThumbnail(photo))
        photo.thumbnailSize = nil
        for query in ["Signature=test", transform, signed + "&" + transform,
                      signed.replacingOccurrences(of: "l_450", with: "l_2000")] {
            photo.thumbnailUrl = try XCTUnwrap(URL(string: url + query))
            XCTAssertFalse(HikingPreviewThumbnails.isOwnerThumbnail(photo))
        }
        photo.thumbnailUrl = try XCTUnwrap(URL(string: "https://example.org/photo.jpg?" + signed))
        XCTAssertFalse(HikingPreviewThumbnails.isOwnerThumbnail(photo))
    }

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

    @MainActor func testReusesOnlyMatchingRenditionAndRejectsRevokedPackage() async throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let server = URL(string: "https://hk31.invalid")!
        let first = try installVersion(1, routeID: UUID(), server: server, in: workspace, completed: true)
        let store = HikingOfflineRouteStore(workspace: workspace)
        let route = first.manifest.route
        let package = try XCTUnwrap(store.downloaded(route, server: server))
        let id = UUID(), data = Data([1,2,3])
        let digest = HikingOfflineRouteStore.hash(data)
        try data.write(to: package.file(id))
        let hit = try await store.publicBytes(route: route, server: server, id: id, size: data.count, digest: digest)
        XCTAssertEqual(hit, data)
        let miss = try await store.publicBytes(route: route, server: server, id: id, size: data.count,
                                               digest: HikingOfflineRouteStore.hash(Data([3,2,1])))
        XCTAssertNil(miss)
        XCTAssertNotEqual(route.publicImageKey(server: server, file: id, large: true),
                          route.publicImageKey(server: server, file: id, large: false))
        HikingPreviewThumbnails.remember(data, server: server, account: 1, digest: digest)
        XCTAssertEqual(HikingPreviewThumbnails.candidate(server: server, account: 1, digest: digest), data)
        XCTAssertNil(HikingPreviewThumbnails.candidate(server: server, account: 2, digest: digest))
        store.block(routeID: package.id.routeID, server: server)
        do {
            _ = try await store.publicBytes(route: route, server: server, id: id, size: data.count, digest: digest)
            XCTFail("withdrawn")
        } catch is CancellationError {}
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

    @MainActor func testVersionAndRouteDenialsSurviveRestartAndKeepRecoveryIdentifiers() async throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: workspace)
        }
        let server = try XCTUnwrap(URL(string: "https://hiking.example"))
        let routeID = UUID()
        let first = try installVersion(1, routeID: routeID, server: server, in: workspace, completed: true)
        _ = try installVersion(2, routeID: routeID, server: server, in: workspace, completed: true)
        let store = HikingOfflineRouteStore(workspace: workspace, defaults: defaults)
        let package = try XCTUnwrap(store.downloaded(first.manifest.route, server: server))
        store.block(versionID: first.manifest.versionId, server: server)
        let cold = HikingOfflineRouteStore(workspace: workspace, defaults: defaults)
        XCTAssertEqual(cold.packages(server: server).map(\.id.versionNo), [2])
        do {
            _ = try await cold.open(package)
            XCTFail("A stale handle must not bypass the rejection")
        } catch HikingOfflineRouteError.unavailable {}
        cold.block(routeID: routeID, server: server)
        cold.unblock(versionID: first.manifest.versionId, server: server)
        XCTAssertTrue(cold.packages(server: server).isEmpty)
        let installed = await cold.installedIdentifiers(server: server)
        XCTAssertEqual(Set(installed.map(\.versionNo)), [1, 2])
        cold.unblock(routeID: routeID, server: server)
        XCTAssertEqual(cold.packages(server: server).count, 2)
    }

    @MainActor func testRepairReusesVerifiedFilesAndPreservesImportedBaseMap() async throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let server = try XCTUnwrap(URL(string: "https://hiking.example"))
        let first = try installVersion(1, routeID: UUID(), server: server, in: workspace, completed: true)
        let store = HikingOfflineRouteStore(workspace: workspace)
        let package = try XCTUnwrap(store.downloaded(first.manifest.route, server: server))
        let track = package.file(first.trackID)
        let raw = try Data(contentsOf: package.directory.appendingPathComponent("manifest.json"))
        let map = package.directory.appendingPathComponent("basemap.mbtiles")
        try Data("user-import".utf8).write(to: map)
        XCTAssertThrowsError(try store.remove(package))
        let staging = package.directory.deletingLastPathComponent()
            .appendingPathComponent(first.manifest.versionId.uuidString + ".partial")
        let files = staging.appendingPathComponent("files")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        try raw.write(to: staging.appendingPathComponent("manifest.json"))
        try FileManager.default.moveItem(at: track, to: files.appendingPathComponent(first.trackID.uuidString))
        let estimate = try await store.estimate(first.manifest, bytes: raw, key: package.id, server: server)
        XCTAssertEqual(estimate.bytesToTransfer, 0)
        let api = DestinationAPI(baseURL: server, accountID: nil,
                                 tokens: AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: server,
                                                           keychainService: "Test.\(UUID().uuidString)"))
        try await store.download(estimate, api: api)
        XCTAssertEqual(try Data(contentsOf: map), Data("user-import".utf8))
        XCTAssertTrue(store.partials(server: server).isEmpty)
        let content = try await store.open(package)
        XCTAssertEqual(content.route.geometry?.lines.count, 2)
    }

    @MainActor func testDeletingPausedTaskDoesNotTouchReadyOrLinkedPaths() async throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let server = try XCTUnwrap(URL(string: "https://hiking.example"))
        let routeID = UUID()
        let first = try installVersion(1, routeID: routeID, server: server, in: workspace, completed: true)
        let second = try installVersion(2, routeID: routeID, server: server, in: workspace, completed: false)
        let store = HikingOfflineRouteStore(workspace: workspace)
        let size = await store.storageBytes(server: server)
        XCTAssertGreaterThan(size, 0)
        XCTAssertEqual(store.partials(server: server).map(\.versionNo), [2])
        try store.cancelPartial(second.manifest.route, server: server)
        let remaining = await store.storageBytes(server: server)
        XCTAssertLessThan(remaining, size)
        XCTAssertTrue(store.partials(server: server).isEmpty)
        let package = try XCTUnwrap(store.downloaded(first.manifest.route, server: server))
        let linked = workspace.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: package.directory)
        XCTAssertFalse(HikingOfflinePolicy.owned(linked, by: workspace))
        let forged = HikingDownloadedRoute(id: package.id, route: package.route, directory: workspace, downloadedAt: Date())
        XCTAssertThrowsError(try store.remove(forged))
        XCTAssertNotNil(store.downloaded(first.manifest.route, server: server))
    }

    func testChunkValidationAndReservationBoundaries() throws {
        let url = try XCTUnwrap(URL(string: "https://hiking.example"))
        func check(_ status: Int, _ contentRange: String, length: Int = 2, encoding: String = "identity") throws {
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                headerFields: ["Content-Range": contentRange, "Content-Encoding": encoding]))
            try HikingOfflinePolicy.validateChunk(response, range: 8...9, total: 10, length: length)
        }
        XCTAssertNoThrow(try check(206, "bytes 8-9/10"))
        for status in [200, 304, 412, 416] {
            XCTAssertThrowsError(try check(status, "bytes 8-9/10"))
        }
        XCTAssertThrowsError(try check(206, "bytes 8-9/11"))
        XCTAssertThrowsError(try check(206, "bytes 8-9/10", length: 1))
        XCTAssertThrowsError(try check(206, "bytes 8-9/10", encoding: "gzip"))
        XCTAssertEqual(HikingOfflinePolicy.strongTag("\"multipart-2\""), "\"multipart-2\"")
        XCTAssertNil(HikingOfflinePolicy.strongTag("W/\"weak\""))
        XCTAssertNoThrow(try HikingOfflinePolicy.requireSpace(available: 2_400_000_000, peak: 1_100_000_000, pending: 300_000_000))
        XCTAssertThrowsError(try HikingOfflinePolicy.requireSpace(available: 2_400_000_000, peak: 1_400_000_000, pending: 300_000_000)) { error in
            guard case HikingOfflineRouteError.space(let deficit) = error else { return XCTFail("Expected space error") }
            XCTAssertEqual(deficit, 300_000_000)
        }
    }

    @MainActor func testActiveReferenceProtectsDownloadAndStopsOnRevocation() async throws {
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let server = try XCTUnwrap(URL(string: "https://hiking.example"))
        let first = try installVersion(1, routeID: UUID(), server: server, in: workspace, completed: true)
        let store = HikingOfflineRouteStore(workspace: workspace)
        let session = HikingRecordingSession(storeDirectory: workspace.appendingPathComponent("activity"))
        store.recording = session
        let package = try XCTUnwrap(store.downloaded(first.manifest.route, server: server))
        let content = try await store.open(package)
        XCTAssertTrue(session.selectPublishedReference(content.route))
        XCTAssertTrue(store.isInUse(package.id))
        XCTAssertThrowsError(try store.remove(package))
        NotificationCenter.default.post(name: .hikingRouteAccessRevoked, object: first.manifest.versionId)
        XCTAssertFalse(store.isInUse(package.id))
        XCTAssertNil(session.publishedReference)
        XCTAssertTrue(session.referenceSegments.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: package.directory.path))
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

extension HikingOfflineRouteStoreTests {
    @MainActor func testUnknownFilesAndStaleHandlesPreventRecursiveDeletion() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        let server = try XCTUnwrap(URL(string: "https://hiking.example"))
        let route = UUID()
        let store = HikingOfflineRouteStore(workspace: root)
        let saved = try installVersion(1, routeID: route, server: server, in: root, completed: true)
        let next = try installVersion(2, routeID: route, server: server, in: root, completed: false)
        let package = try XCTUnwrap(store.downloaded(saved.manifest.route, server: server))
        let temp = package.directory.deletingLastPathComponent()
            .appendingPathComponent(next.manifest.versionId.uuidString + ".partial")
        let unknown = temp.appendingPathComponent("files/.unknown")
        try Data([1,2,3]).write(to: unknown)
        let cold = HikingOfflineRouteStore(workspace: root)
        XCTAssertThrowsError(try cold.cancelPartial(next.manifest.route, server: server))
        XCTAssertEqual(try Data(contentsOf: unknown), Data([1,2,3]))
        try manager.removeItem(at: unknown)
        let sharedChunk = temp.appendingPathComponent("files/" + next.trackID.uuidString + ".bytes")
        try manager.linkItem(at: package.file(saved.trackID), to: sharedChunk)
        XCTAssertThrowsError(try cold.cancelPartial(next.manifest.route, server: server))
        try manager.removeItem(at: sharedChunk)
        try cold.cancelPartial(next.manifest.route, server: server)
        let marker = package.directory.appendingPathComponent("ready")
        try manager.setAttributes([.modificationDate: Date(timeIntervalSince1970: 500)], ofItemAtPath: marker.path)
        XCTAssertThrowsError(try cold.remove(package))
        let refreshed = try XCTUnwrap(cold.downloaded(saved.manifest.route, server: server))
        let personal = package.directory.appendingPathComponent("original.gpx")
        try Data([5]).write(to: personal)
        XCTAssertThrowsError(try cold.remove(refreshed))
        XCTAssertEqual(try Data(contentsOf: personal), Data([5]))
    }

    @MainActor func testPartialHardLinkAccountingAndColdManualPause() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        let server = try XCTUnwrap(URL(string: "https://hiking.example"))
        let route = UUID()
        let store = HikingOfflineRouteStore(workspace: root)
        let first = try installVersion(2, routeID: route, server: server, in: root, completed: true)
        let package = try XCTUnwrap(store.downloaded(first.manifest.route, server: server))
        let readySize = await store.storageBytes(server: server)
        let next = try installVersion(3, routeID: route, server: server, in: root, completed: false)
        let temp = package.directory.deletingLastPathComponent()
            .appendingPathComponent(next.manifest.versionId.uuidString + ".partial")
        let track = temp.appendingPathComponent("files/" + next.trackID.uuidString)
        try manager.removeItem(at: track)
        try manager.linkItem(at: package.file(first.trackID), to: track)
        let extra = try Data(contentsOf: temp.appendingPathComponent("manifest.json")).count
        store.pause(next.manifest.route, server: server)
        let cold = HikingOfflineRouteStore(workspace: root)
        let total = await cold.storageBytes(server: server)
        XCTAssertEqual(total, readySize + Int64(extra))
        XCTAssertEqual(cold.partials(server: server).map(\.versionNo), [3])
        XCTAssertFalse(cold.isWaiting(next.manifest.route, server: server))
        XCTAssertNil(cold.progress(for: next.manifest.route, server: server))
        try cold.cancelPartial(next.manifest.route, server: server)
        let after = await cold.storageBytes(server: server)
        XCTAssertEqual(after, readySize)
        let content = try await cold.open(package)
        XCTAssertEqual(content.waypoints.first?.name, "岔路")
        XCTAssertFalse(manager.fileExists(atPath: package.directory.appendingPathComponent("basemap.mbtiles").path))
    }
}
