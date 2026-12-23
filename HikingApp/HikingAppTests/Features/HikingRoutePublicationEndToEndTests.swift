import UIKit
import Foundation
import XCTest
@testable import HikingApp

/// Explicitly configured isolated publication fixture. Only locally generated data is shared.
nonisolated final class HikingRoutePublicationEndToEndTests: XCTestCase {
    @MainActor func testOfflineGPXToPublicPackageTiming() async throws {
        var input = HikingRoutePublicationInput()
        let destination = UUID(), key = UUID()
        input.destinationId = destination.uuidString
        input.title = "离线验收"
        input.includeGPXWaypoints = true
        input.trimStartM = 200
        input.trimEndM = 100
        var gpx = """
        <gpx xmlns="http://www.topografix.com/GPX/1/1">
        <wpt lat="0" lon="0"><name>private</name></wpt>
        <wpt lat="0" lon="0.005"><name>water</name></wpt>
        <trk>
        """
        for segment in 0..<2 {
            gpx += "<trkseg>"
            for index in 0..<2500 {
                let longitude = Double(segment * 3000 + index) / 100_000
                gpx += "<trkpt lat=\"0\" lon=\"\(longitude)\"><ele>\(index / 20)</ele></trkpt>"
            }
            gpx += "</trkseg>"
        }
        gpx += "</trk></gpx>"
        input.gpx = gpx
        let root = FileManager.default.temporaryDirectory.appending(path: key.uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let t0 = ProcessInfo.processInfo.systemUptime
        let source = try await RouteGPXSource.prepare(gpx, input: input)
        let preview = HikingRoutePublicationPreview(previewId: UUID(), expiresAt: "",
            geometry: .preview(source.lines), distanceM: source.length,
            waypoints: source.markers.map { .init(id: UUID(), name: $0.name, lon: $0.lon, lat: $0.lat,
                                                   category: "note", description: $0.note) },
            photos: [], title: input.title, destinationId: destination, warnings: [], destinationName: nil,
            sourceActivityId: nil)
        let t1 = ProcessInfo.processInfo.systemUptime
        let samples = try await RouteGPXSource.samples(gpx)
        let t2 = ProcessInfo.processInfo.systemUptime
        let package = try await RouteClientPackage.build(key: key, folder: root, input: input, preview: preview,
            previous: nil, revision: nil, samples: samples, photos: [:])
        let t3 = ProcessInfo.processInfo.systemUptime
        let restored = try await RouteClientPackage.read(root, key: key)
        let t4 = ProcessInfo.processInfo.systemUptime
        print("HK32_ROUTE_OFFLINE points=5000 preview_crop_ms=\((t1-t0)*1000) parse_ms=\((t2-t1)*1000) package_ms=\((t3-t2)*1000) restore_ms=\((t4-t3)*1000) total_ms=\((t4-t0)*1000)")
        XCTAssertEqual(package.route.waypoints.map(\.name), ["water"])
        XCTAssertEqual(package.route.segments.count, 2)
        XCTAssertLessThanOrEqual(package.route.segments.flatMap { $0 }.count, 2048)
        XCTAssertGreaterThan(try XCTUnwrap(package.route.segments.first?.first?.first), 0.001)
        XCTAssertLessThan(try XCTUnwrap(package.route.segments.last?.last?.first), 0.0545)
        XCTAssertEqual(package.files.count, 3)
        XCTAssertEqual(restored?.route.versionId, package.route.versionId)
        if let id = UUID(uuidString: ProcessInfo.processInfo.environment["HK_ROUTE_USB"] ?? "") {
            try await uploadSyntheticPackage(package, at: root, run: id)
        }
    }

    @MainActor func testPublishAllActivityContentAndWithdraw() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let endpoint = env["HIKING_ROUTES_E2E_URL"].flatMap(URL.init(string:)),
              let token = env["HIKING_ROUTES_E2E_AUTHOR_TOKEN"],
              let activityID = env["HIKING_ROUTES_E2E_ACTIVITY"].flatMap(UUID.init(uuidString:)),
              let destinationID = env["HIKING_ROUTES_E2E_DESTINATION"]
        else { throw XCTSkip("需要配置已确认的活动和独立的线路验收账号。") }

        let claims = try JWTExpParser.parseClaims(token)
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: endpoint,
                                     keychainService: "Hiking.PublicationAcceptance.\(UUID().uuidString)")
        await auth.setTokens(.init(accessToken: token, refreshToken: "", expiresAt: claims.expDate, tokenType: "Bearer"))
        let author = DestinationAPI(baseURL: endpoint, accountID: claims.accountID, tokens: auth)
        let visitor = DestinationAPI(baseURL: endpoint, accountID: nil, tokens: auth)

        var input = HikingRoutePublicationInput()
        input.title = "武功山 iOS 发布验收"
        input.trimStartM = 0
        input.trimEndM = 0
        input.destinationId = destinationID
        let key = UUID()
        let folder = try author.packageFolder(key)
        defer { try? FileManager.default.removeItem(at: folder) }
        try RouteClientPackage.create(folder)
        let sample = folder.deletingLastPathComponent().appending(path: UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: sample) }
        let jpeg = UIGraphicsImageRenderer(size: CGSize(width: 96, height: 72)).jpegData(withCompressionQuality: 0.8) {
            UIColor.darkGray.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 96, height: 72))
        }
        try jpeg.write(to: sample)
        let points: [[HikingGPXPoint]] = [
            [.init(lat: 27.45, lon: 114.14), .init(lat: 27.46, lon: 114.15)],
            [.init(lat: 27.47, lon: 114.16), .init(lat: 27.48, lon: 114.17)]
        ]
        let marker = UUID(), a = UUID(), b = UUID()
        let path = PublicationPath(points.map { $0.map(\.coordinate) })
        let preview = HikingRoutePublicationPreview(
            previewId: UUID(), expiresAt: "", geometry: .preview(path.lines), distanceM: path.length,
            waypoints: [.init(id: marker, name: "入口", lon: 114.14, lat: 27.45, category: "note", description: "")],
            photos: [.init(id: a, waypointId: marker), .init(id: b, waypointId: nil)],
            title: input.title, destinationId: UUID(uuidString: destinationID), warnings: [],
            destinationName: nil, sourceActivityId: activityID)
        let t0 = ProcessInfo.processInfo.systemUptime
        let package = try await RouteClientPackage.build(key: key, folder: folder, input: input,
            preview: preview, previous: nil, revision: 1, samples: points, photos: [a: sample, b: sample])
        let t1 = ProcessInfo.processInfo.systemUptime
        let route = try await author.commitRoute(package)
        let t2 = ProcessInfo.processInfo.systemUptime
        print("HK32_ROUTE_E2E files=\(package.files.count) local_ms=\((t1-t0)*1000) upload_publish_ms=\((t2-t1)*1000) total_ms=\((t2-t0)*1000)")
        let lookup = try await author.publicationReceipt(key)
        XCTAssertEqual(lookup.versionId, route.versionId)
        let resumed = try await RouteClientPackage.read(folder, key: key)
        let replay = try await author.commitRoute(XCTUnwrap(resumed))
        XCTAssertEqual(replay.versionId, route.versionId)
        let owned = try await author.ownedRoutes(activity: activityID.uuidString, route: route.id)
        let current = try XCTUnwrap(owned.items.first)
        XCTAssertEqual(current.sourceActivityId, activityID)
        XCTAssertEqual(current.trim, [0, 0])
        XCTAssertEqual(current.route.versionId, route.versionId)
        XCTAssertFalse(current.published.withdrawn)
        let publicVersion = try await visitor.routeVersion(route.versionId)
        XCTAssertEqual(publicVersion.id, route.id)
        XCTAssertEqual(publicVersion.publicAlbum.count, preview.photos.count)
        let photo = try XCTUnwrap(publicVersion.publicAlbum.first)
        let links = try await visitor.offlineFileLinks(versionID: route.versionId,
                                                       fileIDs: [photo.fileId, photo.thumbnailFileId])
        XCTAssertEqual(links.count, 2)
        XCTAssertEqual(publicVersion.geometry?.lines.count, 2)
        try await author.withdrawPublishedRoute(
            .init(routeID: route.id, versionID: route.versionId, versionNo: route.versionNo),
            key: UUID()
        )
        let after = try await author.ownedRoutes(activity: activityID.uuidString, route: route.id)
        XCTAssertTrue(try XCTUnwrap(after.items.first).published.withdrawn)
        do {
            _ = try await visitor.routeVersion(route.versionId)
            XCTFail("下架后游客不能继续读取版本详情。")
        } catch DestinationAPIError.http(404, _) {}
        await auth.clearTokens()
    }
}
