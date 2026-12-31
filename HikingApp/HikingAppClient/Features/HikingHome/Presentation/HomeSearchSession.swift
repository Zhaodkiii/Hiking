import MapKit
import SwiftUI

enum SearchScope: String, CaseIterable {
    case all = "全部"
    case places = "地点"
    case routes = "线路"
    case regions = "区域"
}

/// A search has its own detent, results and viewport. Browsing state stays mounted underneath.
@MainActor @Observable
final class HomeSearchSession {
    var stop: HomePanelStop = .list
    var headerHeight: CGFloat = 122
    var previewHeight: CGFloat = 64
    var hasPreview: Bool { selected != nil || regionWindow != nil }
    var collapsedHeight: CGFloat { headerHeight + (hasPreview ? previewHeight : 0) }
    private(set) var regionWindow: HomeRegionWindow?

    func showRegion(_ region: HomeRegion) {
        focused = false
        resetSelection()
        regionWindow = HomeRegionWindow(region)
        stop = .map
    }

    func returnToResults() {
        regionWindow = nil
        resetSelection()
        stop = .list
    }
    var focused = true
    var keyboardVisible = false
    var motion = HomeListMotion()
    var query = "" {
        didSet {
            guard term != Self.trim(oldValue) else { return }
            places = DiscoveryResults()
            routes = DiscoveryResults()
            motion = HomeListMotion()
            regionWindow = nil
            area = nil
            resetSelection()
        }
    }
    var scope = SearchScope.all {
        didSet {
            if scope != oldValue {
                if hasPreview { stop = .list }
                regionWindow = nil
                resetSelection()
                motion = HomeListMotion()
            }
        }
    }
    private(set) var places = DiscoveryResults<HikingDestination>()
    private(set) var routes = DiscoveryResults<HikingPublishedRoute>()
    private(set) var selected: HomeExploreGroup?
    private(set) var area: MKMapRect? {
        didSet { routeMatches.removeAll() }
    }
    // Published versions are immutable. Reuse intersection checks across page loads and map redraws.
    @ObservationIgnored private var routeMatches: [String: Bool] = [:]
    // Resolve on tap so a change in drawer height or zoom cannot leave a stale crop.
    var pendingArea: ((CGFloat) -> MKMapRect?)?
    private(set) var restoreOverview = false
    private(set) var frameID = UUID()
    var term: String { Self.trim(query) }
    private static func trim(_ text: String) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
    }

    var visiblePlaces: [HikingDestination] {
        if let regionWindow { return regionWindow.places }
        guard scope != .regions && scope != .routes else { return [] }
        guard let area else { return places.items }
        return places.items.filter { place in
            guard let center = place.center else { return false }
            return area.contains(MKMapPoint(HikingCoordinates.display(center)))
        }
    }

    var visibleRoutes: [HikingPublishedRoute] {
        if let regionWindow { return regionWindow.routes }
        guard scope != .regions && scope != .places else { return [] }
        guard let area else { return routes.items }
        return routes.items.filter { route in
            if let matches = routeMatches[route.versionId] { return matches }
            let matches = HikingCoordinates.project(route.geometry?.lines ?? []).contains { line in
                line.count > 1 && MKPolyline(coordinates: line, count: line.count).intersects(area)
            }
            routeMatches[route.versionId] = matches
            return matches
        }
    }

    var groups: [HomeExploreGroup] {
        visiblePlaces.map { HomeExploreGroup(place: $0, routes: []) }
        + visibleRoutes.map { HomeExploreGroup(place: nil, routes: [$0]) }
    }

    var ready: Bool {
        (scope == .routes || !places.loading) && (scope == .places || !routes.loading)
    }

    func start(from origin: HomePanelStart.Origin) -> HomePanelStart {
        HomePanelStart(origin: origin, stop: stop, canPull: !keyboardVisible && motion.canPull)
    }

    func submit() {
        focused = false
        stop = .list
        resetSelection()
    }

    func select(_ group: HomeExploreGroup) {
        focused = false
        restoreOverview = false
        selected = group
        pendingArea = nil
        stop = .map
        frameID = UUID()
    }

    func dismissPreview() {
        resetSelection()
        restoreOverview = true
        stop = regionWindow == nil ? .preview : .map
    }

    func resetSelection() {
        restoreOverview = false
        pendingArea = nil
        selected = nil
        frameID = UUID()
    }

    func setArea(_ rect: MKMapRect?) {
        motion = HomeListMotion()
        if let regionWindow, let rect {
            selected = nil
            pendingArea = nil
            regionWindow.refresh(in: rect)
            stop = .map
            return
        }
        area = rect
        resetSelection()
        stop = .preview
    }
}
