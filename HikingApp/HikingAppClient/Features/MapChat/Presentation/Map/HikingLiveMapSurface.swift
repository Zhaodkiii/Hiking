import MapKit
import SwiftUI

struct HikingLiveMapSurface: UIViewRepresentable {
    let layer: LiveAvatarLayer
    let people: [LivePerson]
    let destination: HikingDestination?
    let routes: [HikingPublishedRoute]
    let areas: [ChatArea]
    let places: [ChatPlace]
    let now: Date
    @Binding var selectedID: String?
    let showCards: Bool
    let showTracks: Bool
    let mode: HikingLiveMapMode
    let location: CLLocation?
    let recenter: Int
    let reduceMotion: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsCompass = false
        map.showsScale = true
        map.isRotateEnabled = false
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        map.addGestureRecognizer(tap)
        map.accessibilityIdentifier = "live.map"
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.update(map, model: self)
    }

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) {
        map.delegate = nil
        map.showsUserLocation = false
        coordinator.model.layer.apply([], on: map, now: Date())
    }

    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var model: HikingLiveMapSurface
        private struct Track {
            let id: String
            let color: UIColor
            let path: MKPolyline
            let casing: MKPolyline
        }
        private var tracks: [Track] = []
        private var inks: [ObjectIdentifier: (UIColor, CGFloat)] = [:]
        private var pins: [MKPointAnnotation] = []
        private var markerKeys: [String] = []
        private var hasFrame = false
        private var initialized = false

        init(_ model: HikingLiveMapSurface) { self.model = model }

        func update(_ map: MKMapView, model next: HikingLiveMapSurface) {
            // A version is immutable. Live position ticks must not rebuild track geometry
            // or reset the user's pan, zoom or selected route.
            let changed = !initialized || !model.routes.elementsEqual(next.routes, by: {
                $0.versionId == $1.versionId && ($0.geometry == nil) == ($1.geometry == nil)
            })
            let selection = !initialized || model.selectedID != next.selectedID
            let redraw = changed || selection || model.showTracks != next.showTracks
            let style = !initialized || model.mode != next.mode
            let locate = model.location?.timestamp != next.location?.timestamp
            let fit = changed || selection || model.recenter != next.recenter
                || model.destination?.id != next.destination?.id
            model = next
            if style {
                switch next.mode {
                case .terrain:
                    let standard = MKStandardMapConfiguration(elevationStyle: .realistic)
                    standard.pointOfInterestFilter = .excludingAll
                    map.preferredConfiguration = standard
                case .satellite: map.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .realistic)
                case .tilted: map.preferredConfiguration = MKHybridMapConfiguration(elevationStyle: .realistic)
                }
                map.isPitchEnabled = next.mode == .tilted
            }
            if changed {
                tracks.removeAll()
                for (index, route) in next.routes.enumerated() {
                    let color = UIColor(HikingTrailPalette.color(at: index))
                    for line in HikingCoordinates.project(route.geometry?.lines ?? []) where line.count >= 2 {
                        tracks.append(.init(id: route.versionId, color: color,
                            path: .init(coordinates: line, count: line.count),
                            casing: .init(coordinates: line, count: line.count)))
                    }
                }
            }
            if redraw { draw(on: map) }
            updateMarkers(map)
            let visible = next.people.map { person in
                LivePerson(id: person.id, author: person.author, area: person.area,
                    coordinate: HikingCoordinates.display(person.coordinate), avatarRevision: person.avatarRevision,
                    sampledAt: person.sampledAt, expiresAt: person.expiresAt, isMine: person.isMine, outing: person.outing)
            }
            model.layer.apply(visible, on: map, now: next.now)
            if fit { hasFrame = false }
            if !hasFrame { frame(map, animated: initialized && !model.reduceMotion) }
            if style || (fit && next.mode == .tilted) {
                let camera = map.camera.copy() as! MKMapCamera
                camera.pitch = next.mode == .tilted ? 52 : 0
                map.setCamera(camera, animated: initialized && !next.reduceMotion)
            }
            if locate {
                map.showsUserLocation = next.location != nil
                if let fix = next.location {
                    map.setRegion(.init(center: HikingCoordinates.display(fix.coordinate),
                                        latitudinalMeters: 1100, longitudinalMeters: 1100),
                                  animated: !next.reduceMotion)
                }
            }
            initialized = true
        }

        private func draw(on map: MKMapView) {
            map.removeOverlays(map.overlays.filter { $0 is MKPolyline })
            inks.removeAll()
            guard model.showTracks else { return }
            let selected = model.selectedID
            var paths: [MKPolyline] = []
            let ordered = tracks.filter { $0.id != selected } + tracks.filter { $0.id == selected }
            for track in ordered {
                let active = track.id == selected
                let muted = selected != nil && !active
                let color = active ? UIColor.systemOrange : track.color
                if !muted {
                    inks[ObjectIdentifier(track.casing)] = (.white.withAlphaComponent(0.96), active ? 9 : 7)
                    paths.append(track.casing)
                }
                inks[ObjectIdentifier(track.path)] = (color.withAlphaComponent(muted ? 0.28 : 1), muted ? 3 : (active ? 5.5 : 4))
                paths.append(track.path)
            }
            map.addOverlays(paths, level: .aboveRoads)
        }

        private func updateMarkers(_ map: MKMapView) {
            var entries: [(String, CLLocationCoordinate2D, String)] = []
            var names = Set<String>()
            for area in model.areas {
                names.insert(area.name)
                entries.append(("\(area.name) · \(area.range) 人", .init(latitude: area.center.lat,
                                                                         longitude: area.center.lon), "person.2.fill"))
            }
            for place in model.places where names.insert(place.name).inserted {
                entries.append((place.name, .init(latitude: place.point.lat, longitude: place.point.lon), "mappin"))
            }
            for sight in model.destination?.guide?.sights ?? [] where !names.contains(sight.name) {
                if let point = sight.coordinate { entries.append((sight.name, point, "mountain.2.fill")) }
            }
            let keys = entries.map { "\($0.0)|\($0.1.latitude)|\($0.1.longitude)|\($0.2)" }
            guard markerKeys != keys else { return }
            markerKeys = keys
            map.removeAnnotations(pins)
            pins = entries.compactMap { name, point, symbol in
                guard CLLocationCoordinate2DIsValid(point) else { return nil }
                let pin = MKPointAnnotation()
                pin.title = name
                pin.coordinate = HikingCoordinates.display(point)
                pin.subtitle = symbol
                return pin
            }
            map.addAnnotations(pins)
        }

        private func frame(_ map: MKMapView, animated: Bool) {
            guard map.bounds.width > 0, map.bounds.height > 0 else { return }
            let chosen = tracks.filter { $0.id == model.selectedID }
            let active = chosen.isEmpty ? tracks : chosen
            var bounds = active.reduce(MKMapRect.null) { $0.union($1.path.boundingMapRect) }
            if bounds.isNull {
                for polygon in model.destination?.geometry?.polygons ?? [] {
                    let ring = polygon.first?.compactMap(HikingGeometry.coordinate) ?? []
                    for line in HikingCoordinates.project([ring]) where line.count > 1 {
                        bounds = bounds.union(MKPolyline(coordinates: line, count: line.count).boundingMapRect)
                    }
                }
            }
            if !bounds.isNull {
                let top = min(map.bounds.height * 0.23, map.safeAreaInsets.top + 96)
                let bottom = min(map.bounds.height * 0.49, (model.showCards ? 365 : 210) + map.safeAreaInsets.bottom)
                map.setVisibleMapRect(bounds, edgePadding: .init(top: top, left: 38, bottom: bottom, right: 76),
                                      animated: animated)
                hasFrame = true
            } else if let center = model.destination?.center ?? model.people.first?.coordinate {
                map.setRegion(.init(center: HikingCoordinates.display(center), latitudinalMeters: 3500,
                                    longitudinalMeters: 3500), animated: animated)
                hasFrame = true
            }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let path = overlay as? MKPolyline, let ink = inks[ObjectIdentifier(path)] else {
                return MKOverlayRenderer(overlay: overlay)
            }
            let renderer = MKPolylineRenderer(polyline: path)
            renderer.strokeColor = ink.0
            renderer.lineWidth = ink.1
            renderer.lineCap = .round
            renderer.lineJoin = .round
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let pin = annotation as? MKPointAnnotation else { return model.layer.view(for: annotation, on: mapView) }
            let key = "live.map.landmark"
            let marker = (mapView.dequeueReusableAnnotationView(withIdentifier: key) as? MKMarkerAnnotationView)
                ?? MKMarkerAnnotationView(annotation: pin, reuseIdentifier: key)
            marker.annotation = pin
            marker.displayPriority = .defaultLow
            marker.glyphImage = UIImage(systemName: pin.subtitle ?? "mappin")
            marker.markerTintColor = UIColor(Color.outingGreen)
            marker.subtitleVisibility = .hidden
            marker.canShowCallout = false
            marker.isEnabled = false
            marker.accessibilityLabel = pin.title
            return marker
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            guard let annotation = view.annotation else { return }
            _ = model.layer.select(annotation, on: mapView)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view {
                if current is MKAnnotationView || current is UIControl { return false }
                view = current.superview
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

        @objc func tap(_ recognizer: UITapGestureRecognizer) {
            guard let map = recognizer.view as? MKMapView, model.showTracks else { return }
            let position = recognizer.location(in: map)
            let point = MKMapPoint(map.convert(position, toCoordinateFrom: map))
            let tolerance = 18 * map.visibleMapRect.width / max(1, map.bounds.width)
            var best = tolerance * tolerance
            var selected: String?
            for track in tracks where track.path.boundingMapRect.insetBy(dx: -tolerance, dy: -tolerance).contains(point) {
                let points = track.path.points()
                for i in 1..<track.path.pointCount {
                    let a = points[i - 1], b = points[i]
                    let dx = b.x - a.x, dy = b.y - a.y
                    let t = min(1, max(0, ((point.x - a.x) * dx + (point.y - a.y) * dy) / max(1e-8, dx*dx + dy*dy)))
                    let x = a.x + t*dx - point.x, y = a.y + t*dy - point.y
                    let distance = x*x + y*y
                    if distance < best { best = distance; selected = track.id }
                }
            }
            if let selected { model.selectedID = selected }
        }
    }
}
