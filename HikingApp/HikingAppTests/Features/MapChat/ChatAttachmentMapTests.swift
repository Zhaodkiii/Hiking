import XCTest
import CoreLocation
import MapKit
@testable import HikingApp

nonisolated final class ChatAttachmentMapTests: XCTestCase {
    @MainActor func testPreviewRequiresCurrentDestinationBoundaryAndPermission() {
        let room = ChatRoom(roomId: "place", title: "测试", type: "destination", state: "open", revision: 2,
                            timezone: "Asia/Shanghai", capabilities: ["send","presence"], visibilityRevision: 5,
                            serverTime: Date().ISO8601Format(), destinationId: "public", boundaryRevision: 8)
        XCTAssertTrue(ChatAttachmentLocation.allowsPreview(room, current: room))
        var current = room
        current.boundaryRevision = 9
        XCTAssertFalse(ChatAttachmentLocation.allowsPreview(room, current: current))
        current = room
        current.capabilities = ["send"]
        XCTAssertFalse(ChatAttachmentLocation.allowsPreview(room, current: current))
        current = room
        current.visibilityRevision += 1
        XCTAssertFalse(ChatAttachmentLocation.allowsPreview(room, current: current))
        current = room
        current.roomId = "other"
        XCTAssertFalse(ChatAttachmentLocation.allowsPreview(room, current: current))
        XCTAssertFalse(ChatAttachmentLocation.allowsPreview(room, current: nil))
    }

    @MainActor func testLocationPreviewSendsOnlyGridAndRejectsOldOrOffsiteFixes() throws {
        let area = HikingGeometry.multiPolygon([[[[110,30],[111,30],[111,31],[110,31],[110,30]]]])
        let now = Date()
        func fix(_ latitude: Double, accuracy: Double = 12, offset: Double = 0) -> CLLocation {
            CLLocation(coordinate: .init(latitude: latitude, longitude: 110.456789), altitude: 10,
                       horizontalAccuracy: accuracy, verticalAccuracy: 10, timestamp: now.addingTimeInterval(offset))
        }
        let (presence, wire) = try ChatAttachmentLocation.sample(fix(30.123456), geometry: area, revision: 7, now: now)
        XCTAssertEqual(wire.areaKey, "a:44182:12049")
        XCTAssertEqual(wire.sampledAt, presence.sampledAt)
        XCTAssertEqual(presence.identity, "onsite")
        let json = String(decoding: try JSONEncoder().encode(wire), as: UTF8.self)
        XCTAssertFalse(json.contains("110.456789"))
        XCTAssertFalse(json.contains("30.123456"))
        for input in [fix(31.2), fix(30.00001), fix(30.1, accuracy: 150), fix(30.1, offset: -61)] {
            XCTAssertThrowsError(try ChatAttachmentLocation.sample(input, geometry: area, revision: 7, now: now))
        }
    }

    @MainActor func testLocationFailuresDoNotExposeTransportOrServerDetails() {
        let errors: [Error] = [DestinationAPIError.http(502, "raw upstream error"), URLError(.notConnectedToInternet),
                               DestinationAPIError.http(409, "BOUNDARY_CHANGED"), URLError(.timedOut)]
        for error in errors {
            let text = ChatAttachmentLocation.problem(error)
            XCTAssertFalse(text.isEmpty)
            for token in ["502", "409", "raw", "BOUNDARY_CHANGED", "NSURLErrorDomain", "-1009"] {
                XCTAssertFalse(text.contains(token))
            }
        }
    }

    @MainActor func testBaseMapTimeoutRecoveryAndLateCallbacks() {
        var state = ChatBaseMapLoad()
        let first = state.attempt
        state.timeout(attempt: first)
        XCTAssertTrue(state.retryable)
        state.report(true, attempt: first)
        XCTAssertFalse(state.retryable)
        state.report(false, attempt: first)
        XCTAssertTrue(state.retryable)
        state = ChatBaseMapLoad()
        state.report(false, attempt: first)
        state.timeout(attempt: first)
        XCTAssertFalse(state.retryable)
        let second = state.attempt
        state.report(true, attempt: second)
        state.timeout(attempt: second)
        XCTAssertFalse(state.retryable)
    }

    @MainActor func testPickedPointAndTeamMarkerRoundTrip() {
        for source in [ChatPoint(lon: 114.14, lat: 27.45), ChatPoint(lon: -122.4, lat: 37.8)] {
            let display = source.mapCoordinate
            let received = ChatPoint.selected(onMap: display)
            XCTAssertEqual(received.lon, source.lon, accuracy: 0.000001)
            XCTAssertEqual(received.lat, source.lat, accuracy: 0.000001)
        }
    }
}
