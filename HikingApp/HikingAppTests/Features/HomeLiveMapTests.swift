import MapKit
import XCTest
@testable import HikingApp

nonisolated final class HomeLiveMapTests: XCTestCase {
    @MainActor func testOnePagePerSwipeAndShortMotionStaysPut() {
        let middle = LiveCardPaging(current: 2, last: 4, stride: 350)
        XCTAssertEqual(middle.landingPage(708), 2)
        XCTAssertEqual(middle.landingPage(660), 2)
        XCTAssertEqual(middle.landingPage(2100), 3)
        XCTAssertEqual(middle.landingPage(-700), 1)
        XCTAssertEqual(LiveCardPaging(current: 0, last: 4, stride: 350).landingPage(-100), 0)
        XCTAssertEqual(LiveCardPaging(current: 4, last: 4, stride: 350).landingPage(1800), 4)
    }

    @MainActor func testRestoresOriginalRegionOnlyOnceAfterChangingRoute() {
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let viewport = HomeMapViewport()
        var updates = 0
        func input(_ focus: String?) -> HomeMapBrowse {
            HomeMapBrowse(groups: [], focus: focus, live: focus != nil, satellite: false, location: nil,
                          reset: 0, select: { _ in }, choose: { _ in }, updateArea: { _ in updates += 1 }, closePreview: {})
        }
        func center(_ latitude: Double) {
            map.setRegion(.init(center: .init(latitude: latitude, longitude: 115),
                                latitudinalMeters: 6000, longitudinalMeters: 6000), animated: false)
        }
        center(31)
        let original = map.visibleMapRect
        viewport.update(map, input: input(nil), animated: false)
        viewport.update(map, input: input("place"), animated: false)
        center(27)
        viewport.moved(map, input: input("place"))
        viewport.update(map, input: input("route"), animated: false)
        center(28)
        viewport.update(map, input: input(nil), animated: false)
        viewport.moved(map, input: input(nil))
        XCTAssertEqual(updates, 0)
        XCTAssertEqual(map.visibleMapRect.midY, original.midY, accuracy: original.height * 0.01)
        XCTAssertEqual(map.visibleMapRect.width, original.width, accuracy: original.width * 0.01)
        viewport.beganPan()
        center(30)
        viewport.moved(map, input: input(nil))
        viewport.update(map, input: input(nil), animated: false)
        XCTAssertEqual(updates, 1)
        XCTAssertEqual(map.centerCoordinate.latitude, 30, accuracy: 0.01)
    }

    @MainActor func testSingleRoutePlaceAndEmptyPlaceBothKeepPlaceIdentity() throws {
        let data = """
        {"destinations":[
        {"id":"p","name":"山","aliases":[],"regionCode":"A","status":"published","revision":1,"publishedRouteCount":1,"centerLon":117,"centerLat":31},
        {"id":"q","name":"湖","aliases":[],"regionCode":"A","status":"published","revision":1,"publishedRouteCount":0,"centerLon":115,"centerLat":27}],
        "items":[{"id":"a","versionId":"a1","versionNo":1,"title":"线路","difficulty":"easy","coverage":"complete","distanceM":800,"destinationId":"p"}]}
        """
        let page = try JSONDecoder().decode(HomeExplorePage.self, from: Data(data.utf8))
        let groups = HomeExploreGroup.make(routes: page.items, places: try XCTUnwrap(page.destinations),
                                           layer: .mixed, area: nil, distance: .all)
        let viewport = HomeMapViewport()
        let map = MKMapView()
        var selected: [String] = []
        let input = HomeMapBrowse(groups: groups, focus: nil, live: false, satellite: false, location: nil, reset: 0,
                                  select: { selected.append($0.id) }, choose: { _ in XCTFail() },
                                  updateArea: { _ in }, closePreview: {})
        for cluster in HomeMapCluster.make(groups, scale: 1) {
            viewport.select(HomeMarker(cluster), on: map, input: input, animated: false)
        }
        XCTAssertEqual(selected, ["place-p","place-q"])
    }
}
