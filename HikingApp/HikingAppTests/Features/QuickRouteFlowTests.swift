import CoreLocation
import XCTest
@testable import HikingApp

nonisolated final class QuickRouteFlowTests: XCTestCase {
    private let xml = """
    <gpx version="1.1"><wpt lat="27" lon="114"><name>私人</name></wpt>
    <trk><trkseg><trkpt lat="27" lon="114"><time>2026-09-10T10:00:00Z</time></trkpt>
    <trkpt lat="27" lon="114.01"><ele>102</ele></trkpt>
    <trkpt lat="27" lon="114.02"/></trkseg></trk></gpx>
    """

    @MainActor func testLocalPreviewAndFollowDoNotSaveOrRecord() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = HikingRecordingSession(storeDirectory: root)
        let doc = try HikingGPXDocument.parse(xml)
        try session.selectGPXReference(doc.reference(name: "测试"))
        XCTAssertFalse(session.canResume)
        XCTAssertTrue(session.records.isEmpty)
        XCTAssertEqual(session.referenceSegments.first?.count, 3)
        let scope = PublicRouteGeometry(document: doc, trim: 500)
        XCTAssertFalse(scope.gpx.contains("私人"))
        XCTAssertFalse(scope.gpx.contains("time"))
        XCTAssertTrue(scope.gpx.contains("<ele>102"))
        XCTAssertGreaterThan(try XCTUnwrap(scope.lines.first?.first).longitude, 114.004)
        XCTAssertLessThan(try XCTUnwrap(scope.lines.last?.last).longitude, 114.016)
        XCTAssertTrue(PublicRouteGeometry(document: doc, trim: 1500).lines.isEmpty)
    }

    func testLongRouteRetainsGapsAndDropsHiddenEndpoints() async throws {
        let segments = [114.0, 115.0].map { start in
            HikingGPXSegment(points: (0..<12627).map { index in
                HikingGPXPoint(lat: 27, lon: start + Double(index) * 0.000005, elevation: Double(index % 100))
            })
        }
        let doc = HikingGPXDocument(tracks: segments)
        let original = PublicationPath(segments.map { $0.points.map(\.coordinate) })
        let scope = await PublicRouteGeometry.prepare(doc, trim: 500)
        XCTAssertEqual(scope.distance, original.length - 1000, accuracy: 0.1)
        XCTAssertEqual(scope.lines.count, 2)
        XCTAssertGreaterThan(scope.gpx.utf8.count, 1048576)
        let parsed = try HikingGPXDocument.parse(scope.gpx)
        XCTAssertEqual(parsed.tracks.map(\.points.count), scope.lines.map(\.count))
        XCTAssertGreaterThan(try XCTUnwrap(parsed.tracks.first?.points.first).lon, 114.004)
        XCTAssertLessThan(try XCTUnwrap(parsed.tracks.last?.points.last).lon, 115.059)
    }

    @MainActor func testImportFollowPublishAndWithdrawOnLoopback() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let endpoint = env["HIKING_ROUTES_E2E_URL"].flatMap(URL.init(string:)),
              endpoint.host == "127.0.0.1", let token = env["HIKING_ROUTES_E2E_AUTHOR_TOKEN"],
              let destination = env["HIKING_ROUTES_E2E_DESTINATION"] else { throw XCTSkip("需启动本机发布测试服务") }
        let claims = try JWTExpParser.parseClaims(token)
        let owner = try XCTUnwrap(claims.accountID)
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: endpoint,
                                     keychainService: "QuickRouteTest.\(UUID())")
        await auth.setTokens(.init(accessToken: token, refreshToken: "", expiresAt: claims.expDate, tokenType: "Bearer"))
        let api = DestinationAPI(baseURL: endpoint, accountID: owner, tokens: auth)
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = HikingGPXFiles(folder: root.appending(path: "library"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appending(path: "sample.gpx")
        try Data(xml.utf8).write(to: url)
        let source = try await HikingGPXFiles.imported(url)
        let receipt = await files.commitImport([source])
        let entry = try XCTUnwrap(receipt.saved.first)
        let saved = try await HikingGPXFiles.open(files.original(entry), entry: entry)
        let doc = try await saved.document.normalized(system: entry.system, routesOnly: false)
        let session = HikingRecordingSession(storeDirectory: root)
        try session.selectGPXReference(doc.reference(name: entry.name, libraryID: entry.id))
        XCTAssertFalse(session.referenceSegments.isEmpty)
        XCTAssertTrue(session.records.isEmpty)
        let scope = PublicRouteGeometry(document: doc, trim: 500)
        var input = HikingRoutePublicationInput()
        input.title = "导入跟走公开验收"
        input.destinationId = destination
        input.includeGPXWaypoints = false
        input.routeType = "point_to_point"
        input.gpx = scope.gpx
        let key = QuickRoutePublisher.Key(owner: owner, id: entry.id)
        let publisher = QuickRoutePublisher()
        try publisher.start(input, key: key, api: api)
        XCTAssertThrowsError(try publisher.start(input, key: key, api: api))
        for _ in 0..<150 where publisher.states[key] == .sending { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(publisher.states[key], .published)
        let draft = try XCTUnwrap(key.files.read())
        XCTAssertNil(draft.quickKey)
        XCTAssertNil(draft.submission)
        let published = try XCTUnwrap(draft.published)
        let visitor = DestinationAPI(baseURL: endpoint, accountID: nil, tokens: auth)
        let route = try await visitor.routeVersion(published.versionID)
        XCTAssertEqual(route.distanceM, scope.distance, accuracy: 2)
        let owned = try await api.ownedRoutes(route: route.id)
        XCTAssertEqual(owned.items.count, 1)
        try await api.withdrawPublishedRoute(published, key: UUID())
        do { _ = try await visitor.routeVersion(published.versionID); XCTFail("撤回后仍然可见") }
        catch DestinationAPIError.http(404, _) {}
        await auth.clearTokens()
    }
}
