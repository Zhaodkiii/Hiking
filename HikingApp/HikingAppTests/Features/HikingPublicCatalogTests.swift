import CryptoKit
import Foundation
import CoreLocation
import XCTest
@testable import HikingApp

private actor CatalogFixture {
    let destination = UUID().uuidString, route = UUID().uuidString, version = UUID().uuidString
    private var counts: [String: Int] = [:]
    private var phase = 0
    func setPhase(_ value: Int) { phase = value }
    func count(_ key: String) -> Int { counts[key, default: 0] }

    func response(_ request: URLRequest) throws -> Data {
        let url = try XCTUnwrap(request.url)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertFalse(request.httpShouldHandleCookies)
        let key = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.name ?? "manifest"
        counts[key, default: 0] += 1
        let value: String
        switch key {
        case "destinations":
            value = """
            {"items":[{"id":"\(destination)","token":"A","name":"山林","status":"published","aliases":["林区"],
            "region_code":"AH","published_route_count":1,"revision":1,"center_lon":117,"center_lat":31}]}
            """
        case "routes":
            if phase == 1 { throw URLError(.timedOut) }
            value = """
            {"items":[{"id":"\(route)","version_id":"\(version)","version_no":1,"title":"小路","coverage":"complete",
            "destination_id":"\(destination)","difficulty":"easy","distance_m":222,
            "geometry":{"type":"MultiLineString","coordinates":[[[117,31],[117,31.002]]]}}]}
            """
        default:
            let current = phase == 1 ? UUID().uuidString : version
            value = phase == 2 ? #"{"destinations":[],"routes":[]}"# : """
            {"destinations":[{"id":"\(destination)","token":"A"}],"routes":[{"id":"\(route)","version_id":"\(current)"}]}
            """
        }
        return Data("{\"code\":0,\"msg\":\"OK\",\"data\":\(value)}".utf8)
    }
}

nonisolated final class HikingPublicCatalogTests: XCTestCase {
    func testIncrementalUpdatesLookupOfflineRestartAndRemoval() async throws {
        let server = try XCTUnwrap(URL(string: "https://catalog.example.org"))
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = CatalogFixture()
        func makeCatalog() -> HikingPublicCatalog {
            HikingPublicCatalog(cache: HikingCache(root: root.appendingPathComponent("cache")),
                spatial: HikingLocalSpatial(root: root.appendingPathComponent("spatial")),
                fetch: { try await fixture.response($0) })
        }
        let initial = makeCatalog()
        let changed = try await initial.refresh(server: server)
        XCTAssertTrue(changed)
        let catalog = makeCatalog()
        let page = await catalog.browse(server: server, query: "林区", region: "AH", cursor: nil, limit: 4,
                                        includePlaces: true, center: .init(latitude: 31, longitude: 117))
        XCTAssertEqual(page?.items.first?.startDistanceM, 0)
        XCTAssertEqual(page?.destinations.first?.name, "山林")
        let byRoute = await catalog.preview(server: server, routeID: fixture.route.lowercased())
        let byVersion = await catalog.preview(server: server, versionID: fixture.version.lowercased())
        XCTAssertEqual(byRoute?.versionId, fixture.version)
        XCTAssertEqual(byVersion?.destinationName, "山林")
        let unchanged = try await catalog.refresh(server: server)
        XCTAssertFalse(unchanged)
        let batches = await fixture.count("routes")
        XCTAssertEqual(batches, 1)
        await fixture.setPhase(1)
        do {
            _ = try await catalog.refresh(server: server)
            XCTFail("Incomplete changes must not be committed")
        } catch URLError.timedOut {}
        let retained = await catalog.browse(server: server, cursor: nil, limit: 1)
        XCTAssertEqual(retained?.items.first?.versionId, fixture.version)
        await fixture.setPhase(2)
        _ = try await catalog.refresh(server: server)
        let empty = await catalog.browse(server: server, cursor: nil, limit: 1)
        XCTAssertEqual(empty?.items.count, 0)
        let removed = await catalog.preview(server: server, versionID: fixture.version)
        XCTAssertNil(removed)
    }

    func testLocalRoomUpdateKeepsDistanceAndDropsHiddenRooms() {
        let place = ChatDiscovery(roomId: "1", destinationId: "a", title: "A", region: "AH", state: "open",
                                  boundaryRevision: 1, match: "inside", distanceM: 18)
        var hidden = place
        hidden.roomId = "2"
        var changed = place
        changed.match = "destination_id"
        changed.distanceM = nil
        changed.boundaryRevision = 2
        changed.preview = ChatPreview(unread: 3)
        let original = ChatDiscoveryPage(items: [place, hidden], serverTime: "a")
        let updated = original.mergingAvailability(.init(items: [changed], serverTime: "b"))
        XCTAssertEqual(updated.items.count, 1)
        XCTAssertEqual(updated.items.first?.match, "nearby")
        XCTAssertEqual(updated.items.first?.distanceM, 18)
        XCTAssertEqual(updated.items.first?.preview?.unread, 3)
    }
}

extension HikingPublicCatalogTests {
    func testBoundaryRequiresMatchingBytesAndClosedPolygon() async throws {
        func object(_ data: Data) -> HikingBoundaryObject {
            let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return HikingBoundaryObject(size: data.count, sha256: sha, bounds: [0,0,1,1])
        }
        let raw = Data(#"{"type":"Polygon","coordinates":[[[0,0],[0,1],[1,1],[0,0]]]}"#.utf8)
        let valid = try await HikingBoundaryLoader.decode(raw, expected: object(raw))
        XCTAssertEqual(valid.polygons.count, 1)
        let open = Data(#"{"type":"Polygon","coordinates":[[[0,0],[0,1],[1,1],[1,0]]]}"#.utf8)
        for reference in [object(raw), object(open)] {
            do {
                _ = try await HikingBoundaryLoader.decode(open, expected: reference)
                XCTFail("Invalid boundary installed")
            } catch HikingOSSFileError.corruptFile {}
        }
    }
}
