import Foundation
import XCTest
@testable import HikingApp

nonisolated final class HikingDestinationGuideTests: XCTestCase {
    @MainActor private func decode(_ extra: String) throws -> HikingDestination {
        let json = """
        {"id":"wgs","name":"武功山","region_code":"CN-JX-PX","aliases":[],"status":"published",
         "revision":1,"published_route_count":1\(extra)}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(HikingDestination.self, from: Data(json.utf8))
    }

    @MainActor func testLegacySummaryAndEmptyGuide() throws {
        let legacy = try decode("")
        XCTAssertNil(legacy.guide)
        XCTAssertNil(legacy.forecastAvailable)
        let empty = try decode(#","guide":{}"#)
        XCTAssertEqual(empty.guide?.sights.count, 0)
        XCTAssertEqual(empty.guide?.bestMonths, [])
    }

    @MainActor func testGuideAndPointCoordinates() throws {
        let place = try decode("""
        ,"forecast_available":true,"guide":{"highest_elevation_m":1918,"best_months":[5,6],
        "sights":[{"name":"金顶","route_ids":["a"],"lon":114.1,"lat":27.4,"photo_url":"https://example.org/p.jpg"}],
        "services":[{"name":"补给点"},{"name":"无效坐标","lat":200,"lon":24}]}
        """)
        XCTAssertEqual(place.forecastAvailable, true)
        XCTAssertEqual(place.guide?.highestElevationM, 1918)
        XCTAssertEqual(place.guide?.bestMonths, [5, 6])
        let sight = try XCTUnwrap(place.guide?.sights.first)
        XCTAssertEqual(sight.routeIds, ["a"])
        XCTAssertEqual(sight.photoUrl, "https://example.org/p.jpg")
        XCTAssertEqual(sight.coordinate?.latitude, 27.4)
        XCTAssertEqual(sight.coordinate?.longitude, 114.1)
        XCTAssertTrue(place.guide?.services.allSatisfy { $0.coordinate == nil } == true)
    }
}
