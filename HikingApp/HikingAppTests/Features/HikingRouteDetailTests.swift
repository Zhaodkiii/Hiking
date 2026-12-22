import CoreLocation
import XCTest
@testable import HikingApp

nonisolated final class HikingRouteDetailTests: XCTestCase {
    @MainActor func testRouteWeatherUsesFirstTrackPointAndSkipsDemo() throws {
        let start = CLLocationCoordinate2D(latitude: 31.84779, longitude: 117.17650)
        let path = HikingGeometry.preview([[start, CLLocationCoordinate2D(latitude: 31.85, longitude: 117.17)]])
        func route(_ demo: Bool) -> HikingPublishedRoute {
            HikingPublishedRoute(id: UUID().uuidString, versionId: UUID().uuidString, versionNo: 1,
                                 title: "2026-11-24 合肥大蜀山画马线", description: nil, difficulty: "moderate",
                                 distanceM: 11900, ascentM: nil, estimatedDurationS: nil, coverage: "complete",
                                 destinationId: nil, destinationName: "大蜀山", startDistanceM: nil,
                                 routeType: "loop", geometry: path, demo: demo, evidence: nil, assignmentOrigin: nil)
        }
        let actual = try XCTUnwrap(HikingRouteDetailContent.trailhead(for: route(false)))
        XCTAssertEqual(actual.latitude, start.latitude)
        XCTAssertEqual(actual.longitude, start.longitude)
        XCTAssertNil(HikingRouteDetailContent.trailhead(for: route(true)))
        XCTAssertEqual(route(false).detailTitle, "合肥大蜀山画马线")
    }

    @MainActor func testTimelineKeepsUnmeasuredPointsBeforeFinish() {
        typealias Point = HikingOfflineWaypoints.Waypoint
        func point(_ name: String, _ distance: Double? = nil) -> Point {
            Point(id: UUID(), name: name, lon: 117, lat: 31, category: "other",
                  description: nil, photos: [], distanceFromStartM: distance)
        }
        let input = [point("起点"), point("终点"), point("石阶", 7400), point("观景台"), point("林间", 3200)]
        XCTAssertEqual(HikingRoutePublicContent.ordered(input).map(\.name), ["起点", "林间", "石阶", "观景台", "终点"])
    }

    @MainActor func testAbsentWeatherLocationDoesNotStartRequest() async {
        let weather = HikingRouteWeather()
        await weather.load(nil)
        XCTAssertNil(weather.report)
        XCTAssertFalse(weather.failed)
    }
    @MainActor func testForecastUsesSevenLocalDaysAcrossClockChange() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let today = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 3, day: 7)))
        let input = try (-1...9).map { try XCTUnwrap(cal.date(byAdding: .day, value: $0, to: today)) }
        let now = today.addingTimeInterval(23 * 3600)
        let week = HikingRouteWeather.forecastWeek(input, date: \.self, now: now, zone: zone)
        XCTAssertEqual(week, Array(input[1...7]))
    }
}
