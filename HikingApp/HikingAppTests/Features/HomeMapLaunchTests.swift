import MapKit
import XCTest
@testable import HikingApp

nonisolated final class HomeMapLaunchTests: XCTestCase {
    @MainActor func testIPRequiresOptInAndRespectsDenial() {
        XCTAssertFalse(HomeMapLaunch.permitsIP(.notDetermined, consent: false))
        XCTAssertTrue(HomeMapLaunch.permitsIP(.notDetermined, consent: true))
        for status in [CLAuthorizationStatus.denied, .restricted, .authorizedAlways, .authorizedWhenInUse] {
            XCTAssertFalse(HomeMapLaunch.permitsIP(status, consent: true))
        }
    }

    @MainActor func testCityResponseAndUnusableLocations() throws {
        let json = #"{"city":"Mountain View","latitude":37.422,"longitude":-122.085}"#
        let city = try JSONDecoder().decode(HomeIPCity.self, from: Data(json.utf8))
        XCTAssertEqual(city.frame?.meters, 60_000)
        XCTAssertNil(HomeIPCity(city: "", latitude: 32, longitude: 118).frame)
        XCTAssertNil(HomeIPCity(city: "Unknown", latitude: 0, longitude: 0).frame)
        XCTAssertNil(HomeIPCity(city: "Unknown", latitude: 100, longitude: 200).frame)
    }

    @MainActor func testManualHistoryWithinOneDayAndSameRegionOnly() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        let rect = MKMapRect(x: 720, y: 850, width: 1000, height: 2000)
        let history = HomeMapHistory(region: "", rect: rect, date: now)
        XCTAssertNil(history.restore(region: "A"))
        XCTAssertNil(history.restore(region: "", now: now.addingTimeInterval(86_400)))
        XCTAssertNil(history.restore(region: "", now: now.addingTimeInterval(-1)))
        defaults.set(try JSONEncoder().encode(history), forKey: HomeMapLaunch.historyKey)
        let launch = HomeMapLaunch()
        await launch.start(region: "", name: "", consent: true, defaults: defaults)
        guard case let .history(saved) = launch.opening else { return XCTFail() }
        XCTAssertEqual(saved.width, rect.width)
        XCTAssertEqual(saved.midY, rect.midY)
    }

    @MainActor func testHorizontalWidthAndUnobstructedCenter() {
        let size = CGSize(width: 390, height: 800)
        for latitude in [23.0, 39.9, 50.0] {
            let center = CLLocationCoordinate2D(latitude: latitude, longitude: 110)
            let frame = HomeMapFrame(center: center, meters: 50_000)
            let rect = frame.rect(size: size, bottom: 160)
            XCTAssertEqual(rect.width * MKMetersPerMapPointAtLatitude(latitude), 50_000, accuracy: 1)
            let y = (MKMapPoint(center).y - rect.minY) * size.height / rect.height
            XCTAssertEqual(y, (68 + 800 - 160 - 24) / 2, accuracy: 0.01)
        }
    }

    @MainActor func testAutomaticCameraDoesNotFilterOrOverrideUserPan() {
        let viewport = HomeMapViewport()
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        var input = HomeMapBrowse(groups: [], focus: nil, mode: .explore, satellite: false, location: nil,
                                  reset: 0, select: { _ in }, choose: { _ in },
                                  updateArea: { _ in XCTFail() }, closePreview: {})
        let center = CLLocationCoordinate2D(latitude: 32, longitude: 118)
        input.opening = .nearby(.init(center: center, meters: 50_000))
        viewport.update(map, input: input, animated: false)
        viewport.moved(map, input: input)
        XCTAssertEqual(map.visibleMapRect.width * MKMetersPerMapPointAtLatitude(32), 50_000, accuracy: 500)
        let late = HomeMapViewport()
        late.beganPan()
        map.setCenter(.init(latitude: 38, longitude: 118), animated: false)
        late.update(map, input: input, animated: false)
        XCTAssertEqual(map.centerCoordinate.latitude, 38, accuracy: 0.01)
    }
}
