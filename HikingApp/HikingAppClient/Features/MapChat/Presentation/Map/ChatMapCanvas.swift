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
        var focused: String?
        var markers: [MKPointAnnotation] = []
        var markerData: [String] = []
        init(_ layer: LiveAvatarLayer) { self.layer = layer }

        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            layer.view(for: annotation, on: map)
        }

        func mapView(_ map: MKMapView, didSelect view: MKAnnotationView) {
            guard let annotation = view.annotation else { return }
            _ = layer.select(annotation, on: map)
        }

        func mapView(_ map: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let path = overlay as? MKPolyline {
                let renderer = MKPolylineRenderer(polyline: path)
                renderer.strokeColor = .systemGreen
                renderer.lineWidth = 5
                return renderer
            }
            if let polygon = overlay as? MKPolygon {
                let renderer = MKPolygonRenderer(polygon: polygon)
                renderer.strokeColor = .systemTeal
                renderer.fillColor = UIColor.systemTeal.withAlphaComponent(0.08)
                renderer.lineWidth = 2
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func frame(_ map: MKMapView, model: ChatMapCanvas) {
            guard !framed else { return }
            var bounds = MKMapRect.null
            for line in model.lines where line.count > 1 {
                let route = MKPolyline(coordinates: line, count: line.count)
                map.addOverlay(route)
                bounds = bounds.union(route.boundingMapRect)
            }
            for polygon in model.destination?.geometry?.polygons ?? [] {
                let rings = polygon.map { ring in
                    ring.compactMap { p -> CLLocationCoordinate2D? in
                        p.count == 2 ? .init(latitude: p[1], longitude: p[0]) : nil
                    }
                }
                guard let shell = rings.first, shell.count > 2 else { continue }
                let holes = rings.dropFirst().filter { $0.count > 2 }.map { MKPolygon(coordinates: $0, count: $0.count) }
                let shape = MKPolygon(coordinates: shell, count: shell.count, interiorPolygons: holes)
                map.addOverlay(shape)
                bounds = bounds.union(shape.boundingMapRect)
            }
            if !bounds.isNull {
                map.setVisibleMapRect(bounds, edgePadding: .init(top: 90, left: 38, bottom: 150, right: 38), animated: false)
            } else if let center = model.destination?.center ?? model.people.first?.coordinate {
                map.setRegion(.init(center: center, latitudinalMeters: 3000, longitudinalMeters: 3000), animated: false)
            } else { return }
            framed = true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(layer) }
    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsCompass = false
        map.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .realistic)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let controller = context.coordinator
        controller.frame(map, model: self)
        let entries = areas.map { ("\($0.name) · \($0.range) 人", $0.center) } + places.map { ($0.name, $0.point) }
        let data = entries.map { "\($0.0)|\($0.1.lat)|\($0.1.lon)" }
        if data != controller.markerData {
            controller.markerData = data
            map.removeAnnotations(controller.markers)
            controller.markers = entries.map { name, point in
                let marker = MKPointAnnotation()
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
