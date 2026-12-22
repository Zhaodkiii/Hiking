import MapKit
import SwiftUI

/// Inputs for the exploration layer of the shared MapKit surface.
struct HomeMapBrowse {
    let groups: [HomeExploreGroup]
    let focus: String?
    let live: Bool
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
    var focusRoute: (String) -> Void = { _ in }

    func handlePreviewTap(versionID: String?) {
        guard let preview else { return }
        if let versionID, let route = preview.group.routes.first(where: { $0.versionId == versionID }) {
            focusRoute(route.id)
        } else {
            closePreview()
        }
    }

    var markerGroups: [HomeExploreGroup] {
        guard let selected = search?.selected else { return groups }
        // A focused route already has start/end pins.
        return selected.place == nil ? [] : [selected]
    }
}

final class HomeMarker: NSObject, MKAnnotation {
    let cluster: HomeMapCluster
    var coordinate: CLLocationCoordinate2D { cluster.coordinate }
    init(_ cluster: HomeMapCluster) { self.cluster = cluster }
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
        let groups = marker.cluster.groups
        let many = groups.count > 1
        let label = many ? "\(groups.count) 处" : groups[0].label
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = .systemBackground
        config.baseForegroundColor = .label
        config.cornerStyle = .capsule
        config.contentInsets = .init(top: 6, leading: 9, bottom: 6, trailing: 10)
        config.attributedTitle = AttributedString(label, attributes: AttributeContainer().font(UIFont.boldSystemFont(ofSize: 13)))
        config.titleLineBreakMode = .byTruncatingTail
        if many || groups[0].place != nil {
            config.image = UIImage(systemName: many ? "square.stack.3d.up.fill" : "mountain.2.circle.fill")?
                .withTintColor(.systemGreen, renderingMode: .alwaysOriginal)
            config.imagePadding = 5
        }
        badge.configuration = config
        let size = badge.sizeThatFits(CGSize(width: 200, height: 44))
        bounds.size = CGSize(width: max(44,min(size.width,200)), height: max(44,size.height))
        badge.frame = CGRect(x: 0, y: (bounds.height-size.height)/2, width: bounds.width, height: size.height)
        centerOffset = CGPoint(x: 0, y: -bounds.height/2)
        accessibilityLabel = label
        accessibilityIdentifier = "home.marker." + marker.cluster.id
    }
}

/// Owns only exploration annotations. The map, its gesture recognizers and the
/// pre-focus camera survive every change of the live controls.
@MainActor final class HomeMapViewport {
    private var markers: [HomeMarker] = []
    private var signature: [String] = []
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
    private var beforeSearch: MKMapRect?
    private var searchFrame: UUID?
    private var beforeSelection: MKMapRect?
    private var showingSelection = false
    private var searchPan = false
    private var boundaries: [MKPolygon] = []
    private var boundaryKeys: [String] = []

    func update(_ map: MKMapView, input: HomeMapBrowse, animated: Bool) {
        if let search = input.search {
            if beforeSearch == nil {
                beforeSearch = map.visibleMapRect
                reportRegion = false
                savePan = false
                restoring = false
            }
            updateSearch(search, on: map, input: input, animated: animated)
            return
        }
        if let original = beforeSearch {
            beforeSearch = nil
            searchFrame = nil
            beforeSelection = nil
            showingSelection = false
            searchPan = false
            map.removeOverlays(boundaries)
            boundaries = []
            boundaryKeys = []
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
            reset = input.reset
            userFramed = false
            framedOverview = false
            reportRegion = false
            savePan = false
        }
        guard map.bounds.width > 0, map.bounds.height > 0 else { return }
        if let target = input.location, target.id != locationID {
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
                if case .overview = opening, !input.loading, input.groups.contains(where: { $0.coordinate != nil }) {
                    userFramed = true
                    fit(input.groups, on: map, animated: false, bottom: input.bottom)
                } else if !framedOverview && input.region != nil {
                    framedOverview = true
                    map.setVisibleMapRect(HomeMapFrame.china.rect(size: map.bounds.size, bottom: input.bottom), animated: false)
                }
            }
        }
        render(map, groups: input.groups)
    }

    func moved(_ map: MKMapView, input: HomeMapBrowse) {
        guard input.focus == nil else { return }
        render(map, groups: input.markerGroups)
        if let search = input.search {
            if searchPan {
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
        if beforeSearch != nil { searchPan = true; return }
        interrupt()
        savePan = true
        userFramed = true
        restoring = false
        reportRegion = true
    }

    func select(_ marker: HomeMarker, on map: MKMapView, input: HomeMapBrowse, animated: Bool) {
        let groups = marker.cluster.groups
        if groups.count == 1 { input.select(groups[0]); return }
        if groups.compactMap(\.coordinate).allSatisfy({ MKMapPoint($0).distance(to: MKMapPoint(marker.coordinate)) < 600 }) {
            input.choose(groups)
        } else {
            beganPan()
            fit(groups, on: map, animated: animated, bottom: input.bottom)
        }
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
        let places = input.markerGroups.compactMap(\.place)
        let keys = places.map { "\($0.id)-\($0.revision)" }
        if keys != boundaryKeys {
            map.removeOverlays(boundaries)
            boundaryKeys = keys
            boundaries = places.flatMap { place in
                (place.geometry?.polygons ?? []).compactMap { polygon -> MKPolygon? in
                    let rings = polygon.map { $0.compactMap(HikingGeometry.coordinate).map(HikingCoordinates.mapPoint) }
                    guard let outer = rings.first, outer.count >= 3 else { return nil }
                    let holes = rings.dropFirst().filter { $0.count >= 3 }.map { MKPolygon(coordinates: $0, count: $0.count) }
                    return MKPolygon(coordinates: outer, count: outer.count, interiorPolygons: holes)
                }
            }
            map.addOverlays(boundaries, level: .aboveRoads)
        }
        render(map, groups: input.markerGroups)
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
        map.removeAnnotations(markers)
        markers = []
        signature = []
    }

    private func render(_ map: MKMapView, groups: [HomeExploreGroup]) {
        guard map.bounds.width > 0 else { return }
        let clusters = HomeMapCluster.make(groups, scale: map.visibleMapRect.width / map.bounds.width)
        let keys = clusters.map { cluster in
            "\(cluster.coordinate.latitude),\(cluster.coordinate.longitude):" + cluster.groups.map { $0.id + $0.label }.joined(separator: "|")
        }
        guard keys != signature else { return }
        removeMarkers(map)
        signature = keys
        markers = clusters.map(HomeMarker.init)
        map.addAnnotations(markers)
    }
}
