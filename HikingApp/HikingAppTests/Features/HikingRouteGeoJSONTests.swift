import MapKit
import XCTest
@testable import HikingApp

nonisolated final class HikingRouteGeoJSONTests: XCTestCase {
    @MainActor func testImportsLineFeaturesWithoutConnectingSeparateSegments() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".geojson")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("""
            {"type":"FeatureCollection","features":[
              {"type":"Feature","geometry":{"type":"LineString","coordinates":[[114,27],[114.01,27.01]]}},
              {"type":"Feature","geometry":{"type":"Point","coordinates":[114.02,27.02]}},
              {"type":"Feature","geometry":{"type":"MultiLineString","coordinates":[[[114.1,27.1],[114.11,27.11]]]}}
            ]}
            """.utf8).write(to: file)
        let result = try HikingRouteGeoJSON.read(file)
        XCTAssertEqual(result.coordinates, [[[114,27],[114.01,27.01]], [[114.1,27.1],[114.11,27.11]]])
        XCTAssertEqual(result.geometry.lines.map(\.count), [2, 2])
    }

    @MainActor func testRejectsInvalidPointInsteadOfConnectingAcrossIt() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".geojson")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("""
            {"type":"LineString","coordinates":[[114,27],[114,127],[114.1,27.1]]}
            """.utf8).write(to: file)
        XCTAssertThrowsError(try HikingRouteGeoJSON.read(file))
    }
}

extension HikingRouteGeoJSONTests {
    @MainActor func testRouteCardCameraStableAcrossMarkerAndLineUpdates() throws {
        let a = CLLocationCoordinate2D(latitude: 31.86, longitude: 117.23)
        let b = CLLocationCoordinate2D(latitude: 31.89, longitude: 117.25)
        let middle = CLLocationCoordinate2D(latitude: 31.87, longitude: 117.24)
        let first = try XCTUnwrap(RouteCardCamera.bounds([[a,b]]))
        let updated = try XCTUnwrap(RouteCardCamera.bounds([[a,middle],[middle,b]]))
        XCTAssertTrue(first.contains(MKMapPoint(a)))
        XCTAssertTrue(first.contains(MKMapPoint(b)))
        XCTAssertEqual(first.width, updated.width)
        XCTAssertEqual(first.height, updated.height)
        XCTAssertEqual(first.midX, updated.midX)
        XCTAssertEqual(first.midY, updated.midY)
        XCTAssertNil(RouteCardCamera.bounds([]))
        XCTAssertNil(RouteCardCamera.bounds([[.init(latitude: 0, longitude: -179.8),
                                               .init(latitude: 0, longitude: 179.8)]]))
    }
}
