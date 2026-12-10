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
