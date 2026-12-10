import SwiftUI
import MapKit

struct HikingSavedRouteMap: UIViewRepresentable {
    let segments: [[CLLocationCoordinate2D]]
    let waypoints: [HikingWaypoint]
    let interactive: Bool
    let onSelect: (HikingWaypoint) -> Void
    let onCluster: ([HikingWaypoint]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = SavedRouteCanvas()
        map.delegate = context.coordinator
        map.isUserInteractionEnabled = interactive
        map.showsCompass = interactive
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let state = context.coordinator
        state.layer.onSelect = onSelect
        state.layer.onCluster = onCluster
        state.layer.draw(waypoints, on: map)
        // A finished activity's geometry is immutable. Preserve the user's camera after first fit.
        guard !state.fitted, !segments.isEmpty || !waypoints.isEmpty else { return }
        var extent = MKMapRect.null
        for segment in segments {
            if segment.count > 1 {
                let line = MKPolyline(coordinates: segment, count: segment.count)
                extent = extent.union(line.boundingMapRect)
                map.addOverlay(line, level: .aboveRoads)
            } else if let coordinate = segment.first {
                let point = MKPointAnnotation()
                point.coordinate = coordinate
                point.title = "轨迹点"
                map.addAnnotation(point)
                extent = extent.union(Self.rect(at: coordinate))
            }
        }
        for point in waypoints { extent = extent.union(Self.rect(at: point.coordinate)) }
        guard !extent.isNull else { return }
        state.fitted = true
        let margin = 60 * MKMapPointsPerMeterAtLatitude(extent.origin.coordinate.latitude)
        if let canvas = map as? SavedRouteCanvas {
            canvas.pendingExtent = extent.insetBy(dx: -margin, dy: -margin)
            canvas.setNeedsLayout()
        }
    }

    private static func rect(at coordinate: CLLocationCoordinate2D) -> MKMapRect {
        let p = MKMapPoint(coordinate)
        return MKMapRect(x: p.x, y: p.y, width: 1, height: 1)
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        let layer = HikingMapWaypoints()
        var fitted = false

        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            layer.view(for: annotation, on: map)
        }

        func mapView(_ map: MKMapView, didSelect view: MKAnnotationView) {
            layer.selectCluster(view.annotation, on: map)
        }

        func mapView(_ map: MKMapView, annotationView view: MKAnnotationView,
                     calloutAccessoryControlTapped control: UIControl) {
            layer.open(view.annotation)
        }

        func mapView(_ map: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let line = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let renderer = MKPolylineRenderer(polyline: line)
            renderer.strokeColor = .systemGreen
            renderer.lineWidth = 4
            renderer.lineJoin = .round
            renderer.lineCap = .round
            return renderer
        }
    }
}

private final class SavedRouteCanvas: MKMapView {
    var pendingExtent: MKMapRect?

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let rect = pendingExtent, bounds.width > 0, bounds.height > 0 else { return }
        pendingExtent = nil
        let padding = min(isUserInteractionEnabled ? 48 : 16, min(bounds.width, bounds.height) / 5)
        setVisibleMapRect(rect, edgePadding: .init(top: padding, left: padding, bottom: padding, right: padding),
                          animated: false)
    }
}
