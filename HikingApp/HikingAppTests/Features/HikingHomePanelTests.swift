import MapKit
import SwiftUI
import XCTest
@testable import HikingApp

nonisolated final class HikingHomePanelTests: XCTestCase {
    @MainActor func testContinuousPanLoadsOnlyFinalWindow() async throws {
        let rect = HomeMapFrame(center: .init(latitude: 31.3, longitude: 120.6), meters: 8000)
            .rect(size: CGSize(width: 390, height: 810), bottom: 0)
        var pending: Task<Void, Never>?
        var loaded = [String]()
        var last = ""
        for i in 0..<30 {
            let key = HomeWindow(rect: rect.offsetBy(dx: Double(i) * rect.width, dy: 0),
                                 distance: .all, layer: .mixed).key
            guard key != last else { continue }
            last = key
            pending?.cancel()
            pending = Task { @MainActor in
                await HomeWindow.afterMovement(dragging: true) { loaded.append(key) }
            }
            try await Task.sleep(for: .milliseconds(12))
        }
        await pending?.value
        XCTAssertEqual(loaded, [last])
    }

    @MainActor func testWindowKeysAndZoom() {
        let rect = HomeMapFrame(center: .init(latitude: 31.3, longitude: 120.6), meters: 8000)
            .rect(size: CGSize(width: 390, height: 810), bottom: 0)
        let local = HomeWindow(rect: rect, distance: .all, layer: .mixed)
        XCTAssertEqual(local.query["markers"], "direct")
        XCTAssertEqual(local.key, HomeWindow(rect: rect.offsetBy(dx: 1, dy: 1), distance: .all, layer: .mixed).key)
        XCTAssertNotEqual(local.key, HomeWindow(rect: rect, distance: .short, layer: .mixed).key)
        XCTAssertNotEqual(local.key, HomeWindow(rect: rect, distance: .all, layer: .routes).key)
        XCTAssertEqual(HomeWindow(rect: .world, distance: .all, layer: .mixed).query["markers"], "direct")
    }

    @MainActor func testFirstMapLayoutDoesNotBuildResults() async throws {
        let counts = try await layout(.map)
        XCTAssertGreaterThan(counts.headers, 0)
        XCTAssertEqual(counts.results, 0)
    }

    @MainActor func testPreviewAndListBuildResults() async throws {
        for stop in [HomePanelStop.preview, .list] {
            let counts = try await layout(stop)
            XCTAssertGreaterThan(counts.results, 0, "Missing results at \(stop)")
        }
    }

    @MainActor func testPanelSnapsWithinItsOwnRange() {
        let stops = HomePanelStops(height: 800, header: 128)
        XCTAssertEqual(stops.destination(start: 0, release: 25, projected: 25), 0)
        XCTAssertEqual(stops.destination(start: 0, release: 160, projected: 270), stops.preview)
        XCTAssertEqual(stops.destination(start: stops.preview, release: 500, projected: 1_100), stops.list)
        XCTAssertEqual(stops.destination(start: stops.list, release: 100, projected: -30), 0)
    }

    @MainActor func testHeaderPullIgnoresListOffsetAndDeceleration() {
        let motion = HomeListMotion()
        for phase in [ScrollPhase.idle, .decelerating] {
            motion.update(phase, offset: 180)
            let header = HomePanelStart(origin: .header, stop: .list, canPull: motion.canPull)
            let content = HomePanelStart(origin: .content, stop: .list, canPull: motion.canPull)
            XCTAssertTrue(header.movesPanel(x: 0, y: 60))
            XCTAssertFalse(header.movesPanel(x: 0, y: -60))
            XCTAssertFalse(header.movesPanel(x: 60, y: 5))
            XCTAssertFalse(content.movesPanel(x: 0, y: 60))
        }
    }

    @MainActor func testContinuousPullSpendsListOffsetBeforeMovingPanel() throws {
        var handoff = HomeListHandoff(initialOffset: 140)
        XCTAssertNil(handoff.translation(-90))
        XCTAssertNil(handoff.translation(120))
        XCTAssertNil(handoff.translation(140))
        XCTAssertEqual(handoff.translation(141), 1)
        XCTAssertEqual(handoff.translation(240), 100)
        XCTAssertEqual(handoff.translation(140), 0)
        XCTAssertEqual(handoff.translation(100), -40)
        let drag = HomePanelDrag(start: 600, initialOffset: 0, scrolls: true)
        let reverse = drag.resolve(translation: try XCTUnwrap(handoff.translation(60)), limit: 600)
        XCTAssertEqual(reverse.travel, 600)
        XCTAssertEqual(reverse.offset, 80)
    }

    @MainActor func testFastFlickCanSkipPreviewOnlyAfterDeliberateTravel() {
        let stops = HomePanelStops(height: 800, header: 100)
        XCTAssertEqual(stops.destination(start: 700, release: 650, projected: 380, velocity: 1500), 0)
        XCTAssertEqual(stops.destination(start: 700, release: 650, projected: 440, velocity: 1167), stops.preview)
        XCTAssertEqual(stops.destination(start: 700, release: 697, projected: 160, velocity: 3000), stops.preview)
        XCTAssertEqual(stops.destination(start: 0, release: 50, projected: 320, velocity: -1500), stops.list)
        var residual = HomeListHandoff(initialOffset: -2)
        XCTAssertEqual(residual.translation(12), 12)
    }

    @MainActor func testExpansionHandsRemainingTravelToListAndCanReverse() {
        let drag = HomePanelDrag(start: 300, initialOffset: 40, scrolls: true)
        let expanded = drag.resolve(translation: -410, limit: 600)
        XCTAssertEqual(expanded.travel, 600)
        XCTAssertEqual(expanded.offset, 150)
        let reversed = drag.resolve(translation: -250, limit: 600)
        XCTAssertEqual(reversed.travel, 550)
        XCTAssertEqual(reversed.offset, 40)
    }

    @MainActor func testInterruptedHeaderStartsAtVisiblePositionAndResistsPastMap() {
        let drag = HomePanelDrag(start: 425, initialOffset: 120, scrolls: false)
        XCTAssertEqual(drag.resolve(translation: 15, limit: 600).travel, 410)
        XCTAssertEqual(drag.resolve(translation: -250, limit: 600).offset, 120)
        XCTAssertEqual(drag.resolve(translation: 475, limit: 600).travel, -20)
        XCTAssertEqual(drag.resolve(translation: 800, limit: 600).travel, -52)
        XCTAssertEqual(HomePanelDrag.springVelocity(speed: -600, remaining: -200), 3)
        XCTAssertEqual(HomePanelDrag.springVelocity(speed: 900, remaining: 10), 4)
        XCTAssertEqual(HomePanelDrag.springVelocity(speed: 900, remaining: 0), 0)
    }

    @MainActor func testResidualOffsetAfterBounceAllowsNextPullOnlyAtRest() {
        let motion = HomeListMotion()
        motion.update(.decelerating, offset: -2.67)
        XCTAssertFalse(motion.canPull)
        motion.update(.idle, offset: -2.67)
        XCTAssertTrue(motion.canPull)
        motion.update(.tracking, offset: -2.67)
        XCTAssertTrue(motion.canPull)
        motion.update(.idle, offset: 2.67)
        XCTAssertFalse(motion.canPull)
    }

    @MainActor func testPreviewPrioritizesPanelAndLeavesPhotosHorizontal() {
        let start = HomePanelStart(origin: .content, stop: .preview, canPull: false)
        XCTAssertTrue(start.movesPanel(x: 1, y: -20))
        XCTAssertTrue(start.movesPanel(x: 1, y: 20))
        XCTAssertFalse(start.movesPanel(x: -20, y: 1))
        let stops = HomePanelStops(height: 800, header: 128)
        XCTAssertEqual(stops.destination(start: 0, release: 60, projected: 990), stops.preview)
        XCTAssertEqual(stops.destination(start: stops.preview, release: 740, projected: 990), stops.list)
    }

    @MainActor private func layout(_ stop: HomePanelStop) async throws -> (headers: Int, results: Int) {
        var headers = 0
        var results = 0
        let panel = HikingHomePanel(stop: .constant(stop)) { _ in
            Color.clear
        } header: {
            let _ = headers += 1
            Text("搜索")
        } results: {
            let _ = results += 1
            HikingHomeResultList {
                Text("线路")
            }
        }
        let host = PanelTestHost(rootView: panel)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        for _ in 0..<100 where !host.appeared {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(host.appeared)
        return (headers, results)
    }
}

private final class PanelTestHost<Content: View>: UIHostingController<Content> {
    private(set) var appeared = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        appeared = true
    }
}

extension HikingHomePanelTests {
    @MainActor func testSearchRouteCardFitsPhoneWithOnlyDistance() throws {
        let json = """
        {"id":"r","versionId":"v","versionNo":1,"title":"武功山反穿","difficulty":"hard",
         "coverage":"complete","distanceM":22800}
        """
        let route = try JSONDecoder().decode(HikingPublishedRoute.self, from: Data(json.utf8))
        let card = Button {} label: {
            SearchRouteCard(route: route, term: "武功山")
        }
        .buttonStyle(.plain)
        .frame(width: 370)
        .environment(\.dynamicTypeSize, .large)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.uiImage)
        XCTAssertLessThan(image.size.height, 105)
        XCTAssertGreaterThanOrEqual(image.size.height, 76)
        let preview = XCTAttachment(image: image)
        preview.name = "武功山反穿"
        preview.lifetime = .keepAlways
        add(preview)
    }

    @MainActor func testPlaceAndRoutePreviewFitPhoneDrawer() throws {
        let base = try XCTUnwrap(URL(string: "https://example.invalid"))
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: base,
                                     keychainService: "Hiking.HomeLayoutTests")
        let api = DestinationAPI(baseURL: base, accountID: nil, tokens: auth)
        let json = """
        {"id":"p","name":"大蜀山国家森林公园","aliases":[],"regionCode":"A","status":"published",
         "revision":1,"publishedRouteCount":3,"centerLon":117,"centerLat":31}
        """
        let place = try JSONDecoder().decode(HikingDestination.self, from: Data(json.utf8))
        let routes = try (1...3).map { id in
            let data = """
            {"id":"r\(id)","versionId":"v\(id)","versionNo":1,"title":"森林环线","difficulty":"easy",
             "coverage":"complete","distanceM":800,"destinationId":"p",
             "geometry":{"type":"LineString","coordinates":[[117,31],[117.1,31.1]]}}
            """
            return try JSONDecoder().decode(HikingPublishedRoute.self, from: Data(data.utf8))
        }
        var withPhoto = routes[0]
        withPhoto.photos = [.init(fileId: UUID(), thumbnailFileId: UUID())]
        typealias Point = HikingOfflineWaypoints.Waypoint
        let photo = Point.Photo(fileId: UUID(), thumbnailFileId: UUID())
        let points = [0.0, 0.0001, 0.01].map { offset in
            Point(id: UUID(), name: "标记", lon: 117 + offset, lat: 31, category: "photo",
                  description: nil, photos: [photo])
        }
        let unnamed = Point(id: UUID(), name: "标注点", lon: 117.0005, lat: 31, category: "note",
                            description: nil, photos: [photo])
        XCTAssertEqual(unnamed.homeMarkerTitle, L10n.ui("地点照片"))
        XCTAssertEqual(points[0].homeMarkerTitle, "标记")
        let data3D = #"{"type":"LineString","coordinates":[[117,31,100],[117.001,31,120]]}"#
        let geometry = try JSONDecoder().decode(HikingGeometry.self, from: Data(data3D.utf8))
        let path = HikingReferencePath(lines: geometry.lines)
        let mileage = try XCTUnwrap(path.waypointMileage(at: try XCTUnwrap(unnamed.location)))
        XCTAssertEqual(mileage, 48, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(geometry.trackAltitude(at: mileage)), 110, accuracy: 0.2)
        XCTAssertNil(withPhoto.geometry?.trackAltitude(at: mileage))
        withPhoto.waypoints = points
        withPhoto.elevationProfile = [[.init(distanceM: 0, altitudeM: 30), .init(distanceM: 100, altitudeM: 50)],
                                      [.init(distanceM: 200, altitudeM: 90)]]
        XCTAssertEqual(withPhoto.altitude(atMileage: 50), 40)
        XCTAssertNil(withPhoto.altitude(atMileage: 150))
        XCTAssertNil(withPhoto.altitude(atMileage: nil))
        let group = PublicRouteStops(route: withPhoto, points: [points[0], points[2]])
        let single = PublicRouteStops(route: withPhoto, points: [points[0]])
        XCTAssertTrue(group.isCluster)
        XCTAssertFalse(single.isCluster)
        let gallery = try XCTUnwrap(single.previewGallery)
        XCTAssertEqual(gallery.photos.count, 2)
        XCTAssertEqual(gallery.start, 1)
        XCTAssertEqual(gallery.photos[gallery.start].id, photo.id)
        XCTAssertNil(group.previewGallery)
        let next = Point.Photo(fileId: UUID(), thumbnailFileId: UUID())
        var fullRoute = withPhoto
        fullRoute.photos = [try XCTUnwrap(withPhoto.photos?.first), photo, next]
        let middle = try XCTUnwrap(PublicRouteStops(route: fullRoute, points: [points[0]]).previewGallery)
        XCTAssertEqual(middle.start, 1)
        XCTAssertEqual(middle.photos[middle.start - 1].id, gallery.photos[0].id)
        XCTAssertEqual(middle.photos[middle.start + 1].id, next.id)
        XCTAssertEqual(group.detailPoints.map(\.id), [points[0].id, points[2].id])
        let cards = [
            AnyView(HikingHomeRoutePreview(api: api, routes: [withPhoto], selection: .constant(withPhoto.id),
                                           open: { _ in }, place: nil, openPlace: { _ in })),
            AnyView(HikingHomePlaceCard(api: api, place: place, routes: routes, region: "合肥",
                                        preview: true, navigate: { _ in }, focus: { _ in })),
            AnyView(HikingHomeRoutePreview(api: api, routes: routes, selection: .constant("r1"),
                                           open: { _ in }, place: place, openPlace: { _ in }))
        ]
        let expanded = HikingHomeRoutePreview(api: api, routes: [withPhoto], selection: .constant(withPhoto.id),
                                              open: { _ in }, place: nil, openPlace: { _ in }, stops: single)
        let proposal = CGSize(width: 390, height: 800)
        let compactHeight = UIHostingController(rootView: cards[0]).sizeThatFits(in: proposal).height
        let expandedHeight = UIHostingController(rootView: expanded).sizeThatFits(in: proposal).height
        XCTAssertLessThan(compactHeight, 180)
        XCTAssertGreaterThan(expandedHeight, compactHeight + 120)
        for card in cards {
            let host = UIHostingController(rootView: card)
            let size = host.sizeThatFits(in: CGSize(width: 390, height: 800))
            XCTAssertGreaterThan(size.height, 90)
            XCTAssertLessThan(size.height, 420)
            XCTAssertLessThanOrEqual(size.width, 391)
        }
    }
}

extension HikingHomePanelTests {
    @MainActor func testSearchKeyboardAndContentPanOwnership() {
        let search = HomeSearchSession()
        search.keyboardVisible = true
        XCTAssertTrue(search.start(from: .header).movesPanel(x: 1, y: 70))
        XCTAssertFalse(search.start(from: .content).movesPanel(x: 1, y: 70))
        search.keyboardVisible = false
        search.motion.update(.idle, offset: 120)
        XCTAssertTrue(search.start(from: .header).movesPanel(x: 1, y: 70))
        XCTAssertFalse(search.start(from: .content).movesPanel(x: 1, y: 70))
        search.motion.update(.idle, offset: 0)
        XCTAssertTrue(search.start(from: .content).movesPanel(x: 1, y: 70))
        search.submit()
        XCTAssertFalse(search.focused)
        XCTAssertEqual(search.stop, .list)
        XCTAssertFalse(search.start(from: .content).movesPanel(x: 1, y: -70))
        search.stop = .preview
        XCTAssertTrue(search.start(from: .content).movesPanel(x: 1, y: -70))
        XCTAssertFalse(search.start(from: .header).movesPanel(x: 70, y: 1))
    }
}

extension HikingHomePanelTests {
    @MainActor func testSearchBarMovesWithDrawerAndReturnsToEditing() async throws {
        let base = try XCTUnwrap(URL(string: "https://example.invalid"))
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: base,
                                     keychainService: "Hiking.HomeLayoutTests")
        let api = DestinationAPI(baseURL: base, accountID: nil, tokens: auth, cloudAllowed: { false })
        let session = HomeSearchSession()
        session.focused = false
        let search = HomeSearchDrawer(session: session, api: api, region: "", close: {}, showPlace: { _ in },
                                      openDetail: { _ in }, showLocation: { _ in })
        let panel = HikingHomePanel(stop: .constant(.map), search: search) { _ in
            Color.green
        } header: {
            Text("首页")
        } results: {
            Text("首页结果")
        }
        let host = PanelTestHost(rootView: panel)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        func findBar(_ view: UIView) -> UISearchBar? {
            if let bar = view as? UISearchBar { return bar }
            for child in view.subviews {
                if let bar = findBar(child) { return bar }
            }
            return nil
        }
        for _ in 0..<100 where !host.appeared { try await Task.sleep(for: .milliseconds(10)) }
        let bar = try XCTUnwrap(findBar(host.view))
        func barY() -> CGFloat { bar.convert(bar.bounds, to: window).midY }
        let top = barY()
        bar.delegate?.searchBar?(bar, textDidChange: "武功山")
        bar.delegate?.searchBarSearchButtonClicked?(bar)
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertEqual(session.stop, .list)
        XCTAssertEqual(barY(), top, accuracy: 3)
        session.stop = .preview
        try await Task.sleep(for: .milliseconds(650))
        let middle = barY()
        XCTAssertGreaterThan(middle, top + window.bounds.height * 0.25)
        session.stop = .map
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertGreaterThan(barY(), middle)
        XCTAssertLessThan(barY(), window.bounds.height)
        let headerOnly = barY()
        let json = """
        {"id":"r","versionId":"v","versionNo":1,"title":"武功山反穿","difficulty":"hard",
         "coverage":"complete","distanceM":22800,"geometry":{"type":"LineString","coordinates":[[117,31],[117.01,31.01]]}}
        """
        let route = try JSONDecoder().decode(HikingPublishedRoute.self, from: Data(json.utf8))
        session.select(HomeExploreGroup(place: nil, routes: [route]))
        try await Task.sleep(for: .milliseconds(650))
        let withCard = barY()
        XCTAssertLessThan(withCard, headerOnly - 40)
        let frameID = session.frameID
        session.stop = .preview
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertEqual(barY(), middle, accuracy: 3)
        XCTAssertEqual(session.selected?.id, route.id)
        session.stop = .map
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertEqual(barY(), withCard, accuracy: 3)
        XCTAssertEqual(session.frameID, frameID)
        bar.delegate?.searchBarTextDidBeginEditing?(bar)
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertEqual(session.stop, .list)
        XCTAssertEqual(session.term, "武功山")
        XCTAssertEqual(barY(), top, accuracy: 3)
    }
}

extension HikingHomePanelTests {
    @MainActor func testClusterMenuUsesOnlyUncoveredMapInBrowseAndSearch() async throws {
        let base = try XCTUnwrap(URL(string: "https://example.invalid"))
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: base,
                                     keychainService: "Hiking.HomeLayoutTests")
        let api = DestinationAPI(baseURL: base, accountID: nil, tokens: auth, cloudAllowed: { false })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let choices = try ["武功山正穿（沈子村-龙山村）", "沈明线一日速穿 2026-09-19"].enumerated().map { i, title in
            let data = """
            {"id":"r\(i)","versionId":"v\(i)","versionNo":1,"title":"\(title)","difficulty":"hard",
             "coverage":"complete","distanceM":22800}
            """
            return HomeExploreGroup(place: nil, routes: [try JSONDecoder().decode(HikingPublishedRoute.self, from: Data(data.utf8))])
        }
        for searching in [false, true] {
            for stop in [HomePanelStop.map, .preview] {
                let session = HomeSearchSession()
                session.focused = false
                session.stop = stop
                let search = HomeSearchDrawer(session: session, api: api, region: "", close: {}, showPlace: { _ in },
                                              openDetail: { _ in }, showLocation: { _ in })
                var menu = CGRect.zero
                var drawer = CGRect.zero
                var map = CGRect.zero
                let panel = HikingHomePanel(stop: .constant(stop), search: searching ? search : nil) { _ in
                    Color.teal
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { map = $0 }
                        .overlay(alignment: .top) {
                            HomeMapChoiceMenu(choices: choices, dismiss: {}, select: { _ in })
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { menu = $0 }
                        }
                } header: {
                    Text("搜索地点或线路").frame(height: 96)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { drawer = $0 }
                } results: { Text("线路列表") }
                let host = PanelTestHost(rootView: panel.preferredColorScheme(.dark))
                let window = UIWindow(windowScene: scene)
                window.rootViewController = host
                window.isHidden = false
                defer { window.isHidden = true }
                window.layoutIfNeeded()
                for _ in 0..<100 where !host.appeared { try await Task.sleep(for: .milliseconds(10)) }
                try await Task.sleep(for: .milliseconds(180))
                XCTAssertGreaterThan(menu.height, 140)
                XCTAssertEqual(menu.minY, map.minY, accuracy: 1)
                XCTAssertEqual(menu.maxY, drawer.minY - 26, accuracy: 1)
                XCTAssertEqual(menu.midX, map.midX, accuracy: 1)
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "Cluster-\(searching)-\(stop)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }
}

extension HikingHomePanelTests {
    @MainActor func testPrefetchBeforeEndOfResultsWithShortcutsBelow() async throws {
        var requests = 0
        let host = PanelTestHost(rootView: ScrollView {
            HikingHomeResultList {
                ForEach(0..<20, id: \.self) { index in
                    Color.green.frame(height: 280)
                        .background {
                            if index == 19 { HomeResultsPageTrigger(enabled: true) { requests += 1 } }
                        }
                }
                Color.gray.frame(height: 1200)
            }
        })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        for _ in 0..<100 where !host.appeared { try await Task.sleep(for: .milliseconds(10)) }
        func findScroll(_ view: UIView) -> UIScrollView? {
            if let scroll = view as? UIScrollView { return scroll }
            for child in view.subviews {
                if let scroll = findScroll(child) { return scroll }
            }
            return nil
        }
        let scroll = try XCTUnwrap(findScroll(host.view))
        XCTAssertEqual(requests, 0)
        let footerY: CGFloat = 16 + 20 * (280 + 24)
        scroll.contentOffset.y = footerY - scroll.bounds.height - 150
        for _ in 0..<100 where requests == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(requests, 1)
        scroll.contentOffset.y += 160
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(requests, 1)
    }
}
