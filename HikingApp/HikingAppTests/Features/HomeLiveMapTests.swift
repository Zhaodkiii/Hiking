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

extension HomeLiveMapTests {
    @MainActor private func route(_ id: String, coordinates: String = "[[[117,31],[117.01,31.01]]]") throws -> HikingPublishedRoute {
        let json = """
        {"id":"\(id)","versionId":"\(id)1","versionNo":1,"title":"线路","difficulty":"easy",
         "coverage":"complete","distanceM":800,"geometry":{"type":"MultiLineString","coordinates":\(coordinates)}}
        """
        return try JSONDecoder().decode(HikingPublishedRoute.self, from: Data(json.utf8))
    }

    @MainActor func testOnlyFocusedRouteLoadsDetailAndRejectsWrongVersion() async throws {
        let a = try route("a"), b = try route("b")
        XCTAssertNil(LiveRouteDetail.focus(in: [a, b], selectedID: nil, standalone: false))
        XCTAssertNil(LiveRouteDetail.focus(in: [a], selectedID: nil, standalone: false))
        XCTAssertEqual(LiveRouteDetail.focus(in: [a], selectedID: nil, standalone: true)?.versionId, "a1")
        XCTAssertEqual(LiveRouteDetail.focus(in: [a, b], selectedID: "b1", standalone: false)?.versionId, "b1")
        XCTAssertNil(LiveRouteDetail.focus(in: [b], selectedID: "a1", standalone: false))
        do {
            _ = try await LiveRouteDetail.prepare(a, for: b)
            XCTFail("A late result for A must never replace B")
        } catch DestinationAPIError.response {}
    }

    @MainActor func testPrecisionUpgradePreservesCameraSegmentsAndRestoresOverview() async throws {
        let routes = [try route("a"), try route("b")]
        let full = try route("a", coordinates: """
        [[[117,31],[117.001,31.002],[117.002,31.002]],
         [[117.003,31.004],[117.004,31.006],[117.005,31.008],[117.009,31.009]]]
        """)
        let detail = try await LiveRouteDetail.prepare(full, for: routes[0])
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let layer = LiveAvatarLayer(load: { _ in nil })
        let home = HomeMapBrowse(groups: [], focus: "place", live: true, satellite: false, location: nil,
                                 reset: 0, select: { _ in }, choose: { _ in }, updateArea: { _ in }, closePreview: {})
        func model(_ id: String?, _ detail: LiveRouteDetail? = nil) -> HikingLiveMapSurface {
            HikingLiveMapSurface(layer: layer, people: [], destination: nil, routes: routes, areas: [], places: [],
                                 now: Date(), selectedID: .constant(id), showCards: true, showTracks: true,
                                 mode: .terrain, location: nil, recenter: 0, reduceMotion: true, home: home, detail: detail)
        }
        let coordinator = model(nil).makeCoordinator()
        func counts() -> [Int] { map.overlays.compactMap { ($0 as? MKPolyline)?.pointCount }.sorted() }
        coordinator.update(map, model: model(nil))
        XCTAssertEqual(counts(), [2, 2, 2, 2])
        coordinator.update(map, model: model("a1"))
        XCTAssertEqual(counts(), [2, 2, 2])
        map.setRegion(.init(center: .init(latitude: 31, longitude: 117),
                            latitudinalMeters: 400, longitudinalMeters: 400), animated: false)
        let before = map.visibleMapRect
        coordinator.update(map, model: model("a1", detail))
        // One muted preview plus separate casing and stroke for each GPS segment.
        XCTAssertEqual(counts(), [2, 3, 3, 4, 4])
        XCTAssertEqual(map.visibleMapRect.width, before.width, accuracy: 1)
        XCTAssertEqual(map.visibleMapRect.midY, before.midY, accuracy: 1)
        let end = try XCTUnwrap(map.annotations.first { $0.title == "终点" })
        XCTAssertEqual(end.coordinate.longitude, try XCTUnwrap(detail.lines.last?.last).longitude, accuracy: 0.000001)
        coordinator.update(map, model: model("b1"))
        XCTAssertEqual(counts(), [2, 2, 2])
        coordinator.update(map, model: model(nil))
        XCTAssertEqual(counts(), [2, 2, 2, 2])
        XCTAssertFalse(map.annotations.contains { $0.title == "起点" })
    }
}
