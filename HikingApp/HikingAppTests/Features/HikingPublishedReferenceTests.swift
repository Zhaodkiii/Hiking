import CoreLocation
import XCTest
@testable import HikingApp

nonisolated final class HikingPublishedReferenceTests: XCTestCase {
    private nonisolated final class LocationSource: CLLocationManager {
        override var authorizationStatus: CLAuthorizationStatus { .authorizedWhenInUse }
        override func startUpdatingLocation() {}
        override func stopUpdatingLocation() {}
    }

    @MainActor func testChosenVersionRemainsAvailableAfterFinishingAndDoesNotAcceptDemoRoutes() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }

        let session = HikingRecordingSession(locationManager: LocationSource(), storeDirectory: folder)
        XCTAssertFalse(session.selectPublishedReference(try route(demo: true)))
        XCTAssertNil(session.publishedReference)

        let reference = try route(demo: false)
        XCTAssertTrue(session.selectPublishedReference(reference))
        session.start()
        session.pause()

        let reopened = HikingRecordingSession(locationManager: LocationSource(), storeDirectory: folder)
        XCTAssertEqual(reopened.mapReferenceID, reference.versionId)
        XCTAssertEqual(reopened.referenceSegments.map(\.count), [2, 2])
        let record = try XCTUnwrap(reopened.finish())
        let saved = try XCTUnwrap(reopened.store?.readPublishedReference(for: record.id))
        XCTAssertEqual(saved.versionId, reference.versionId)
        XCTAssertEqual(saved.versionNo, 2)
        XCTAssertNil(reopened.mapReferenceID)
    }

    @MainActor private func route(demo: Bool) throws -> HikingPublishedRoute {
        let fixture = """
        {
          "id":"cd250e11-7dcf-4f80-92b3-64f928374d2c",
          "version_id":"98a7339c-a482-4857-bc46-29cb6f056a16",
          "version_no":2,
          "title":"测试线路",
          "difficulty":"easy",
          "distance_m":4700,
          "coverage":"complete",
          "demo":\(demo),
          "geometry":{"type":"MultiLineString","coordinates":[[[114.16,27.46],[114.17,27.47]],[[114.18,27.48],[114.19,27.49]]]}
        }
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(HikingPublishedRoute.self, from: Data(fixture.utf8))
    }
}
