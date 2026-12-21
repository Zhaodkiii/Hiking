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
    private var initialCount = 0
    private var userFramed = false
    private var reportRegion = false
    private var restoring = false
    private var previousFocus: String?

    func update(_ map: MKMapView, input: HomeMapBrowse, animated: Bool) {
        if input.focus != nil {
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
            initialCount = 0
        }
        if let target = input.location, target.id != locationID {
            locationID = target.id
            userFramed = true
            reportRegion = true
            map.setRegion(.init(center: HikingCoordinates.display(target.coordinate),
                                latitudinalMeters: 8000, longitudinalMeters: 8000), animated: animated)
        }
        if !userFramed, initialCount != input.groups.count, map.bounds.width > 0 {
            initialCount = input.groups.count
            fit(input.groups, on: map, animated: false)
        }
        render(map, groups: input.groups)
    }

    func moved(_ map: MKMapView, input: HomeMapBrowse) {
        guard input.focus == nil else { return }
        render(map, groups: input.groups)
        if restoring { restoring = false; return }
        if reportRegion {
            reportRegion = false
            input.updateArea(map.visibleMapRect)
        }
    }

    func beganPan() {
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
            fit(groups, on: map, animated: animated)
        }
    }

    private func fit(_ groups: [HomeExploreGroup], on map: MKMapView, animated: Bool) {
        let rect = groups.compactMap(\.coordinate).reduce(MKMapRect.null) {
            $0.union(MKMapRect(origin: MKMapPoint($1), size: .init(width: 1,height: 1)))
        }
        guard !rect.isNull else { return }
        let pad = max(groups.count == 1 ? 7500 : 250, max(rect.width,rect.height) * 0.08)
        map.setVisibleMapRect(rect.insetBy(dx: -pad, dy: -pad),
                              edgePadding: .init(top: 100, left: 75, bottom: min(map.bounds.height*0.35,230), right: 75),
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
