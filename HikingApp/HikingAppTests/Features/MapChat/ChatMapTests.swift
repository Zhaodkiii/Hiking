import XCTest
import MapKit
@testable import HikingApp

nonisolated final class ChatMapTests: XCTestCase {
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

    @MainActor func testChangingLiveDurationInvalidatesPriorRequest() throws {
        let share = ChatPublicShare()
        share.start(minutes: 15)
        let initial = try XCTUnwrap(share.request)
        share.start(minutes: 15)
        XCTAssertEqual(share.request, initial)
        share.start(minutes: 30)
        XCTAssertNotEqual(try XCTUnwrap(share.request), initial)
        XCTAssertEqual(share.minutes, 30)
        share.stop()
        XCTAssertNil(share.request)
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
        share.start(minutes: 15)
        let token = try XCTUnwrap(share.request)
        XCTAssertEqual(snapshot().count, 1)
        share.confirm(me, for: token, until: end)
        XCTAssertEqual(snapshot().count, 2)
        XCTAssertEqual(share.visible(peers: [peer, me], showPeers: true, now: now).count, 2)
        XCTAssertEqual(share.visible(peers: [peer], showPeers: false, now: now).first?.name, "我")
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
        XCTAssertEqual(Set(layer.selection.map(\.name)), ["我", "peer"])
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
