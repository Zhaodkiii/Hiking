import XCTest
import MapKit
@testable import HikingApp

nonisolated final class ChatMapTests: XCTestCase {
    @MainActor func testLocalDiscoveryOnlyUsesCachedRoomsWhenOffline() async throws {
        let server = try XCTUnwrap(URL(string: "https://\(UUID().uuidString).invalid"))
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: server,
                                     keychainService: "Hiking.RoomTests.\(UUID())")
        let api = DestinationAPI(baseURL: server, accountID: nil, tokens: auth, cloudAllowed: { false })
        let spatial = HikingLocalSpatial.shared
        do {
            _ = try await api.discoverRooms(["near":"110,30,10"])
            XCTFail("Missing catalog must not trigger remote discovery")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .notConnectedToInternet)
        }
        let data = Data("""
        {"id":"p","room_id":"r","room_state":"open","token":"a","status":"published",
         "name":"山峰","region_code":"CN","aliases":[],"revision":1,"published_route_count":0,
         "center_lon":110,"center_lat":30}
        """.utf8)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let place = try decoder.decode(HikingDestination.self, from: data)
        try await spatial.apply(server: server, manifest: ["p":"a"], updates: [place])
        for query in [["near":"110,30,10"], ["bbox":"109,29,111,31"], ["destination_id":"p"], ["q":"山"]] {
            let page = try await api.discoverRooms(query)
            XCTAssertEqual(page.items.map(\.roomId), ["r"])
            XCTAssertNil(page.insidePlace)
        }
        await spatial.clear(server: server)
    }

    @MainActor func testSearchBoundsRejectDatelineAndUseLongitudeFirst() {
        let span = MKCoordinateSpan(latitudeDelta: 2, longitudeDelta: 2)
        XCTAssertEqual(ChatRoomDiscovery.bounds(.init(center: .init(latitude: 30, longitude: 110), span: span)),
                       "109.0,29.0,111.0,31.0")
        XCTAssertNil(ChatRoomDiscovery.bounds(.init(center: .init(latitude: 30, longitude: 179.5), span: span)))
    }

    @MainActor func testGridUsesFloorAndCoarseCell() {
        let p = CLLocationCoordinate2D(latitude: 30.006, longitude: -110.001)
        XCTAssertEqual(ChatMapGeometry.cell(p, anonymous: false), "a:-44001:12002")
        XCTAssertEqual(ChatMapGeometry.cell(p, anonymous: true), "g:-11001:3000")
    }

    @MainActor func testBoundaryUncertaintyAndHoles() throws {
        let data = Data("""
        {"type":"Polygon","coordinates":[[[110,30],[111,30],[111,31],[110,31],[110,30]],
        [[110.4,30.4],[110.6,30.4],[110.6,30.6],[110.4,30.6],[110.4,30.4]]]}
        """.utf8)
        let geometry = try JSONDecoder().decode(HikingGeometry.self, from: data)
        func identity(_ lat: Double) -> String {
            ChatMapGeometry.identity(CLLocation(coordinate: .init(latitude: lat, longitude: 110.5),
                                     altitude: 0, horizontalAccuracy: 10, verticalAccuracy: 20, timestamp: Date()),
                                     geometry: geometry)
        }
        XCTAssertEqual(identity(30.5), "offsite")
        XCTAssertEqual(identity(30.00001), "unknown")
        XCTAssertEqual(identity(30.2), "onsite")
        XCTAssertEqual(identity(32), "offsite")
    }

    @MainActor func testProgressDoesNotBridgeDisjointSegments() {
        let lines = [[110.0, 110.1], [110.3, 110.4]].map { values in
            values.map { CLLocationCoordinate2D(latitude: 30, longitude: $0) }
        }
        XCTAssertNil(ChatMapGeometry.progress(CLLocation(latitude: 30, longitude: 110.2), lines: lines))
        let p = ChatMapGeometry.progress(CLLocation(latitude: 30, longitude: 110.35), lines: lines)
        XCTAssertEqual(p ?? 0, 0.75, accuracy: 0.001)
    }

    @MainActor func testRecordingShareIsIdempotentAndDoesNotRestartOnResume() throws {
        let share = ChatPublicShare()
        share.start()
        let initial = try XCTUnwrap(share.request)
        share.start()
        XCTAssertEqual(share.request, initial)
        share.stop()
        XCTAssertNil(share.request)
        share.start()
        XCTAssertNotEqual(try XCTUnwrap(share.request), initial)
        share.stop()
        XCTAssertNil(share.request)
    }

    @MainActor func testNearbyRoomQueryRoundsLocationAndRejectsStaleFixes() throws {
        let now = Date()
        let fix = CLLocation(coordinate: .init(latitude: 28.234567, longitude: 113.345634),
                             altitude: 500, horizontalAccuracy: 13.4, verticalAccuracy: 1, timestamp: now)
        XCTAssertEqual(ChatDiscovery.nearbyQuery(fix, now: now), "113.3456,28.2346,14")
        XCTAssertNil(ChatDiscovery.nearbyQuery(fix, now: now.addingTimeInterval(31)))
        XCTAssertNil(ChatDiscovery.nearbyQuery(nil))
    }

    @MainActor func testDetailPushPreservesShareUntilConversationExit() async throws {
        let server = try XCTUnwrap(URL(string: "https://\(UUID().uuidString).invalid"))
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: server,
                                     keychainService: "Hiking.RoomTests.\(UUID())")
        let api = DestinationAPI(baseURL: server, accountID: nil, tokens: auth, cloudAllowed: { false })
        let runtime = ChatRuntime(api: api, store: try ChatStore(directory: nil))
        defer { runtime.stop() }
        let session = ConversationSession()
        let page = UUID()
        session.appear(page)
        session.sharing.start()
        let token = try XCTUnwrap(session.sharing.request)
        session.disappear(page, runtime: runtime, roomID: "park", covered: true)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(session.sharing.request, token)
        session.appear(page)
        session.disappear(page, runtime: runtime, roomID: "park")
        for _ in 0..<50 where session.sharing.request != nil { await Task.yield() }
        XCTAssertNil(session.sharing.request)
    }

    @MainActor func testLiveMapProfileAndPlaceDetailsAreTemporary() {
        let live = RecordingLiveSession()
        live.member = ChatAuthor(id: "1", name: "徒步者")
        XCTAssertTrue(live.mapCovered)
        live.member = nil
        live.openPlaceSheet()
        XCTAssertTrue(live.mapCovered)
        live.dismissSheet()
        XCTAssertFalse(live.mapCovered)
    }

    @MainActor func testRecordingSuspensionAndExitClearPublicLocation() throws {
        let live = RecordingLiveSession()
        live.sharing.start()
        XCTAssertNotNil(live.sharing.request)
        live.suspend()
        XCTAssertNil(live.sharing.request)
        live.sharing.start()
        live.leave()
        XCTAssertNil(live.sharing.request)
        XCTAssertFalse(live.joined)
        XCTAssertTrue(live.people.isEmpty)
    }

    func testRenewableSharingWireSendsExactPointWithoutDuration() throws {
        let body = ChatAvatarStartBody(clientSessionId: "id", takeover: false, policyVersion: 1, boundaryRevision: 4)
        let update = ChatAvatarUpdateBody(generation: 1, seq: "7", sampledAt: "2026-12-14T12:00:00Z",
                                          point: .init(lon: 110.003456, lat: 30.004321), boundaryRevision: 4, accuracyBand: "good")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let start = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(body)) as? [String: Any])
        XCTAssertEqual(Set(start.keys), ["client_session_id", "takeover", "policy_version", "boundary_revision"])
        let tick = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(update)) as? [String: Any])
        XCTAssertEqual(tick["point"] as? [String: Double], ["lon": 110.003456, "lat": 30.004321])
        XCTAssertEqual(Set(tick.keys), ["generation", "seq", "sampled_at", "point", "boundary_revision", "accuracy_band"])
    }

    @MainActor func testPublicShareClusterAndStop() async throws {
        let now = Date()
        let end = now.addingTimeInterval(90)
        func person(_ id: String) -> LivePerson {
            LivePerson(id: id, author: .init(id: id, name: id), area: "附近",
                       coordinate: .init(latitude: 31.7053, longitude: 117.2696),
                       avatarRevision: "", sampledAt: now, expiresAt: end)
        }
        let share = ChatPublicShare()
        let peer = person("peer"), me = person("self")
        func snapshot() -> [LivePerson] {
            share.visible(peers: [peer], showPeers: true, now: now)
        }
        XCTAssertNil(share.request)
        XCTAssertEqual(snapshot().map(\.id), ["peer"])
        share.start()
        let token = try XCTUnwrap(share.request)
        XCTAssertEqual(snapshot().count, 1)
        share.confirm(me, for: token, until: end)
        XCTAssertEqual(snapshot().count, 2)
        XCTAssertEqual(share.visible(peers: [peer, me], showPeers: true, now: now).count, 2)
        XCTAssertEqual(share.visible(peers: [peer], showPeers: false, now: now).first?.name, (L10n.usesChinese ? "我" : "Me"))
        XCTAssertTrue(share.visible(peers: [peer], showPeers: true, now: end).isEmpty)
        let layer = LiveAvatarLayer { _ in nil }
        let map = MKMapView()
        layer.apply(snapshot(), on: map, now: now)
        let pins = map.annotations.compactMap { $0 as? LivePersonPin }
        XCTAssertEqual(pins.count, 2)
        for pin in pins {
            XCTAssertEqual(layer.view(for: pin, on: map)?.clusteringIdentifier, "im.live.people")
        }
        let cluster = MKClusterAnnotation(memberAnnotations: pins)
        XCTAssertEqual((layer.view(for: cluster, on: map) as? MKMarkerAnnotationView)?.glyphText, "2")
        XCTAssertTrue(layer.select(cluster, on: map))
        XCTAssertEqual(Set(layer.selection.map(\.name)), [(L10n.usesChinese ? "我" : "Me"), "peer"])
        share.stop()
        share.confirm(me, for: token, until: end)
        XCTAssertNil(share.mine)
        layer.apply(snapshot(), on: map, now: now)
        await Task.yield()
        XCTAssertEqual(layer.selection.map(\.id), ["peer"])
        XCTAssertEqual(map.annotations.compactMap { ($0 as? LivePersonPin)?.id }, ["peer"])
    }

    @MainActor func testPinIdentityAndExpiry() async {
        let layer = LiveAvatarLayer { _ in nil }
        let map = MKMapView()
        let now = Date()
        let pin = LivePerson(id: "one", author: .init(id: "member", name: "成员"), area: "附近",
                             coordinate: .init(latitude: 30, longitude: 110), avatarRevision: "",
                             sampledAt: now, expiresAt: now.addingTimeInterval(90))
        layer.apply([pin, pin], on: map, now: now)
        let markers = map.annotations.compactMap { $0 as? LivePersonPin }
        XCTAssertEqual(markers.count, 1)
        if let item = markers.first {
            XCTAssertTrue(layer.select(item, on: map))
            XCTAssertEqual(layer.selection.count, 1)
        }
        layer.apply([pin], on: map, now: now.addingTimeInterval(91))
        await Task.yield()
        XCTAssertTrue(layer.selection.isEmpty)
        XCTAssertFalse(map.annotations.contains { $0 is LivePersonPin })
    }
}
