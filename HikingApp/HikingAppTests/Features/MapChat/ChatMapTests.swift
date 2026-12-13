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
