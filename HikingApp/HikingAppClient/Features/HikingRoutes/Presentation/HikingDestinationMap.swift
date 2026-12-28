import MapKit
import SwiftUI

struct HikingDestinationMap: UIViewRepresentable {
    var boundary: HikingGeometry?
    var comparison: HikingGeometry?
    var line: HikingGeometry?
    var center: CLLocationCoordinate2D?
    var vertices: [CLLocationCoordinate2D] = []
    var issueEdges: [Int] = []
    var editing = false
    var selectedVertex: Int?
    var fitRequest = UUID()
    var onTap: ((CLLocationCoordinate2D, Int?) -> Void)?
    var onMove: ((Int, CLLocationCoordinate2D) -> Void)?
    var onRegionCenter: ((CLLocationCoordinate2D) -> Void)?

    struct Pin: Equatable {
        let title: String
        let latitude: Double
        let longitude: Double
    }
    var centerTitle = L10n.ui("展示中心")
    var pins: [Pin] = []
    var onBaseMapRendered: ((Bool) -> Void)?

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) {
        map.delegate = nil
        coordinator.configuration.onBaseMapRendered = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsCompass = true
        map.showsScale = true
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.delegate = context.coordinator
        map.addGestureRecognizer(tap)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let coordinator = context.coordinator
        let old = coordinator.configuration
        coordinator.configuration = self
        let drawKey = vertices.flatMap { [$0.latitude, $0.longitude] } + [center?.latitude ?? 999, center?.longitude ?? 999]
        if coordinator.drawKey != drawKey || old.boundary != boundary || old.comparison != comparison ||
            old.pins != pins || old.centerTitle != centerTitle || old.line != line || old.issueEdges != issueEdges || old.editing != editing || old.selectedVertex != selectedVertex {
            coordinator.drawKey = drawKey
            map.removeOverlays(map.overlays)
            map.removeAnnotations(map.annotations)
            add(boundary, color: .systemTeal, on: map)
            add(comparison, color: .systemOrange, on: map)
            if let line {
                for segment in HikingCoordinates.project(line.lines) where segment.count > 1 {
                    let overlay = MKPolyline(coordinates: segment, count: segment.count)
                    map.addOverlay(overlay, level: .aboveRoads)
                }
                if let start = line.lines.first?.first { addPin(start, title: L10n.ui("起点"), on: map) }
                if let end = line.lines.last?.last { addPin(end, title: L10n.ui("终点"), on: map) }
            }
            if let center { addPin(center, title: centerTitle, on: map) }
            for pin in pins {
                let point = CLLocationCoordinate2D(latitude: pin.latitude, longitude: pin.longitude)
                if CLLocationCoordinate2DIsValid(point) { addPin(point, title: pin.title, on: map) }
            }
            let vertices = self.vertices.map(HikingCoordinates.mapPoint)
            if !vertices.isEmpty {
                for index in issueEdges where vertices.indices.contains(index) {
                    let points = [vertices[index], vertices[(index + 1) % vertices.count]]
                    let line = MKPolyline(coordinates: points, count: points.count)
                    line.title = "invalid"
                    map.addOverlay(line, level: .aboveRoads)
                }
            }
            if editing {
                for (index, coordinate) in vertices.enumerated() {
                    map.addAnnotation(VertexAnnotation(index: index, coordinate: coordinate, selected: selectedVertex == index))
                }
                if boundary == nil, vertices.count > 1 {
                    map.addOverlay(MKPolyline(coordinates: vertices, count: vertices.count))
                }
            }
        }
        guard coordinator.lastFit != fitRequest else { return }
        coordinator.lastFit = fitRequest
        let empty = map.overlays.isEmpty && map.annotations.isEmpty
        if empty {
            map.setRegion(MKCoordinateRegion(center: .init(latitude: 34, longitude: 104),
                                             latitudinalMeters: 8_000_000, longitudinalMeters: 8_000_000), animated: false)
            return
        }
        let area = map.overlays.reduce(MKMapRect.null) { $0.union($1.boundingMapRect) }
        let extent = map.annotations.reduce(area) { rect, annotation in
            let point = MKMapPoint(annotation.coordinate)
            return rect.union(MKMapRect(x: point.x, y: point.y, width: 1, height: 1))
        }
        map.setVisibleMapRect(extent.insetBy(dx: -2000, dy: -2000), edgePadding: .init(top: 30, left: 30, bottom: 30, right: 30), animated: false)
    }

    private func add(_ geometry: HikingGeometry?, color: UIColor, on map: MKMapView) {
        for rings in geometry?.polygons ?? [] {
            guard let outer = rings.first?.compactMap(HikingGeometry.coordinate).map(HikingCoordinates.mapPoint), outer.count >= 4 else { continue }
            let holes = rings.dropFirst().compactMap { ring -> MKPolygon? in
                let points = ring.compactMap(HikingGeometry.coordinate).map(HikingCoordinates.mapPoint)
                return points.count >= 4 ? MKPolygon(coordinates: points, count: points.count) : nil
            }
            let polygon = MKPolygon(coordinates: outer, count: outer.count, interiorPolygons: holes)
            polygon.title = color == .systemOrange ? "previous" : "current"
            map.addOverlay(polygon)
        }
    }

    private func addPin(_ coordinate: CLLocationCoordinate2D, title: String, on map: MKMapView) {
        let pin = MKPointAnnotation()
        pin.coordinate = HikingCoordinates.mapPoint(coordinate)
        pin.title = title
        map.addAnnotation(pin)
    }

    private final class VertexAnnotation: NSObject, MKAnnotation {
        let index: Int
        let selected: Bool
        @objc dynamic var coordinate: CLLocationCoordinate2D
        init(index: Int, coordinate: CLLocationCoordinate2D, selected: Bool) {
            self.index = index
            self.coordinate = coordinate
            self.selected = selected
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var configuration: HikingDestinationMap
        var lastFit: UUID?
        var drawKey: [Double]?
        init(_ configuration: HikingDestinationMap) { self.configuration = configuration }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let map = gesture.view as? MKMapView, let action = configuration.onTap else { return }
            let position = gesture.location(in: map)
            let hit = map.annotations.compactMap { $0 as? VertexAnnotation }.first {
                if let view = map.view(for: $0) {
                    let point = gesture.location(in: view)
                    if view.bounds.insetBy(dx: -4, dy: -4).contains(point) { return true }
                }
                let anchor = map.convert($0.coordinate, toPointTo: map)
                return hypot(anchor.x - position.x, anchor.y - position.y) < 18
            }
            action(HikingCoordinates.fromMap(map.convert(position, toCoordinateFrom: map)), hit?.index)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        func mapViewDidFinishRenderingMap(_ mapView: MKMapView, fullyRendered: Bool) {
            guard fullyRendered, configuration.onBaseMapRendered != nil else { return }
            Task { @MainActor [weak self] in self?.configuration.onBaseMapRendered?(true) }
        }

        func mapViewDidFailLoadingMap(_ mapView: MKMapView, withError error: Error) {
            guard (error as? URLError)?.code != .cancelled, configuration.onBaseMapRendered != nil else { return }
            Task { @MainActor [weak self] in self?.configuration.onBaseMapRendered?(false) }
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            let value = HikingCoordinates.fromMap(mapView.centerCoordinate)
            let update = configuration.onRegionCenter
            Task { @MainActor in update?(value) }
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let vertex = annotation as? VertexAnnotation else { return nil }
            if configuration.vertices.count > 24 && !vertex.selected {
                let key = "boundary-handle"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: key)
                    ?? MKAnnotationView(annotation: vertex, reuseIdentifier: key)
                view.annotation = vertex
                view.image = UIImage(systemName: "circle.inset.filled",
                                     withConfiguration: UIImage.SymbolConfiguration(pointSize: 15))?.withTintColor(.systemTeal, renderingMode: .alwaysOriginal)
                view.backgroundColor = .white
                view.layer.cornerRadius = view.bounds.height / 2
                view.displayPriority = .defaultHigh
                view.isDraggable = true
                view.accessibilityLabel = L10n.ui("顶点 {1}", "\(vertex.index + 1)")
                return view
            }
            let view = MKMarkerAnnotationView(annotation: vertex, reuseIdentifier: nil)
            view.markerTintColor = vertex.selected ? .systemOrange : .systemTeal
            view.glyphText = String(vertex.index + 1)
            view.displayPriority = .required
            view.isDraggable = true
            view.accessibilityLabel = L10n.ui("顶点 {1}", "\(vertex.index + 1)")
            return view
        }

        func mapView(_ mapView: MKMapView, annotationView view: MKAnnotationView,
                     didChange newState: MKAnnotationView.DragState, fromOldState oldState: MKAnnotationView.DragState) {
            guard let vertex = view.annotation as? VertexAnnotation else { return }
            if newState == .ending {
                view.dragState = .none
                configuration.onMove?(vertex.index, HikingCoordinates.fromMap(vertex.coordinate))
            } else if newState == .canceling {
                view.dragState = .none
            }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let polygon = overlay as? MKPolygon {
                let renderer = MKPolygonRenderer(polygon: polygon)
                let color: UIColor = polygon.title == "previous" ? .systemOrange : .systemTeal
                renderer.strokeColor = color
                renderer.fillColor = color.withAlphaComponent(0.19)
                renderer.lineWidth = 2
                return renderer
            }
            if let line = overlay as? MKPolyline {
                let renderer = MKPolylineRenderer(polyline: line)
                renderer.strokeColor = line.title == "invalid" ? .systemRed : .systemBlue
                renderer.lineWidth = 4
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}

struct HikingDestinationMapPreview: View {
    let geometry: HikingGeometry?
    var comparison: HikingGeometry?
    var line: HikingGeometry?
    var center: CLLocationCoordinate2D?
    @State private var fit = UUID()

    var body: some View {
        HikingDestinationMap(boundary: geometry, comparison: comparison, line: line, center: center, fitRequest: fit)
            .onChange(of: geometry) { _, _ in fit = UUID() }
            .onChange(of: line) { _, _ in fit = UUID() }
            .frame(height: 234)
            .clipShape(.rect(cornerRadius: 14))
    }
}
