import MapKit
import SwiftUI

struct ChatMapCanvas: UIViewRepresentable {
    let layer: LiveAvatarLayer
    let people: [LivePerson]
    let destination: HikingDestination?
    let lines: [[CLLocationCoordinate2D]]
    let areas: [ChatArea]
    let places: [ChatPlace]
    let now: Date
    let focus: String?

    final class Coordinator: NSObject, MKMapViewDelegate {
        let layer: LiveAvatarLayer
        var framed = false
        var previewedPerson = false
        var focused: String?
        var markers: [MKPointAnnotation] = []
        var markerData: [String] = []
        init(_ layer: LiveAvatarLayer) { self.layer = layer }

        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let marker = annotation as? AreaMarker else { return layer.view(for: annotation, on: map) }
            let view = map.dequeueReusableAnnotationView(withIdentifier: "chat.area") as? AreaView
                ?? AreaView(annotation: marker, reuseIdentifier: "chat.area")
            view.configure(marker)
            return view
        }

        func mapView(_ map: MKMapView, didSelect view: MKAnnotationView) {
            guard let annotation = view.annotation else { return }
            _ = layer.select(annotation, on: map)
        }

        func mapView(_ map: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let path = overlay as? MKPolyline {
                let renderer = MKPolylineRenderer(polyline: path)
                renderer.strokeColor = UIColor(red: 0.06, green: 0.45, blue: 0.31, alpha: 1)
                renderer.lineWidth = 4
                return renderer
            }
            if let polygon = overlay as? MKPolygon {
                let renderer = MKPolygonRenderer(polygon: polygon)
                renderer.strokeColor = .systemTeal
                renderer.fillColor = UIColor.systemTeal.withAlphaComponent(0.08)
                renderer.lineDashPattern = [6, 4]
                renderer.lineWidth = 2
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func frame(_ map: MKMapView, model: ChatMapCanvas) {
            guard !framed, map.bounds.width > 0 else { return }
            var bounds = MKMapRect.null
            var routes: [MKPolyline] = []
            for line in model.lines where line.count > 1 {
                let route = MKPolyline(coordinates: line, count: line.count)
                routes.append(route)
                bounds = bounds.union(route.boundingMapRect)
            }
            let shapes = model.destination?.geometry?.polygons ?? []
            var areaBounds = MKMapRect.null
            for polygon in shapes {
                let rings = polygon.map { ring in
                    ring.compactMap { p -> CLLocationCoordinate2D? in
                        p.count == 2 ? .init(latitude: p[1], longitude: p[0]) : nil
                    }
                }
                guard let shell = rings.first, shell.count > 2 else { continue }
                let holes = rings.dropFirst().filter { $0.count > 2 }.map { MKPolygon(coordinates: $0, count: $0.count) }
                let shape = MKPolygon(coordinates: shell, count: shell.count, interiorPolygons: holes)
                map.addOverlay(shape)
                areaBounds = areaBounds.union(shape.boundingMapRect)
            }
            // Draw real trails above the destination fill, never in place of its outline.
            map.addOverlays(routes)
            if !areaBounds.isNull { bounds = areaBounds }
            if !bounds.isNull {
                let inset = min(map.bounds.height / 4, 120)
                if !areaBounds.isNull {
                    let padding = UIEdgeInsets(top: inset, left: 28, bottom: min(158, map.bounds.height / 4), right: 28)
                    map.setVisibleMapRect(bounds, edgePadding: padding, animated: false)
                    framed = true
                    return
                }
                let side = min(map.bounds.width / 4, 104)
                map.setVisibleMapRect(bounds, edgePadding: .init(top: inset, left: side * 0.34,
                    bottom: min(60, inset), right: side * 1.08), animated: false)
            } else if let center = model.destination?.center {
                map.setRegion(.init(center: center, latitudinalMeters: 3000, longitudinalMeters: 3000), animated: false)
            } else if !previewedPerson, let center = model.people.first?.coordinate {
                // A snapshot can arrive before the destination and its overlays.
                previewedPerson = true
                map.setRegion(.init(center: center, latitudinalMeters: 3000, longitudinalMeters: 3000), animated: false)
                return
            } else { return }
            framed = true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(layer) }
    func makeUIView(context: Context) -> FullScreenMapHost<MKMapView> {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsCompass = true
        map.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .realistic)
        return FullScreenMapHost(map: map, surface: "team")
    }

    static func dismantleUIView(_ host: FullScreenMapHost<MKMapView>, coordinator: Coordinator) {
        host.onFirstLayout = nil
        host.map.delegate = nil
        coordinator.layer.apply([], on: host.map, now: Date())
    }

    func updateUIView(_ host: FullScreenMapHost<MKMapView>, context: Context) {
        let map = host.map
        if map.bounds.isEmpty {
            host.onFirstLayout = { [weak coordinator = context.coordinator] map in
                coordinator?.frame(map, model: self)
            }
        }
        let controller = context.coordinator
        controller.frame(map, model: self)
        let occupied = Set(areas.map(\.name))
        let entries = areas.map { (L10n.ui("{1} · {2} 人", "\($0.name)", "\($0.range)"), $0.center, true) }
            + places.filter { !occupied.contains($0.name) }.map { ($0.name, $0.point, false) }
        let data = entries.map { "\($0.2)|\($0.0)|\($0.1.lat)|\($0.1.lon)" }
        if data != controller.markerData {
            controller.markerData = data
            map.removeAnnotations(controller.markers)
            controller.markers = entries.map { name, point, counted in
                let marker = AreaMarker()
                marker.counted = counted
                marker.title = name
                marker.coordinate = .init(latitude: point.lat, longitude: point.lon)
                return marker
            }
            map.addAnnotations(controller.markers)
        }
        layer.apply(people, on: map, now: now)
        if controller.focused != focus {
            controller.focused = focus
            if let pin = people.first(where: { $0.id == focus && $0.expiresAt > now }) {
                map.setRegion(.init(center: pin.coordinate, latitudinalMeters: 600, longitudinalMeters: 600), animated: true)
            }
        }
    }
}

nonisolated private final class AreaMarker: MKPointAnnotation { var counted = false }

private final class AreaView: MKAnnotationView {
    private let label = UILabel()
    private let dot = UIView()
    func configure(_ marker: AreaMarker) {
        annotation = marker
        if label.superview == nil {
            addSubview(label)
            addSubview(dot)
            label.textAlignment = .center
            label.clipsToBounds = true
            dot.backgroundColor = UIColor(red: 0.05, green: 0.4, blue: 0.27, alpha: 1)
            dot.layer.cornerRadius = 8
            dot.layer.borderColor = UIColor.white.cgColor
            dot.layer.borderWidth = 3
            collisionMode = .rectangle
            isAccessibilityElement = true
        }
        let counted = marker.counted
        displayPriority = counted ? .defaultHigh : .defaultLow
        dot.isHidden = !counted
        label.backgroundColor = counted ? UIColor(red: 0.06, green: 0.31, blue: 0.23, alpha: 1) : .clear
        label.textColor = counted ? .white : .label
        accessibilityLabel = marker.title
        label.text = marker.title
        label.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(ofSize: 14, weight: .semibold))
        let width = min(250, ceil(label.intrinsicContentSize.width) + 32)
        let height = max(36, ceil(label.intrinsicContentSize.height) + 12)
        bounds.size = CGSize(width: width, height: counted ? height + 24 : height)
        label.frame = CGRect(x: 0, y: 0, width: width, height: height)
        label.layer.cornerRadius = height / 2
        dot.frame = CGRect(x: (width - 16) / 2, y: height + 8, width: 16, height: 16)
        centerOffset = counted ? CGPoint(x: 0, y: 8 - bounds.height / 2) : .zero
    }
}
