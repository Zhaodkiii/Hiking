import Foundation
import XCTest
@testable import HikingApp

nonisolated final class HikingLocalSpatialTests: XCTestCase {
    private func park() throws -> HikingDestination {
        let json = """
        {"id":"p","token":"a","room_id":"r","room_state":"open","name":"公园","region_code":"AH",
         "status":"published","aliases":["山林"],"published_route_count":1,"revision":1,"boundary_revision":3,
         "active_boundary_id":"v","quality":"verified","center_lon":0.02,"center_lat":0.02,
         "geometry":{"type":"Polygon","coordinates":[
           [[0,0],[0.04,0],[0.04,0.04],[0,0.04],[0,0]],
           [[0.01,0.01],[0.03,0.01],[0.03,0.03],[0.01,0.03],[0.01,0.01]]
         ]}}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(HikingDestination.self, from: Data(json.utf8))
    }

    func testDeltaIsAtomicPersistentAndIsolatedByServer() async throws {
        let server = try XCTUnwrap(URL(string: "https://example.org"))
        let other = try XCTUnwrap(URL(string: "https://other.example.org"))
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = HikingLocalSpatial(root: root)
        try await db.apply(server: server, manifest: ["p":"a"], updates: [park()])
        do {
            try await db.apply(server: server, manifest: ["p":"b"], updates: [])
            XCTFail("Incomplete delta discarded prior catalog")
        } catch {}
        let unchanged = await db.tokens(server: server)
        XCTAssertEqual(unchanged, ["p":"a"])
        let unknown = await db.tokens(server: other)
        XCTAssertNil(unknown)
        let restored = await db.destinations(server: server, query: "山林", region: "AH")
        XCTAssertEqual(restored?.first?.roomId, "r")
        var item = try park()
        item.token = "b"
        item.roomState = "read_only"
        try await db.apply(server: server, manifest: ["p":"b"], updates: [item])
        let changed = await db.rooms(server: server, query: ["near":"0.005,0.005,10"])
        XCTAssertEqual(changed?.first?.state, "read_only")
        try await db.apply(server: server, manifest: [:], updates: [])
        let empty = await db.rooms(server: server, query: ["near":"0.005,0.005,10"])
        XCTAssertEqual(empty, [])
        await db.clearAll()
        let cleared = await db.tokens(server: server)
        XCTAssertNil(cleared)
    }

    func testBoundaryDistanceHolesAndClippedReturnTrip() async throws {
        let server = try XCTUnwrap(URL(string: "https://example.org"))
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = HikingLocalSpatial(root: root)
        try await db.apply(server: server, manifest: ["p":"a"], updates: [park()])
        let inside = await db.rooms(server: server, query: ["near":"0.005,0.005,10"])
        XCTAssertEqual(inside?.first?.match, "inside")
        XCTAssertEqual(inside?.first?.distanceM ?? 0, 556, accuracy: 1)
        let uncertain = await db.rooms(server: server, query: ["near":"0.0001,0.005,10"])
        XCTAssertEqual(uncertain?.first?.match, "nearby")
        let hole = await db.rooms(server: server, query: ["near":"0.02,0.02,10"])
        XCTAssertEqual(hole?.first?.match, "nearby")
        let away = await db.rooms(server: server, query: ["near":"1,1,10"])
        XCTAssertEqual(away, [])
        let excluded = await db.rooms(server: server, query: ["bbox":"0.015,0.015,0.025,0.025"])
        XCTAssertEqual(excluded, [])
        let touching = await db.rooms(server: server, query: ["bbox":"0.04,0,0.06,0.04"])
        XCTAssertEqual(touching?.first?.match, "touch")
        let track = await db.candidates(server: server, segments: [[[-0.01,0.02],[0.05,0.02],[-0.01,0.02]]])
        let result = try XCTUnwrap(track?.items.first)
        XCTAssertEqual(result.coverageRatio ?? 0, 1.0/3.0, accuracy: 0.00001)
        XCTAssertEqual(result.insideM, 4448, accuracy: 1)
        XCTAssertFalse(result.startHit)
        let high = await db.candidates(server: server, segments: [[[0,0],[0.04,0]]])
        XCTAssertEqual(high?.suggestedDestinationId, "p")
    }

    func testDeferredBoundaryStoredAndReusedOnlyForMatchingDigest() async throws {
        let server = try XCTUnwrap(URL(string: "https://example.org"))
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = HikingLocalSpatial(root: root)
        let geo = try XCTUnwrap(park().geometry)
        var entry = try park()
        entry.geometry = nil
        entry.boundaryObject = .init(size: 100, sha256: String(repeating: "a", count: 64), bounds: [0,0,0.04,0.04])
        try await db.apply(server: server, manifest: ["p":"a"], updates: [entry])
        let near = ["near":"0.005,0.005,10"]
        let partial = await db.rooms(server: server, query: near)
        XCTAssertEqual(partial?.first?.match, "nearby")
        let local = await db.pending(server: server, query: near)
        XCTAssertEqual(local?.count, 1)
        let distant = await db.pending(server: server, query: ["bbox":"5,5,6,6"])
        XCTAssertEqual(distant?.count, 0)
        let track = [[[0.0,0.0],[0.04,0.0]]]
        let pending = await db.pending(server: server, segments: track)
        XCTAssertEqual(pending?.count, 1)
        try await db.install(server: server, item: entry, geometry: geo)
        let precise = await db.rooms(server: server, query: near)
        XCTAssertEqual(precise?.first?.match, "inside")
        var refreshed = entry
        refreshed.token = "b"
        refreshed.roomState = "read_only"
        try await db.apply(server: server, manifest: ["p":"b"], updates: [refreshed])
        let restored = await db.pending(server: server, segments: track)
        XCTAssertEqual(restored?.count, 0)
        let latest = await db.rooms(server: server, query: near)
        XCTAssertEqual(latest?.first?.state, "read_only")
        var changed = refreshed
        changed.token = "c"
        changed.boundaryObject = .init(size: 100, sha256: String(repeating: "b", count: 64), bounds: nil)
        try await db.apply(server: server, manifest: ["p":"c"], updates: [changed])
        for stale in [entry, refreshed] {
            do {
                try await db.install(server: server, item: stale, geometry: geo)
                XCTFail("Stale download was installed")
            } catch {}
        }
        let fallback = await db.pending(server: server, query: ["bbox":"5,5,6,6"])
        XCTAssertEqual(fallback?.count, 1)
    }
}
