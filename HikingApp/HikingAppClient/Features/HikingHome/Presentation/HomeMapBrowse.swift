import MapKit
import SwiftUI

/// Inputs for the exploration layer of the shared MapKit surface.
struct HomeMapBrowse {
    let groups: [HomeExploreGroup]
    var markers: [HikingDestination] = []
    let focus: String?
    let mode: HikingMapActivity
    let satellite: Bool
    let location: HikingHomeMapLocation?
    let reset: Int
    let select: (HomeExploreGroup) -> Void
    let choose: ([HomeExploreGroup]) -> Void
    let updateArea: (MKMapRect) -> Void
    let closePreview: () -> Void
    var opening: HomeMapOpening = .pending
    var loading = false
    var bottom: CGFloat = 0
    var region: String?
    var interrupt: () -> Void = {}
    var search: HomeSearchSession? = nil
    var preview: HomeBrowsePreview? = nil
    var photoPin: HomePhotoPin? = nil
    var previewStops: ((PublicRouteStops) -> Void)? = nil
    var focusRoute: (String) -> Void = { _ in }

    var live: Bool { mode == .live }

    static func channel(_ id: String) -> Self {
        .init(groups: [], focus: id, mode: .live, satellite: false, location: nil, reset: 0,
              select: { _ in }, choose: { _ in }, updateArea: { _ in }, closePreview: {})
    }

    func handlePreviewTap(versionID: String?) {
        guard let preview else { return }
        if let versionID, let route = preview.group.routes.first(where: { $0.versionId == versionID }) {
            focusRoute(route.id)
        } else {
            closePreview()
        }
    }

    var markerGroups: [HomeExploreGroup] {
        guard let selected = search?.selected else {
            if search?.regionWindow != nil {
                // The tracks are already tappable. Do not cover a place with its own route badges.
                let parents = Set(groups.compactMap { $0.place?.center == nil ? nil : $0.place?.id })
                return groups.filter { group in
                    guard let parent = group.routes.first?.destinationId else { return true }
                    return !parents.contains(parent)
                }
            }
            guard !markers.isEmpty else { return groups }
            var ids = Set(groups.compactMap { $0.place?.id })
            return groups + markers.compactMap {
                ids.insert($0.id).inserted ? HomeExploreGroup(place: $0, routes: []) : nil
            }
        }
        // A focused route already has start/end pins.
        return selected.place == nil ? [] : [selected]
    }
}

final class HomeMarker: NSObject, MKAnnotation {
    private(set) var pin: HomeMapPin
    @objc dynamic private(set) var coordinate: CLLocationCoordinate2D
    private(set) var routeColor: UIColor?
    func update(_ next: HomeMapPin, color: UIColor?) {
        pin = next
        routeColor = color
        if coordinate.latitude != next.coordinate.latitude || coordinate.longitude != next.coordinate.longitude {
            coordinate = next.coordinate
        }
    }
    init(_ pin: HomeMapPin, routeColor: UIColor? = nil) {
        self.pin = pin
        self.coordinate = pin.coordinate
        self.routeColor = routeColor
    }
}

final class HomeMarkerView: MKAnnotationView {
    private let badge = UIButton(configuration: .filled())
    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        badge.isUserInteractionEnabled = false
        badge.isAccessibilityElement = false
        badge.layer.shadowOpacity = 0.18
        badge.layer.shadowRadius = 4
        badge.layer.shadowOffset = CGSize(width: 0, height: 2)
        addSubview(badge)
        isAccessibilityElement = true
        accessibilityTraits = .button
        displayPriority = .required
        canShowCallout = false
    }
    required init?(coder: NSCoder) { fatalError() }

    func bind(_ marker: HomeMarker) {
        annotation = marker
        let groups = marker.pin.groups
        let label = groups.count > 1 ? L10n.ui("{1} 条线路", "\(groups.count)") : (groups.first?.label ?? "")
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = .systemBackground
        config.baseForegroundColor = .label
        config.cornerStyle = .capsule
        config.contentInsets = .init(top: 6, leading: 9, bottom: 6, trailing: 10)
        config.attributedTitle = AttributedString(label, attributes: AttributeContainer().font(UIFont.boldSystemFont(ofSize: 13)))
        config.titleLineBreakMode = .byTruncatingTail
        if let color = marker.routeColor {
            config.image = UIImage(systemName: "circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 8))?
                .withTintColor(color, renderingMode: .alwaysOriginal)
            config.imagePadding = 4
        }
        badge.configuration = config
        let size = badge.sizeThatFits(CGSize(width: 200, height: 44))
        bounds.size = CGSize(width: max(44,min(size.width,200)), height: max(44,size.height))
        badge.frame = CGRect(x: 0, y: (bounds.height-size.height)/2, width: bounds.width, height: size.height)
        centerOffset = CGPoint(x: 0, y: -bounds.height/2)
        accessibilityLabel = label
        accessibilityIdentifier = "home.marker." + marker.pin.id
    }
}

/// Owns exploration annotations and their route previews. The map, its gesture recognizers and the
/// pre-focus camera survive every change of the live controls.
@MainActor final class HomeMapViewport {
    private var markers: [String: HomeMarker] = [:]
    private let palette: [UIColor] = [.systemOrange, .systemBlue, .systemPurple, .systemPink, .systemTeal, .systemBrown]
    private var colorIndices: [String: Int] = [:]
    func color(for version: String) -> UIColor? { colorIndices[version].map { palette[$0] } }
    private var previewPaths: [String: [MKPolyline]] = [:]
    private(set) var previewInks: [ObjectIdentifier: (UIColor, CGFloat)] = [:]
    private var overview: MKMapRect?
    private var reset = 0
    private var locationID: UUID?
    private var framedOverview = false
    private var savePan = false
    private var interrupt: () -> Void = {}
    private var userFramed = false
    private var reportRegion = false
    private var restoring = false
    private var previousFocus: String?
    private var searchBeforeLive: MKMapRect?
    private var beforeSearch: MKMapRect?
    private var searchFrame: UUID?
    private var beforeSelection: MKMapRect?
    private var showingSelection = false
    private var searchPan = false
    private var regionCamera: MKMapRect?
    private var expandedPlaceID: String?

    func update(_ map: MKMapView, input: HomeMapBrowse, animated: Bool) {
        // Keep the search camera separate from the underlying home overview.
        if input.live, beforeSearch != nil {
            if searchBeforeLive == nil {
                searchBeforeLive = map.visibleMapRect
                removeMarkers(map)
            }
            return
        }
        if let saved = searchBeforeLive {
            searchBeforeLive = nil
            if input.search != nil { map.setVisibleMapRect(saved, animated: animated) }
        }
        if let search = input.search {
            if beforeSearch == nil {
                expandedPlaceID = nil
                beforeSearch = map.visibleMapRect
                reportRegion = false
                savePan = false
                restoring = false
            }
            updateSearch(search, on: map, input: input, animated: animated)
            return
        }
        if let original = beforeSearch {
            expandedPlaceID = nil
            beforeSearch = nil
            searchFrame = nil
            beforeSelection = nil
            showingSelection = false
            searchPan = false
            removeMarkers(map)
            map.setVisibleMapRect(original, animated: false)
        }
        interrupt = input.interrupt
        if input.focus != nil {
            interrupt()
            if previousFocus == nil {
                overview = map.visibleMapRect
                userFramed = true
                reportRegion = false
                removeMarkers(map)
            }
            previousFocus = input.focus
            return
        }
        if previousFocus != nil {
            reportRegion = false
            previousFocus = nil
            if let overview {
                restoring = animated
                map.setVisibleMapRect(overview, animated: animated)
                self.overview = nil
            }
        }
        if reset != input.reset {
            expandedPlaceID = nil
            reset = input.reset
            userFramed = false
            framedOverview = false
            reportRegion = false
            savePan = false
        }
        guard map.bounds.width > 0, map.bounds.height > 0 else { return }
        if let target = input.location, target.id != locationID {
            expandedPlaceID = nil
            if input.region != nil { UserDefaults.standard.removeObject(forKey: HomeMapLaunch.historyKey) }
            locationID = target.id
            userFramed = true
            reportRegion = true
            savePan = false
            let frame = HomeMapFrame(center: HikingCoordinates.display(target.coordinate), meters: 8_000)
            map.setVisibleMapRect(frame.rect(size: map.bounds.size, bottom: input.bottom), animated: animated)
        }
        if !userFramed {
            let opening: HomeMapOpening = reset > 0 ? .overview : input.opening
            switch opening {
            case .history(let rect):
                userFramed = true
                map.setVisibleMapRect(rect, animated: false)
            case .nearby(let frame):
                userFramed = true
                map.setVisibleMapRect(frame.rect(size: map.bounds.size, bottom: input.bottom), animated: false)
            case .overview, .pending:
                if case .overview = opening, !input.loading, input.markerGroups.contains(where: { $0.coordinate != nil }) {
                    userFramed = true
                    fit(input.markerGroups, on: map, animated: false, bottom: input.bottom)
                } else if !framedOverview && input.region != nil {
                    framedOverview = true
                    map.setVisibleMapRect(HomeMapFrame.china.rect(size: map.bounds.size, bottom: input.bottom), animated: false)
                }
            }
        }
        render(map, input: input)
    }

    func moved(_ map: MKMapView, input: HomeMapBrowse) {
        guard input.focus == nil else { return }
        render(map, input: input)
        if let search = input.search {
            // Some inertial pans arrive as animated changes. Compare settled viewports
            // too, excluding automatic selection, restoration and layout callbacks.
            var movedRegion = false
            if search.regionWindow != nil, search.selected == nil, searchFrame == search.frameID {
                let current = map.visibleMapRect
                if let previous = regionCamera {
                    let threshold = previous.width * 0.04
                    movedRegion = abs(current.midX - previous.midX) > threshold ||
                        abs(current.midY - previous.midY) > threshold || abs(current.width - previous.width) > threshold
                }
                regionCamera = current
            }
            if searchPan || movedRegion {
                searchPan = false
                searchFrame = search.frameID
                search.pendingArea = { [weak map] bottom in
                    guard let map else { return nil }
                    return Self.visibleArea(map, bottom: bottom)
                }
            }
            return
        }
        if restoring { restoring = false; return }
        if reportRegion {
            reportRegion = false
            if savePan, let region = input.region {
                let history = HomeMapHistory(region: region, rect: map.visibleMapRect)
                UserDefaults.standard.set(try? JSONEncoder().encode(history), forKey: HomeMapLaunch.historyKey)
            }
            savePan = false
            input.updateArea(map.visibleMapRect)
        }
    }

    func beganPan() {
        expandedPlaceID = nil
        if beforeSearch != nil { searchPan = true; return }
        interrupt()
        savePan = true
        userFramed = true
        restoring = false
        reportRegion = true
    }

    func select(_ marker: HomeMarker, on map: MKMapView, input: HomeMapBrowse, animated: Bool) {
        if marker.pin.style == .dot {
            // Use the same region reporting as a pan, so the zoomed window reloads.
            beganPan()
            expandedPlaceID = marker.pin.id
            let current = map.visibleMapRect
            let visible = Self.visibleArea(map, bottom: input.bottom)
            let target = MKMapPoint(marker.coordinate)
            let zoom = 3.0
            let rect = MKMapRect(x: target.x - current.width / (2 * zoom),
                                 y: target.y - (visible.midY - current.minY) / zoom,
                                 width: current.width / zoom, height: current.height / zoom)
            map.setVisibleMapRect(rect, animated: animated)
            return
        }
        let groups = marker.pin.groups
        if groups.count == 1 { input.select(groups[0]) }
        else { input.choose(groups) }
    }

    private static func visibleArea(_ map: MKMapView, bottom: CGFloat) -> MKMapRect {
        var rect = map.visibleMapRect
        let scale = rect.height / max(1, map.bounds.height)
        rect.origin.y += map.safeAreaInsets.top * scale
        rect.size.height = max(1, rect.height - (map.safeAreaInsets.top + bottom + map.safeAreaInsets.bottom) * scale)
        return rect
    }

    private func updateSearch(_ search: HomeSearchSession, on map: MKMapView, input: HomeMapBrowse, animated: Bool) {
        guard map.bounds.width > 0, map.bounds.height > 0 else { return }
        if search.regionWindow == nil || search.selected != nil { regionCamera = nil }
        if search.selected != nil, !showingSelection, searchFrame != nil {
            beforeSelection = map.visibleMapRect
        } else if search.selected == nil, let saved = beforeSelection {
            beforeSelection = nil
            if search.restoreOverview {
                searchFrame = search.frameID
                map.setVisibleMapRect(saved, animated: animated)
            }
        }
        showingSelection = search.selected != nil
        render(map, input: input)
        if let window = search.regionWindow, search.selected == nil {
            guard search.stop != .list, !search.keyboardVisible, !searchPan, searchFrame != search.frameID else { return }
            searchFrame = search.frameID
            let bottom = min(map.bounds.height * 0.65, input.bottom + map.safeAreaInsets.bottom + 12)
            let padding = UIEdgeInsets(top: map.safeAreaInsets.top + 20, left: 12, bottom: bottom, right: 12)
            regionCamera = map.mapRectThatFits(window.rect, edgePadding: padding)
            map.setVisibleMapRect(window.rect, edgePadding: padding, animated: animated)
            return
        }
        guard search.stop != .list, !search.keyboardVisible, !searchPan,
              searchFrame != search.frameID,
              search.ready || search.selected != nil,
              search.area == nil || search.selected != nil else { return }
        let targets = search.selected.map { [$0] } ?? input.groups
        var rect = MKMapRect.null
        for group in targets {
            if let coordinate = group.coordinate {
                rect = rect.union(MKMapRect(origin: MKMapPoint(coordinate), size: .init(width: 1, height: 1)))
            }
            for route in group.routes {
                for line in HikingCoordinates.project(route.geometry?.lines ?? []) where line.count > 1 {
                    rect = rect.union(MKPolyline(coordinates: line, count: line.count).boundingMapRect)
                }
            }
            if let place = group.place, let frame = HikingBoundaryDisplay.frame(place) {
                rect = rect.union(frame)
                continue
            }
            for polygon in group.place?.geometry?.polygons ?? [] {
                for point in polygon.first ?? [] {
                    if let coordinate = HikingGeometry.coordinate(point) {
                        rect = rect.union(MKMapRect(origin: MKMapPoint(HikingCoordinates.display(coordinate)),
                                                    size: .init(width: 1, height: 1)))
                    }
                }
            }
        }
        guard !rect.isNull else { return }
        searchFrame = search.frameID
        let meters = MKMapPointsPerMeterAtLatitude(MKMapPoint(x: rect.midX, y: rect.midY).coordinate.latitude)
        if max(rect.width, rect.height) < 300 * meters { rect = rect.insetBy(dx: -1000 * meters, dy: -1000 * meters) }
        let bottom = min(map.bounds.height * 0.7, input.bottom + map.safeAreaInsets.bottom + 28)
        let top = min(map.bounds.height * 0.2, map.safeAreaInsets.top + 64)
        map.setVisibleMapRect(rect, edgePadding: .init(top: top, left: 48, bottom: bottom, right: 48),
                              animated: animated)
    }

    private func fit(_ groups: [HomeExploreGroup], on map: MKMapView, animated: Bool, bottom: CGFloat) {
        let rect = groups.compactMap(\.coordinate).reduce(MKMapRect.null) {
            $0.union(MKMapRect(origin: MKMapPoint($1), size: .init(width: 1,height: 1)))
        }
        guard !rect.isNull else { return }
        let center = MKMapPoint(x: rect.midX, y: rect.midY).coordinate
        if max(rect.width, rect.height) < 1000 * MKMapPointsPerMeterAtLatitude(center.latitude) {
            let frame = HomeMapFrame(center: center, meters: 60_000)
            map.setVisibleMapRect(frame.rect(size: map.bounds.size, bottom: bottom), animated: animated)
            return
        }
        let pad = max(rect.width, rect.height) * 0.08
        map.setVisibleMapRect(rect.insetBy(dx: -pad, dy: -pad),
                              edgePadding: .init(top: 100, left: 75, bottom: min(map.bounds.height * 0.55, bottom + 24), right: 75),
                              animated: animated)
    }

    private func removeMarkers(_ map: MKMapView) {
        updatePreviews([], on: map)
        removeAnnotations(map)
    }

    private func removeAnnotations(_ map: MKMapView) {
        map.removeAnnotations(Array(markers.values))
        markers.removeAll()
    }

    // Keep assignments while zooming or opening a card. When the palette is
    // exhausted reuse the color whose nearest badge is farthest away.
    private func assignColors(_ badges: [(String, MKMapPoint)]) {
        guard badges.contains(where: { previewPaths[$0.0] == nil }) else { return }
        var assigned: [(MKMapPoint, Int)] = []
        for (id, point) in badges where previewPaths[id] != nil {
            if let index = colorIndices[id] { assigned.append((point, index)) }
        }
        for (id, point) in badges where previewPaths[id] == nil {
            var nearest = Array(repeating: Double.infinity, count: palette.count)
            for (other, index) in assigned {
                nearest[index] = min(nearest[index], point.distance(to: other))
            }
            let index: Int
            if let previous = colorIndices[id], nearest[previous].isInfinite {
                index = previous
            } else {
                index = palette.indices.max { nearest[$0] < nearest[$1] } ?? 0
            }
            colorIndices[id] = index
            assigned.append((point, index))
        }
    }

    private func updatePreviews(_ routes: [HikingPublishedRoute], on map: MKMapView) {
        let visible = Set(routes.map(\.versionId))
        for id in previewPaths.keys where !visible.contains(id) {
            let paths = previewPaths.removeValue(forKey: id) ?? []
            map.removeOverlays(paths)
            for path in paths { previewInks.removeValue(forKey: ObjectIdentifier(path)) }
        }

        var additions: [MKPolyline] = []
        for route in routes where previewPaths[route.versionId] == nil {
            guard let color = color(for: route.versionId) else { continue }
            var paths: [MKPolyline] = []
            for line in route.mapOverviewLines where line.count >= 2 {
                let casing = MKPolyline(coordinates: line, count: line.count)
                let path = MKPolyline(coordinates: line, count: line.count)
                previewInks[ObjectIdentifier(casing)] = (.white.withAlphaComponent(0.96), 5)
                previewInks[ObjectIdentifier(path)] = (color.withAlphaComponent(0.9), 3)
                paths += [casing, path]
            }
            if paths.isEmpty { continue }
            previewPaths[route.versionId] = paths
            additions += paths
        }
        if !additions.isEmpty { map.addOverlays(additions, level: .aboveRoads) }
    }

    private func render(_ map: MKMapView, input: HomeMapBrowse) {
        guard map.bounds.width > 0 else { return }
        let pins = HomeMapPin.make(input.markerGroups, on: map, bottom: input.bottom, preferredID: expandedPlaceID)
        let rect = map.visibleMapRect
        var badges: [(String, MKMapPoint)] = []
        let routes = pins.compactMap { pin -> HikingPublishedRoute? in
            guard input.search == nil, pin.groups.count == 1,
                  let group = pin.groups.first, group.place == nil, group.routes.count == 1,
                  rect.contains(MKMapPoint(pin.coordinate)) else { return nil }
            let route = group.routes[0]
            badges.append((route.versionId, MKMapPoint(pin.coordinate)))
            return route
        }
        assignColors(badges)
        updatePreviews(routes, on: map)
        func badgeIndex(_ pin: HomeMapPin) -> Int? {
            guard input.search == nil, pin.groups.count == 1, let group = pin.groups.first,
                  group.place == nil, let route = group.routes.first else { return nil }
            return colorIndices[route.versionId]
        }
        var next = [String: HomeMarker]()
        var additions = [HomeMarker]()
        for pin in pins {
            let id = pin.id
            guard next[id] == nil else { continue }
            let color = badgeIndex(pin).map { palette[$0] }
            if let marker = markers.removeValue(forKey: id) {
                let old = marker.pin
                let changed = old.groups.count != pin.groups.count ||
                    old.groups.first?.label != pin.groups.first?.label ||
                    old.style != pin.style || marker.routeColor != color
                // Even a visually identical badge must open the latest route versions.
                marker.update(pin, color: color)
                if changed, let view = map.view(for: marker) {
                    (view as? HomePlaceMarkerView)?.bind(marker)
                    (view as? HomeMarkerView)?.bind(marker)
                }
                next[id] = marker
            } else {
                let marker = HomeMarker(pin, routeColor: color)
                additions.append(marker)
                next[id] = marker
            }
        }
        let obsolete = Array(markers.values)
        markers = next
        if !additions.isEmpty { map.addAnnotations(additions) }
        if !obsolete.isEmpty { map.removeAnnotations(obsolete) }
    }
}
