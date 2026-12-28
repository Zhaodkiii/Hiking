import XCTest
import CoreLocation
@testable import HikingApp

nonisolated final class HikingPlaceActivityTests: XCTestCase {
    @MainActor func testBaoheArrival() throws {
        let data = Data("""
        {"items":[{"activity_id":"a","destination_id":"b","name":"合肥市包河区",
        "started_at":"2026-12-13T16:34:53+08:00","distance_m":227501,"ascent_m":641,
        "place_match":{"primary":false,"via":true,"start_hit":false,"end_hit":true,"inside_m":13195.79}}],
        "next_cursor":null}
        """.utf8)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let page = try decoder.decode(HikingPage<HikingPlaceActivity>.self, from: data)
        let row = try XCTUnwrap(page.items.first)
        XCTAssertEqual(row.placeMatch.labels, (L10n.usesChinese ? "途经 · 终点" : "Via · Finish"))
        XCTAssertTrue(row.placeMatch.summary.contains("13.20 km"))
        XCTAssertNotEqual(row.dateLabel, (L10n.usesChinese ? "活动记录" : "Activities"))
    }

    @MainActor func testPreviewKeepsGapsAndLastFix() throws {
        let line = (0...333).map { CLLocationCoordinate2D(latitude: 31, longitude: 117 + Double($0) / 10000) }
        let preview = HikingGeometry.preview([line, [], line])
        XCTAssertEqual(preview.lines.count, 2)
        XCTAssertEqual(preview.lines.first?.last?.longitude, line.last?.longitude)
    }
}
