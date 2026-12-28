import CoreLocation
import XCTest
@testable import HikingApp

nonisolated final class HikingReferenceDeviationTests: XCTestCase {
    @MainActor func testRequiresSustainedReliableDeviationAndReturn() {
        let start = CLLocationCoordinate2D(latitude: 27.46, longitude: 114.17)
        let end = CLLocationCoordinate2D(latitude: 27.46, longitude: 114.18)
        var monitor = HikingReferenceDeviation(segments: [[start, end]])
        let base = Date(timeIntervalSince1970: 1_800_000_000)

        func feed(_ seconds: TimeInterval, latitude: Double, accuracy: Double = 5, precise: Bool = true) {
            let timestamp = base.addingTimeInterval(seconds)
            let location = CLLocation(coordinate: .init(latitude: latitude, longitude: 114.174), altitude: 800,
                                      horizontalAccuracy: accuracy, verticalAccuracy: 5, timestamp: timestamp)
            monitor.observe(location, now: timestamp, precise: precise)
        }

        for t in [-20, -16, -12] { feed(Double(t), latitude: 27.461) }
        guard case .approaching(let distance) = monitor.status else { return XCTFail("未上线路不应偏航") }
        XCTAssertEqual(Double(distance), 110, accuracy: 5)
        feed(-10, latitude: 27.46, accuracy: 70)
        XCTAssertEqual(monitor.status, .weakSignal)
        feed(-8, latitude: 27.461)
        guard case .approaching = monitor.status else { return XCTFail("弱定位不能触发到达") }
        feed(-4, latitude: 27.46)
        XCTAssertEqual(monitor.status, .onRoute)
        monitor.resetObservations()
        feed(0, latitude: 27.461)
        feed(4, latitude: 27.461)
        XCTAssertEqual(monitor.status, .onRoute)
        feed(8, latitude: 27.461, precise: false)
        XCTAssertEqual(monitor.status, .weakSignal)
        feed(9, latitude: 27.461)
        feed(13, latitude: 27.461)
        feed(17, latitude: 27.461)
        guard case .offRoute(let meters) = monitor.status else { return XCTFail("应检测到持续偏离") }
        XCTAssertEqual(Double(meters), 110, accuracy: 5)
        XCTAssertEqual(monitor.nearest?.latitude ?? 0, 27.46, accuracy: 0.00001)
        XCTAssertEqual(monitor.nearest?.longitude ?? 0, 114.174, accuracy: 0.00001)

        feed(18, latitude: 27.46)
        guard case .offRoute = monitor.status else { return XCTFail("单个回线点不能清除提醒") }
        feed(22, latitude: 27.46)
        XCTAssertEqual(monitor.status, .onRoute)

        feed(23, latitude: 27.461)
        feed(38, latitude: 27.461)
        feed(42, latitude: 27.461)
        XCTAssertEqual(monitor.status, .onRoute)
    }

    @MainActor func testMeasuresSegmentsWithoutBridgingBreaksAndWrapsLongitude() {
        func point(_ longitude: Double) -> CLLocationCoordinate2D {
            .init(latitude: 27.46, longitude: longitude)
        }
        let split = HikingReferenceDeviation(segments: [[point(114.16), point(114.17)], [point(114.18), point(114.19)]])
        XCTAssertGreaterThan(split.distance(to: point(114.175)), 450)
        let wrapped = HikingReferenceDeviation(segments: [[point(179.999), point(-179.999)]])
        XCTAssertLessThan(wrapped.distance(to: point(180)), 1)
    }
}
