import SwiftUI
import MapKit
import XCTest
@testable import HikingApp

nonisolated final class HomeLiveMapTests: XCTestCase {
    @MainActor func testNotificationCenterDoesNotRestartHomeRefresh() {
        var lifecycle = AppRefreshLifecycle()
        var changes = [Bool]()
        let phases: [ScenePhase] = [.inactive, .active, .inactive, .active, .inactive, .active]
        for phase in phases {
            let before = lifecycle.active
            lifecycle.update(phase)
            if before != lifecycle.active { changes.append(lifecycle.active) }
        }
        XCTAssertEqual(changes, [true])
        lifecycle.update(.background)
        XCTAssertFalse(lifecycle.active)
        lifecycle.update(.inactive)
        XCTAssertFalse(lifecycle.active)
        lifecycle.update(.active)
        XCTAssertTrue(lifecycle.active)
    }

    @MainActor func testInitialSharingOnlySetsRouteVisibilityOnce() {
        let now = Date()
        let person = LivePerson(id: "p", author: .init(id: "p", name: "访客"), area: "附近",
                                coordinate: .init(latitude: 31, longitude: 117),
                                sampledAt: now, expiresAt: now.addingTimeInterval(30))
        var visibility = LiveRouteVisibility.waiting
        XCTAssertFalse(visibility.visible)
        visibility.receive([person], now: now)
        XCTAssertFalse(visibility.visible)
        visibility.receive([], now: now)
        XCTAssertFalse(visibility.visible)
        visibility.visible = true
        visibility.receive([person], now: now)
        XCTAssertTrue(visibility.visible)

        visibility = .waiting
        visibility.receive([], now: now)
        visibility.receive([person], now: now)
        XCTAssertTrue(visibility.visible)

        visibility = .waiting
        visibility.receive([person], now: person.expiresAt)
        XCTAssertTrue(visibility.visible)
        visibility = .preview
        visibility.receive([person], now: now)
        XCTAssertFalse(visibility.visible)
        visibility = .waiting
        visibility.visible = true
        visibility.receive([person], now: now)
        XCTAssertTrue(visibility.visible)
    }

    @MainActor func testCardSnapResistsSmallDragsAndAllowsLongFlings() {
        let paging = LiveCardPaging(current: 3, last: 8, stride: 350)
        let projected: [CGFloat] = [1050, 1160, 1180, 940, 920, 2120, 330, -150, 3400]
        XCTAssertEqual(projected.map { paging.snapIndex(projected: $0) }, [3, 3, 4, 3, 2, 6, 1, 0, 8])
        for index in 0...8 {
            XCTAssertEqual(paging.snapIndex(projected: CGFloat(index) * 350), index)
        }
    }

    @MainActor func testRouteCardCenterFollowsMomentumAndReversal() {
        let offsets: [CGFloat] = [-100, 0, 174, 176, 660, 708, 1390, 2100, 350, -700]
        XCTAssertEqual(offsets.map { LiveCardPaging.centeredIndex(offset: $0, stride: 350, last: 4) },
                       [0, 0, 0, 1, 2, 2, 4, 4, 1, 0])
        XCTAssertEqual(LiveCardPaging.centeredIndex(offset: 100, stride: 0, last: 4), 0)
        XCTAssertEqual(LiveCardPaging.centeredIndex(offset: .nan, stride: 350, last: 4), 0)
    }

    @MainActor func testRestoresOriginalRegionOnlyOnceAfterChangingRoute() {
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let viewport = HomeMapViewport()
        var updates = 0
        func input(_ focus: String?) -> HomeMapBrowse {
            HomeMapBrowse(groups: [], focus: focus, mode: focus == nil ? .explore : .live, satellite: false, location: nil,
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

    @MainActor func testDirectPlaceLabelsUseFullCountAndDotsKeepTheirOwnDestination() throws {
        let json = """
        {"items":[],"destinations":[],"markers":[
        {"id":"p","name":"西湖","aliases":[],"region_code":"A","status":"published","revision":1,"published_route_count":3,"center_lon":120,"center_lat":30},
        {"id":"q","name":"龙井村","aliases":[],"region_code":"A","status":"published","revision":1,"published_route_count":1,"center_lon":120,"center_lat":30}]}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let page = try decoder.decode(HomeWindowPage.self, from: Data(json.utf8))
        let places = try XCTUnwrap(page.markers)
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        map.setRegion(.init(center: .init(latitude: 30, longitude: 120), latitudinalMeters: 8000, longitudinalMeters: 8000), animated: false)
        let groups = zip(places, [245.0, 365.0]).map { place, x in
            HomeExploreGroup(place: place, routes: [], anchor: map.convert(CGPoint(x: x, y: 400), toCoordinateFrom: map))
        }
        var updatedArea: MKMapRect?
        var selected: [String] = []
        let input = HomeMapBrowse(groups: groups, markers: places, focus: nil, mode: .explore,
                                  satellite: false, location: nil, reset: 0, select: { selected.append($0.id) },
                                  choose: { _ in XCTFail() }, updateArea: { updatedArea = $0 }, closePreview: {}, bottom: 180)
        XCTAssertEqual(input.markerGroups.count, 2)
        let pins = HomeMapPin.make(input.markerGroups, on: map)
        XCTAssertEqual(pins.map(\.id), ["place-p", "place-q"])
        guard pins.count == 2 else { return }
        XCTAssertEqual(pins[1].style, .dot)
        let viewport = HomeMapViewport()
        let view = HomePlaceMarkerView(annotation: nil, reuseIdentifier: "test")
        for pin in pins {
            let marker = HomeMarker(pin)
            view.bind(marker)
            XCTAssertEqual(view.accessibilityIdentifier, "home.marker." + pin.id)
            XCTAssertGreaterThanOrEqual(view.bounds.height, 44)
            XCTAssertTrue(view.hitTest(CGPoint(x: view.bounds.midX, y: view.bounds.midY), with: nil) === view)
        }
        viewport.update(map, input: input, animated: false)
        let initialWidth = map.visibleMapRect.width
        viewport.select(HomeMarker(pins[0]), on: map, input: input, animated: false)
        XCTAssertEqual(selected, ["place-p"])
        viewport.select(HomeMarker(pins[1]), on: map, input: input, animated: false)
        viewport.moved(map, input: input)
        XCTAssertEqual(selected, ["place-p"])
        XCTAssertLessThan(try XCTUnwrap(updatedArea).width, initialWidth)
        let expanded = try XCTUnwrap(map.annotations.compactMap { $0 as? HomeMarker }.first { $0.pin.id == "place-q" })
        guard case .label = expanded.pin.style else { return XCTFail("Tapped dot must become a label") }
        XCTAssertLessThan(map.convert(expanded.coordinate, toPointTo: map).y, map.bounds.midY)
        viewport.select(expanded, on: map, input: input, animated: false)
        XCTAssertEqual(selected, ["place-p", "place-q"])
        view.bind(HomeMarker(pins[0]))
        XCTAssertTrue(view.accessibilityLabel?.contains("3") == true)
    }

    @MainActor func testRegionalLabelsLeaveSpaceForDotsAndExpandOnZoom() throws {
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let center = CLLocationCoordinate2D(latitude: 31, longitude: 120)
        map.setRegion(.init(center: center, span: .init(latitudeDelta: 8, longitudeDelta: 5)), animated: false)
        let groups = try [355, 386, 417, 590].enumerated().map { i, y in
            let data = """
            {"id":"\(i)","name":"山","aliases":[],"regionCode":"A","status":"published","revision":1,
             "publishedRouteCount":\(i == 0 ? 8 : 1)}
            """
            let place = try JSONDecoder().decode(HikingDestination.self, from: Data(data.utf8))
            let coordinate = map.convert(CGPoint(x: 195, y: y), toCoordinateFrom: map)
            return HomeExploreGroup(place: place, routes: [], anchor: coordinate)
        }
        let pins = HomeMapPin.make(groups.reversed(), on: map)
        XCTAssertEqual(pins.filter { $0.style != .dot }.map(\.id), ["place-0", "place-3"])
        XCTAssertEqual(pins.filter { $0.style == .dot }.map(\.id), ["place-1", "place-2"])
        XCTAssertEqual(pins.map(\.id), HomeMapPin.make(groups, on: map).map(\.id))
        let preferred = HomeMapPin.make(groups, on: map, preferredID: "place-1")
        XCTAssertTrue(preferred.contains { $0.id == "place-1" && $0.style != .dot })
        XCTAssertFalse(preferred.contains { $0.id == "place-0" && $0.style != .dot })
        let rect = map.visibleMapRect
        map.setVisibleMapRect(rect.insetBy(dx: rect.width * 0.375, dy: rect.height * 0.375), animated: false)
        XCTAssertTrue(HomeMapPin.make(groups, on: map).contains { $0.id == "place-1" && $0.style != .dot })
    }

    @MainActor func testLegacyWideWindowRequestsRealPlacesWithinBounds() throws {
        let data = """
        {"items":[],"destinations":[],"clusters":[{"lon":120.1,"lat":31,"places":9},
        {"lon":120.3,"lat":31.2,"places":3},{"lon":117,"lat":30,"places":1}]}
        """
        let page = try JSONDecoder().decode(HomeWindowPage.self, from: Data(data.utf8))
        let window = HomeWindow(rect: nil, distance: .short, layer: .places)
        let requests = page.detailQueries(in: window)
        XCTAssertEqual(requests.count, 2)
        for request in requests {
            XCTAssertEqual(request["distance"], "short")
            func value(_ key: String) throws -> Int { try XCTUnwrap(request[key].flatMap(Int.init)) }
            XCTAssertLessThanOrEqual(try value("east") - value("west"), 3000)
            XCTAssertLessThanOrEqual(try value("north") - value("south"), 3000)
        }
    }

    @MainActor func testSingleRoutePlaceAndEmptyPlaceBothKeepPlaceIdentity() throws {
        let data = """
        {"destinations":[
        {"id":"p","name":"山","aliases":[],"regionCode":"A","status":"published","revision":1,"publishedRouteCount":1,"centerLon":117,"centerLat":31},
        {"id":"q","name":"湖","aliases":[],"regionCode":"A","status":"published","revision":1,"publishedRouteCount":0,"centerLon":115,"centerLat":27}],
        "items":[{"id":"a","versionId":"a1","versionNo":1,"title":"线路","difficulty":"easy","coverage":"complete","distanceM":800,"destinationId":"p"}]}
        """
        let page = try JSONDecoder().decode(HomeExplorePage.self, from: Data(data.utf8))
        let groups = HomeExploreGroup.make(routes: page.items, places: page.destinations,
                                           layer: .mixed, area: nil, distance: .all)
        let viewport = HomeMapViewport()
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        map.setRegion(.init(center: .init(latitude: 29, longitude: 116), span: .init(latitudeDelta: 12, longitudeDelta: 8)), animated: false)
        var selected: [String] = []
        let input = HomeMapBrowse(groups: groups, focus: nil, mode: .explore, satellite: false, location: nil, reset: 0,
                                  select: { selected.append($0.id) }, choose: { _ in XCTFail() },
                                  updateArea: { _ in }, closePreview: {})
        for pin in HomeMapPin.make(groups, on: map) {
            viewport.select(HomeMarker(pin), on: map, input: input, animated: false)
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

    @MainActor func testBrowsePreviewsFollowBadgesAcrossZoomPanAndFocus() throws {
        let a = try route("a")
        let b = try route("b", coordinates: "[[[117.02,31],[117.03,31.01]]]")
        let groups = HomeExploreGroup.make(routes: [a, b], places: [], layer: .routes, area: nil, distance: .all)
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let viewport = HomeMapViewport()
        func input(_ focus: String? = nil) -> HomeMapBrowse {
            HomeMapBrowse(groups: groups, focus: focus, mode: .explore, satellite: false, location: nil,
                          reset: 0, select: { _ in }, choose: { _ in }, updateArea: { _ in }, closePreview: {})
        }
        let start = try XCTUnwrap(a.homeStart)
        func frame(_ width: Double, offset: Double = 0.01) {
            let center = CLLocationCoordinate2D(latitude: start.latitude, longitude: start.longitude + offset)
            map.setRegion(.init(center: center, latitudinalMeters: width, longitudinalMeters: width), animated: false)
            viewport.moved(map, input: input())
        }
        // These two routes can each receive the first color in isolation.
        frame(1200, offset: 0)
        XCTAssertEqual(map.overlays.count, 2)
        frame(1200, offset: 0.02)
        XCTAssertEqual(map.overlays.count, 2)
        frame(5000)
        XCTAssertEqual(map.annotations.compactMap { $0 as? HomeMarker }.count, 2)
        XCTAssertEqual(viewport.previewInks.values.map { $0.1 }.sorted(), [3, 3, 5, 5])
        let originalMarkers = map.annotations.compactMap { $0 as? HomeMarker }
        let colors = originalMarkers.compactMap(\.routeColor)
        XCTAssertEqual(Set(colors).count, 2)
        let strokes = viewport.previewInks.values.filter { $0.1 == 3 }.map { $0.0 }
        XCTAssertEqual(Set(strokes), Set(colors.map { $0.withAlphaComponent(0.9) }))
        let paths = map.overlays.compactMap { $0 as? MKPolyline }
        XCTAssertEqual(paths.count, 4)
        viewport.update(map, input: input(), animated: false)
        XCTAssertTrue(paths.allSatisfy { path in map.overlays.contains { $0 === path } })
        frame(5000, offset: 0.2)
        XCTAssertTrue(originalMarkers.allSatisfy { pin in map.annotations.contains { $0 === pin } })
        XCTAssertTrue(map.overlays.isEmpty)
        frame(30000)
        XCTAssertEqual(map.annotations.compactMap { $0 as? HomeMarker }.count, 1)
        XCTAssertTrue(map.overlays.isEmpty)
        frame(5000)
        XCTAssertEqual(Set(map.annotations.compactMap { ($0 as? HomeMarker)?.routeColor }), Set(colors))
        XCTAssertEqual(map.overlays.count, 4)
        viewport.update(map, input: input("a"), animated: false)
        XCTAssertTrue(map.overlays.isEmpty)
        viewport.update(map, input: input(), animated: false)
        XCTAssertEqual(map.overlays.count, 4)
    }

    @MainActor func testMixedBrowseDrawsOnlyIndependentRouteWithoutEndpointPins() throws {
        let a = try route("a"), b = try route("b")
        let c = try route("c", coordinates: "[[[117.02,31],[117.03,31.01]]]")
        let groups = HomeExploreGroup.make(routes: [a, b, c], places: [], layer: .routes, area: nil, distance: .all)
        let home = HomeMapBrowse(groups: groups, focus: nil, mode: .explore, satellite: false, location: nil,
                                 reset: 0, select: { _ in }, choose: { _ in }, updateArea: { _ in }, closePreview: {})
        let model = HikingLiveMapSurface(layer: LiveAvatarLayer(), people: [], destination: nil,
                                         routes: [], places: [], now: Date(), selectedID: .constant(nil),
                                         showTracks: false, mode: .standard, location: nil, recenter: 0,
                                         reduceMotion: true, home: home)
        let coordinator = model.makeCoordinator()
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let start = try XCTUnwrap(c.homeStart)
        map.setRegion(.init(center: start, latitudinalMeters: 6000, longitudinalMeters: 6000), animated: false)
        coordinator.update(map, model: model)
        let markers = map.annotations.compactMap { $0 as? HomeMarker }
        XCTAssertEqual(markers.map { $0.pin.groups.count }.sorted(), [1, 2])
        XCTAssertFalse(map.annotations.contains { $0.title == (L10n.usesChinese ? "起点" : "Start") || $0.title == (L10n.usesChinese ? "终点" : "Finish") })
        let lines = map.overlays.compactMap { $0 as? MKPolyline }
        XCTAssertEqual(lines.count, 2)
        let widths = try lines.map { line in
            XCTAssertLessThan(line.points()[0].distance(to: MKMapPoint(start)), 1)
            return try XCTUnwrap(coordinator.mapView(map, rendererFor: line) as? MKPolylineRenderer).lineWidth
        }
        XCTAssertEqual(widths.sorted(), [3, 5])
    }

    @MainActor func testPhotoPinMatchesWaypointAndClearsOnUnlocatedPhoto() throws {
        var track = try route("photo")
        typealias Point = HikingOfflineWaypoints.Waypoint
        let first = Point.Photo(fileId: UUID(), thumbnailFileId: UUID())
        let second = Point.Photo(fileId: UUID(), thumbnailFileId: UUID())
        let cover = Point.Photo(fileId: UUID(), thumbnailFileId: UUID())
        track.photos = [cover, first]
        track.waypoints = [
            Point(id: UUID(), name: "山脚", lon: 117, lat: 31, category: "photo", description: nil, photos: [first]),
            Point(id: UUID(), name: "山顶", lon: 117.01, lat: 31.01, category: "photo", description: nil, photos: [second])
        ]
        XCTAssertEqual(track.homePhotos.map(\.id), [cover.id, first.id, second.id])
        var opened: UUID?
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        var model = HikingLiveMapSurface(layer: LiveAvatarLayer(), people: [], destination: nil,
                                         routes: [track], places: [], now: Date(), selectedID: .constant(track.versionId),
                                         showTracks: true, mode: .standard, location: nil, recenter: 0, reduceMotion: true,
                                         home: HomeMapBrowse(groups: [], focus: track.id, mode: .explore, satellite: false,
                                                             location: nil, reset: 0, select: { _ in }, choose: { _ in },
                                                             updateArea: { _ in }, closePreview: {}))
        let coordinator = model.makeCoordinator()
        for photo in [first, second, cover] {
            model.home.photoPin = HomePhotoPin(route: track, photo: photo) { opened = photo.id }
            coordinator.update(map, model: model)
            let pins = map.annotations.compactMap { $0 as? HomePhotoPin }
            if photo.id == cover.id {
                XCTAssertTrue(pins.isEmpty)
                continue
            }
            XCTAssertEqual(pins.map { $0.photo.id }, [photo.id])
            let point = try XCTUnwrap(track.waypoints?[photo.id == first.id ? 0 : 1].location)
            let pin = try XCTUnwrap(pins.first)
            XCTAssertLessThan(MKMapPoint(pin.coordinate).distance(to: MKMapPoint(HikingCoordinates.display(point))), 1)
            coordinator.mapView(map, didSelect: MKAnnotationView(annotation: pin, reuseIdentifier: nil))
            XCTAssertEqual(opened, photo.id)
        }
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

    @MainActor func testSharedCommunityUsesOnePersonPinAndKeepsTeamInsideCard() throws {
        let map = MKMapView()
        let layer = LiveAvatarLayer()
        let now = Date()
        let person = LivePerson(id: "p", author: .init(id: "a", name: "阿远"), area: "公园",
            coordinate: .init(latitude: 31, longitude: 117), sampledAt: now, expiresAt: now.addingTimeInterval(90),
            team: PersonTeam(planId: "t", title: "环湖", leaderName: "阿远", role: "leader",
                             count: 6, maxPeople: 10, status: "available"))
        layer.updatePeople([person, person], on: map, now: now)
        let pins = map.annotations.compactMap { $0 as? LivePersonPin }
        XCTAssertEqual(pins.count, 1)
        let pin = try XCTUnwrap(pins.first)
        XCTAssertTrue(layer.select(pin, on: map))
        XCTAssertEqual(layer.selection.first?.team, person.team)
        layer.updatePeople([], on: map, now: now)
        XCTAssertFalse(map.annotations.contains { $0 is LivePersonPin })
    }

    @MainActor func testSwitchingLiveLayersKeepsCameraAndRestoresSelection() throws {
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let layer = LiveAvatarLayer()
        let routes = [try route("a")]
        let now = Date()
        let person = LivePerson(id: "p", author: .init(id: "p", name: "队友"), area: "附近",
                                coordinate: .init(latitude: 31, longitude: 117),
                                sampledAt: now, expiresAt: now.addingTimeInterval(90))
        func model(_ tracks: Bool) -> HikingLiveMapSurface {
            HikingLiveMapSurface(layer: layer, people: [person], destination: nil, routes: routes,
                                 places: [], now: now, selectedID: .constant("a1"),
                                 showTracks: tracks, mode: .standard, location: nil, recenter: 0, reduceMotion: true, home: .channel("fixture"))
        }
        let coordinator = model(false).makeCoordinator()
        coordinator.update(map, model: model(false))
        let camera = map.visibleMapRect
        for tracks in [true, false, true] {
            coordinator.update(map, model: model(tracks))
            XCTAssertEqual(map.overlays.contains { $0 is MKPolyline }, tracks)
            XCTAssertEqual(map.annotations.contains { $0.title == (L10n.usesChinese ? "起点" : "Start") }, tracks)
            XCTAssertTrue(map.annotations.contains { $0 is LivePersonPin })
            XCTAssertEqual(map.visibleMapRect.width, camera.width, accuracy: 1)
            XCTAssertEqual(map.visibleMapRect.midY, camera.midY, accuracy: 1)
        }
    }

    @MainActor func testPrecisionUpgradePreservesCameraSegmentsAndRestoresOverview() async throws {
        let routes = [try route("a"), try route("b")]
        var full = try route("a", coordinates: """
        [[[117,31],[117.001,31.002],[117.002,31.002]],
         [[117.003,31.004],[117.004,31.006],[117.005,31.008],[117.009,31.009]]]
        """)
        let waypoint = HikingOfflineWaypoints.Waypoint(id: UUID(), name: "溪流", lon: 117.003, lat: 31.004,
            category: "view", description: "沿溪而上", photos: [.init(fileId: UUID(), thumbnailFileId: UUID())])
        let other = HikingOfflineWaypoints.Waypoint(id: UUID(), name: "山顶", lon: 117.005, lat: 31.008,
            category: "view", description: nil, photos: [.init(fileId: UUID(), thumbnailFileId: UUID())])
        full.waypoints = [waypoint, other]
        let detail = try await LiveRouteDetail.prepare(full, for: routes[0])
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let layer = LiveAvatarLayer()
        let home = HomeMapBrowse(groups: [], focus: "place", mode: .live, satellite: false, location: nil,
                                 reset: 0, select: { _ in }, choose: { _ in }, updateArea: { _ in }, closePreview: {})
        var opened: PublicRouteStops?
        func model(_ id: String?, _ detail: LiveRouteDetail? = nil) -> HikingLiveMapSurface {
            HikingLiveMapSurface(layer: layer, people: [], destination: nil, routes: routes, places: [],
                                 now: Date(), selectedID: .constant(id), showTracks: true,
                                 mode: .standard, location: nil, recenter: 0, reduceMotion: true, home: home, detail: detail, showStops: { opened = $0 })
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
        let pins = map.annotations.compactMap { $0 as? PublicRoutePin }
        let stop = try XCTUnwrap(pins.first { $0.point.id == waypoint.id })
        let stopView = try XCTUnwrap(coordinator.mapView(map, viewFor: stop))
        coordinator.mapView(map, didSelect: stopView)
        XCTAssertEqual(opened?.route.versionId, "a1")
        XCTAssertEqual(opened?.points.first?.id, waypoint.id)
        XCTAssertEqual(stop.point.description, "沿溪而上")
        XCTAssertEqual(stop.point.photos.first?.fileId, waypoint.photos.first?.fileId)
        let gallery = try XCTUnwrap(opened?.previewGallery)
        XCTAssertEqual(gallery.photos[gallery.start].id, waypoint.photos.first?.id)
        XCTAssertEqual(gallery.photos.count, 2)
        let cluster = MKClusterAnnotation(memberAnnotations: pins)
        coordinator.mapView(map, didSelect: try XCTUnwrap(coordinator.mapView(map, viewFor: cluster)))
        XCTAssertEqual(opened?.isCluster, true)
        XCTAssertNil(opened?.previewGallery)
        XCTAssertEqual(Set(try XCTUnwrap(opened).detailPoints.map(\.id)), [waypoint.id, other.id])
        // One muted preview plus separate casing and stroke for each GPS segment.
        XCTAssertEqual(counts(), [2, 3, 3, 4, 4])
        XCTAssertEqual(map.visibleMapRect.width, before.width, accuracy: 1)
        XCTAssertEqual(map.visibleMapRect.midY, before.midY, accuracy: 1)
        let end = try XCTUnwrap(map.annotations.first { $0.title == (L10n.usesChinese ? "终点" : "Finish") })
        XCTAssertEqual(end.coordinate.longitude, try XCTUnwrap(detail.lines.last?.last).longitude, accuracy: 0.000001)
        coordinator.update(map, model: model("b1"))
        XCTAssertFalse(map.annotations.contains { $0 is PublicRoutePin })
        XCTAssertEqual(counts(), [2, 2, 2])
        coordinator.update(map, model: model(nil))
        XCTAssertEqual(counts(), [2, 2, 2, 2])
        XCTAssertFalse(map.annotations.contains { $0.title == (L10n.usesChinese ? "起点" : "Start") })
    }
}

extension HomeLiveMapTests {
    @MainActor func testSearchPanIsExplicitAndCancelRestoresBrowseCamera() throws {
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        map.setRegion(.init(center: .init(latitude: 35, longitude: 110),
                            latitudinalMeters: 7500, longitudinalMeters: 7500), animated: false)
        let original = map.visibleMapRect
        let viewport = HomeMapViewport()
        let browse = HomeMapBrowse(groups: [], focus: nil, mode: .explore, satellite: false,
                                   location: nil, reset: 0, select: { _ in }, choose: { _ in },
                                   updateArea: { _ in XCTFail("Search changed browse area") }, closePreview: {})
        let search = HomeSearchSession()
        search.query = "山"
        search.routes.items = [try route("a")]
        search.places.loading = false
        search.routes.loading = false
        let input = HomeMapBrowse(groups: search.groups, focus: nil, mode: .explore, satellite: false,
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
        var input = HomeMapBrowse(groups: search.groups, focus: nil, mode: .explore, satellite: false,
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

extension HomeLiveMapTests {
    @MainActor func testPlaceTracksTapPagingAndTwoLevelCameraRestore() throws {
        let json = """
        {"id":"p","name":"牛王寨","aliases":[],"regionCode":"A","status":"published","revision":1,
         "publishedRouteCount":3,"centerLon":117.03,"centerLat":31}
        """
        let place = try JSONDecoder().decode(HikingDestination.self, from: Data(json.utf8))
        let routes = [try route("a"), try route("b", coordinates: "[[[117.03,31],[117.04,31.01]]]"),
                      try route("c", coordinates: "[[[117.06,31],[117.07,31.01]]]")]
        let group = HomeExploreGroup(place: place, routes: routes)
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let layer = LiveAvatarLayer()
        var selection: String?
        func model() -> HikingLiveMapSurface {
            let preview = HomeBrowsePreview(groups: [group], selection: selection, layer: .mixed)
            let home = HomeMapBrowse(groups: [group], focus: preview?.focusID, mode: .explore, satellite: false,
                                     location: nil, reset: 0, select: { _ in }, choose: { _ in },
                                     updateArea: { _ in XCTFail() }, closePreview: { selection = preview?.parentID },
                                     bottom: 320, preview: preview, focusRoute: { selection = $0 })
            return HikingLiveMapSurface(layer: layer, people: [], destination: preview?.group.place,
                                        routes: preview?.group.routes ?? [], places: [], now: Date(),
                                        selectedID: .constant(preview?.route?.versionId),
                                        showTracks: true, mode: .standard, location: nil, recenter: 0,
                                        reduceMotion: true, home: home)
        }
        let coordinator = model().makeCoordinator()
        map.setRegion(.init(center: .init(latitude: 31, longitude: 117),
                            latitudinalMeters: 60000, longitudinalMeters: 60000), animated: false)
        coordinator.update(map, model: model())
        let original = map.visibleMapRect
        selection = group.id
        coordinator.update(map, model: model())
        XCTAssertEqual(map.overlays.count, 6)
        let start = try XCTUnwrap(routes[1].homeStart)
        let tap = map.convert(start, toPointTo: map)
        XCTAssertTrue((0...524).contains(tap.y))
        let overview = map.visibleMapRect
        coordinator.selectTrack(at: tap, on: map)
        XCTAssertEqual(selection, "b")
        coordinator.update(map, model: model())
        XCTAssertEqual(map.overlays.count, 4)
        XCTAssertTrue(map.annotations.contains { $0.title == (L10n.usesChinese ? "起点" : "Start") })
        XCTAssertTrue(map.annotations.contains { $0.title == (L10n.usesChinese ? "终点" : "Finish") })
        XCTAssertLessThan(map.visibleMapRect.width, overview.width)
        selection = "c"
        coordinator.update(map, model: model())
        XCTAssertEqual(coordinator.model.selectedID, "c1")
        XCTAssertEqual(coordinator.model.routes.map { $0.id }, ["a", "b", "c"])
        coordinator.selectTrack(at: .zero, on: map)
        XCTAssertEqual(selection, group.id)
        coordinator.update(map, model: model())
        XCTAssertEqual(map.overlays.count, 6)
        XCTAssertEqual(map.visibleMapRect.midX, overview.midX, accuracy: 2)
        XCTAssertEqual(map.visibleMapRect.width, overview.width, accuracy: 2)
        coordinator.model.home.closePreview()
        XCTAssertNil(selection)
        coordinator.update(map, model: model())
        XCTAssertEqual(map.visibleMapRect.width, original.width, accuracy: 2)
        XCTAssertTrue(map.overlays.isEmpty)
    }

    @MainActor func testStandaloneRouteReturnsDirectlyToBrowse() throws {
        let route = try route("single")
        let group = HomeExploreGroup(place: nil, routes: [route])
        let preview = try XCTUnwrap(HomeBrowsePreview(groups: [group], selection: route.id, layer: .routes))
        XCTAssertNil(preview.parentID)
        XCTAssertEqual(preview.route?.versionId, route.versionId)
    }
}

extension HomeLiveMapTests {
    @MainActor func testLiveVisitRestoresSearchAndThenHomeCamera() {
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let viewport = HomeMapViewport()
        let session = HomeSearchSession()
        session.query = "铁山坪"
        session.stop = .list
        func update(live: Bool = false, search: HomeSearchSession? = nil) {
            let input = HomeMapBrowse(groups: [], focus: live ? "place-p" : nil, mode: live ? .live : .explore,
                                      satellite: false, location: nil, reset: 0, select: { _ in },
                                      choose: { _ in }, updateArea: { _ in XCTFail() },
                                      closePreview: {}, search: search)
            viewport.update(map, input: input, animated: false)
        }
        func move(_ meters: Double) -> MKMapRect {
            map.setRegion(.init(center: .init(latitude: 29.6, longitude: 106.7),
                                latitudinalMeters: meters, longitudinalMeters: meters), animated: false)
            return map.visibleMapRect
        }
        let home = move(80000)
        update(search: session)
        let results = move(12000)
        update(live: true)
        _ = move(2000)
        update(live: true)
        update(search: session)
        XCTAssertEqual(map.visibleMapRect.width, results.width, accuracy: 2)
        XCTAssertEqual(session.query, "铁山坪")
        XCTAssertEqual(session.stop, .list)
        update()
        XCTAssertEqual(map.visibleMapRect.width, home.width, accuracy: 2)
    }
}

extension HomeLiveMapTests {
    @MainActor func testPanRetainsOnlyOverlappingWindowWithSameFilters() {
        let rect = HomeMapFrame(center: .init(latitude: 31.8, longitude: 117.2), meters: 60000)
            .rect(size: CGSize(width: 390, height: 810), bottom: 0)
        let window = HomeWindow(rect: rect, distance: .all, layer: .mixed)
        let snapshot = HomeMapSnapshot(window: window, region: "", area: rect, items: [], places: [], markers: [])
        let pan = HomeWindow(rect: rect.offsetBy(dx: rect.width / 2, dy: 0), distance: .all, layer: .mixed)
        XCTAssertNotEqual(window.key, pan.key)
        XCTAssertTrue(snapshot.matches(pan, region: ""))
        XCTAssertTrue(snapshot.matches(HomeWindow(rect: nil, distance: .all, layer: .mixed), region: ""))
        XCTAssertFalse(snapshot.matches(pan, region: "CN-AH-HF"))
        XCTAssertFalse(snapshot.matches(HomeWindow(rect: rect, distance: .short, layer: .mixed), region: ""))
        XCTAssertFalse(snapshot.matches(HomeWindow(rect: rect, distance: .all, layer: .routes), region: ""))
        let far = HomeWindow(rect: rect.offsetBy(dx: rect.width * 4, dy: 0), distance: .all, layer: .mixed)
        XCTAssertFalse(snapshot.matches(far, region: ""))
    }

    @MainActor func testMapReusesSurvivingAnnotationAndClearsConfirmedEmptyResult() throws {
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let viewport = HomeMapViewport()
        map.setRegion(.init(center: .init(latitude: 31, longitude: 119), span: .init(latitudeDelta: 10, longitudeDelta: 8)), animated: false)
        func update(_ bins: [HikingDestination]) -> [HomeMarker] {
            let input = HomeMapBrowse(groups: [], markers: bins, focus: nil, mode: .explore,
                                      satellite: false, location: nil, reset: 0, select: { _ in },
                                      choose: { _ in }, updateArea: { _ in XCTFail() }, closePreview: {})
            viewport.update(map, input: input, animated: false)
            return map.annotations.compactMap { $0 as? HomeMarker }
        }
        func place(_ id: String, lon: Double, count: Int) throws -> HikingDestination {
            let data = """
            {"id":"\(id)","name":"西湖","aliases":[],"regionCode":"A","status":"published","revision":1,
            "publishedRouteCount":\(count),"centerLon":\(lon),"centerLat":31}
            """
            return try JSONDecoder().decode(HikingDestination.self, from: Data(data.utf8))
        }
        let first = try place("p", lon: 117.2, count: 3)
        let other = try place("q", lon: 120.6, count: 8)
        let marker = try XCTUnwrap(update([first]).first)
        let changed = try place("p", lon: 117.2, count: 5)
        XCTAssertTrue(update([other, changed]).contains { $0 === marker })
        XCTAssertEqual(marker.pin.groups.first?.place?.publishedRouteCount, 5)
        XCTAssertTrue(update([changed]).first === marker)
        XCTAssertTrue(update([]).isEmpty)
    }
}
