import CoreLocation
import XCTest
@testable import HikingApp

nonisolated final class HikingBoundaryDisplayTests: XCTestCase {
    func testOverviewSimplifiesOnlyDrawingAndPreservesClosedHoles() async throws {
        let ring: [[Double]] = (0..<100).map { index in
            let angle = Double(index) * .pi / 50
            return [cos(angle) * 0.001, sin(angle) * 0.001]
        }
        let outer = ring + [ring[0]]
        let hole = [[0.0,0.0], [0.00001,0], [0.00001,0.00001], [0,0]]
        let geometry = HikingGeometry.multiPolygon([[outer, hole]])
        let overview = await HikingBoundaryDisplay.polygons(geometry, tolerance: HikingBoundaryDisplay.tolerance(metersPerPoint: 70))
        let detail = await HikingBoundaryDisplay.polygons(geometry, tolerance: HikingBoundaryDisplay.tolerance(metersPerPoint: 1))
        let polygon = try XCTUnwrap(overview.first)
        XCTAssertEqual(polygon.count, 2)
        XCTAssertLessThan(polygon[0].count, outer.count)
        XCTAssertEqual(polygon[0].first?.latitude, polygon[0].last?.latitude)
        XCTAssertEqual(polygon[0].first?.longitude, polygon[0].last?.longitude)
        XCTAssertEqual(polygon[1].count, hole.count)
        XCTAssertEqual(detail.first?.first?.count, outer.count)
        XCTAssertEqual(geometry.polygons.first?.first, outer)
    }
}
