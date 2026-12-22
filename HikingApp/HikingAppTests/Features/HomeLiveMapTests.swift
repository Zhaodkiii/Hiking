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

extension HomeLiveMapTests {
    @MainActor func testSearchPanIsExplicitAndCancelRestoresBrowseCamera() throws {
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        map.setRegion(.init(center: .init(latitude: 35, longitude: 110),
                            latitudinalMeters: 7500, longitudinalMeters: 7500), animated: false)
        let original = map.visibleMapRect
        let viewport = HomeMapViewport()
        let browse = HomeMapBrowse(groups: [], focus: nil, live: false, satellite: false,
                                   location: nil, reset: 0, select: { _ in }, choose: { _ in },
                                   updateArea: { _ in XCTFail("Search changed browse area") }, closePreview: {})
        let search = HomeSearchSession()
        search.query = "山"
        search.routes.items = [try route("a")]
        search.places.loading = false
        search.routes.loading = false
        let input = HomeMapBrowse(groups: search.groups, focus: nil, live: false, satellite: false,
                                  location: nil, reset: 0, select: search.select, choose: { _ in },
                                  updateArea: { _ in XCTFail("Search changed browse area") }, closePreview: {},
                                  bottom: 460, search: search)
        viewport.update(map, input: browse, animated: false)
        viewport.update(map, input: input, animated: false)
        XCTAssertEqual(map.visibleMapRect.midY, original.midY, accuracy: 1)
        search.submit()
        viewport.update(map, input: input, animated: false)
        XCTAssertEqual(map.visibleMapRect.midX, original.midX, accuracy: 1)
        XCTAssertEqual(map.visibleMapRect.midY, original.midY, accuracy: 1)
        XCTAssertEqual(map.visibleMapRect.width, original.width, accuracy: 1)
        search.stop = .preview
        viewport.update(map, input: input, animated: false)
        let point = try XCTUnwrap(search.routes.items.first?.homeStart)
        let position = map.convert(point, toPointTo: map)
        XCTAssertTrue((0...384).contains(position.y))
        viewport.beganPan()
        map.setRegion(.init(center: .init(latitude: 29, longitude: 116),
                            latitudinalMeters: 5000, longitudinalMeters: 5000), animated: false)
        viewport.moved(map, input: input)
        XCTAssertEqual(search.visibleRoutes.count, 1)
        let rect = try XCTUnwrap(search.pendingArea?(input.bottom))
        XCTAssertLessThan(rect.height, map.visibleMapRect.height)
        search.setArea(rect)
        XCTAssertTrue(search.visibleRoutes.isEmpty)
        viewport.update(map, input: browse, animated: false)
        viewport.moved(map, input: browse)
        XCTAssertEqual(map.visibleMapRect.midY, original.midY, accuracy: original.height * 0.01)
        XCTAssertEqual(map.visibleMapRect.width, original.width, accuracy: original.width * 0.01)
    }

    @MainActor func testSearchScopePreviewAndAreaKeepListAndMapInSync() throws {
        let search = HomeSearchSession()
        search.query = "  山  "
        let place = """
        {"id":"p","name":"山","aliases":[],"regionCode":"A","status":"published","revision":1,
         "publishedRouteCount":1,"centerLon":117,"centerLat":31}
        """
        search.places.items = [try JSONDecoder().decode(HikingDestination.self, from: Data(place.utf8))]
        search.routes.items = [try route("a"), try route("b", coordinates: "[[[113,29],[114,30]]]")]
        search.submit()
        XCTAssertEqual(search.stop, .list)
        XCTAssertEqual(search.groups.map { $0.id }, ["place-p", "a", "b"])
        search.scope = .routes
        search.select(try XCTUnwrap(search.groups.first))
        XCTAssertEqual(search.stop, .map)
        XCTAssertEqual(search.selected?.id, "a")
        search.scope = .places
        XCTAssertNil(search.selected)
        XCTAssertEqual(search.groups.map { $0.id }, ["place-p"])
        search.scope = .all
        let center = MKMapPoint(try XCTUnwrap(search.routes.items.first?.homeStart))
        search.setArea(MKMapRect(x: center.x - 500, y: center.y - 500, width: 1000, height: 1000))
        XCTAssertEqual(search.groups.map { $0.id }, ["place-p", "a"])
        search.setArea(nil)
        XCTAssertEqual(search.groups.count, 3)
        XCTAssertEqual(search.term, "山")
        let old = search.routes
        search.query = "湖"
        XCTAssertFalse(search.routes === old)
        XCTAssertTrue(search.groups.isEmpty)
    }
}

extension HomeLiveMapTests {
    @MainActor func testSearchDrawerKeepsRouteCameraAndReadsCurrentVisibleArea() throws {
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let viewport = HomeMapViewport()
        let search = HomeSearchSession()
        search.query = "山"
        search.routes.items = [try route("a"), try route("b", coordinates: "[[[116,30],[116.01,30.01]]]")]
        search.routes.loading = false
        search.places.loading = false
        search.submit()
        search.stop = .preview
        var input = HomeMapBrowse(groups: search.groups, focus: nil, live: false, satellite: false,
                                  location: nil, reset: 0, select: search.select, choose: { _ in },
                                  updateArea: { _ in XCTFail() }, closePreview: {}, bottom: 460, search: search)
        viewport.update(map, input: input, animated: false)
        let overview = map.visibleMapRect
        XCTAssertFalse(map.annotations.compactMap { $0 as? HomeMarker }.isEmpty)
        search.select(try XCTUnwrap(input.groups.first))
        input.bottom = search.collapsedHeight
        viewport.update(map, input: input, animated: false)
        let focused = map.visibleMapRect
        XCTAssertLessThan(focused.width, overview.width)
        search.stop = .preview
        input.bottom = 460
        viewport.update(map, input: input, animated: false)
        XCTAssertEqual(map.visibleMapRect.width, focused.width, accuracy: 1)
        XCTAssertEqual(map.visibleMapRect.midY, focused.midY, accuracy: 1)
        viewport.beganPan()
        map.setRegion(.init(center: .init(latitude: 31.1, longitude: 117.1),
                            latitudinalMeters: 2700, longitudinalMeters: 2700), animated: false)
        viewport.moved(map, input: input)
        let manual = map.visibleMapRect
        let partial = try XCTUnwrap(search.pendingArea?(input.bottom))
        for stop in [HomePanelStop.list, .preview, .map] {
            search.stop = stop
            input.bottom = stop == .map ? search.collapsedHeight : 460
            viewport.update(map, input: input, animated: false)
            viewport.moved(map, input: input)
            XCTAssertEqual(search.selected?.id, "a")
            XCTAssertTrue(map.annotations.compactMap { $0 as? HomeMarker }.isEmpty)
            XCTAssertEqual(map.visibleMapRect.midX, manual.midX, accuracy: 1)
            XCTAssertEqual(map.visibleMapRect.midY, manual.midY, accuracy: 1)
            XCTAssertEqual(map.visibleMapRect.width, manual.width, accuracy: 1)
        }
        let expanded = try XCTUnwrap(search.pendingArea?(input.bottom))
        XCTAssertGreaterThan(expanded.height, partial.height)
        search.dismissPreview()
        input.bottom = 460
        viewport.update(map, input: input, animated: false)
        XCTAssertNil(search.selected)
        XCTAssertNil(search.pendingArea)
        XCTAssertEqual(map.visibleMapRect.width, overview.width, accuracy: overview.width * 0.01)
        XCTAssertFalse(map.annotations.compactMap { $0 as? HomeMarker }.isEmpty)
    }
}
