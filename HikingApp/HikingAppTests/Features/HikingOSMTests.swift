import XCTest
@testable import HikingApp

nonisolated final class HikingOSMTests: XCTestCase {
    @MainActor func testBoundaryImport() throws {
        let json = """
        {"id":"way/2","name":"公园","address":"安徽省","kind":"公园","date":"",
         "points":4,"area_km2":0.21,"center_lon":117.1,"center_lat":31.1,
         "source_ref":"https://www.openstreetmap.org/way/2",
         "geometry":{"type":"MultiPolygon","coordinates":[[[[117,31],[118,31],[117,32],[117,31]]]]}}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let area = try decoder.decode(HikingOSMArea.self, from: Data(json.utf8))
        var fields = HikingDestinationFields()
        let created = area.applying(to: fields, retainCenter: true)
        XCTAssertEqual(created.name, area.name)
        XCTAssertEqual(created.centerLon, 117.1)
        fields.name = "已有地点"
        fields.quality = "verified"
        fields.centerLon = 117.2
        fields.centerLat = 31.2
        let edited = area.applying(to: fields, retainCenter: true)
        XCTAssertEqual(edited.centerLon, fields.centerLon)
        XCTAssertEqual(edited.name, fields.name)
        XCTAssertEqual(edited.quality, "approximate")
        XCTAssertEqual(edited.sourceKind, "osm")
        XCTAssertEqual(edited.sourceRef, area.sourceRef)
        XCTAssertEqual(edited.geometry, area.geometry)
        XCTAssertNil(fields.geometry)
    }
}
