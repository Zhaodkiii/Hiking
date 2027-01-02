import MapKit
import SwiftUI

extension HikingPublishedRoute {
    var mapOverviewLines: [[CLLocationCoordinate2D]] {
        let lines = geometry?.lines ?? []
        let preview = lines.contains { $0.count >= 320 } ? HikingGeometry.preview(lines).lines : lines
        return HikingCoordinates.project(preview)
    }
}

struct HikingLiveMapSurface: HikingMapContent {
    var mapMode: HikingMapActivity { home.mode }
    let layer: LiveAvatarLayer
    let people: [LivePerson]
    let destination: HikingDestination?
    let routes: [HikingPublishedRoute]
    let places: [ChatPlace]
    let now: Date
    @Binding var selectedID: String?
    let showTracks: Bool
    let mode: TrailMapStyle
    let location: CLLocation?
    let recenter: Int
    let reduceMotion: Bool
    var home: HomeMapBrowse
    var detail: LiveRouteDetail? = nil
    var boundaryAPI: DestinationAPI? = nil
    var focusTarget: HikingMapSearchTarget?
    var showStops: ((PublicRouteStops) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func configure(_ map: TrailMapCanvas, coordinator: Coordinator) {
        let status = CLLocationManager().authorizationStatus
        map.showsUserLocation = HikingMapTracking.allowed(status)
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = coordinator
        map.addGestureRecognizer(tap)
        for other in ([map as UIView] + map.subviews).flatMap({ $0.gestureRecognizers ?? [] }) {
            if let double = other as? UITapGestureRecognizer, double.numberOfTapsRequired > 1 {
                tap.require(toFail: double)
            }
        }
        map.accessibilityIdentifier = "live.map"
    }

    func render(_ map: TrailMapCanvas, coordinator: Coordinator) {
        coordinator.update(map, model: self)
    }

    static func releaseMap(_ map: TrailMapCanvas, coordinator: Coordinator) {
        coordinator.boundaries.clear(map)
        coordinator.model.layer.detach(from: map)
    }

    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var model: HikingLiveMapSurface
        private struct Track {
            let id: String
            let color: UIColor
            let path: MKPolyline
            let casing: MKPolyline
        }
        private var overview: [Track] = []
        private var tracks: [Track] = []
        private var inks: [ObjectIdentifier: (UIColor, CGFloat)] = [:]
        private var photoPin: HomePhotoPin?
        private var stops: [PublicRoutePin] = []
        private var stopsVersion: String?

        private func updateStops(_ map: MKMapView, _ next: HikingLiveMapSurface) {
            let selected = next.detail?.route ?? next.routes.first { $0.versionId == next.selectedID }
            let visible = next.showTracks && next.layer.selection.isEmpty && selected?.waypoints?.isEmpty == false
            let route = visible ? selected : nil
            guard stopsVersion != route?.versionId else { return }
            stopsVersion = route?.versionId
            map.removeAnnotations(stops)
            stops = route?.waypoints?.compactMap { PublicRoutePin($0) } ?? []
            map.addAnnotations(stops)
        }

        private var pins: [MKPointAnnotation] = []
        private var markerKeys: [String] = []
        private var hasFrame = false
        private var initialized = false
        private let viewport = HomeMapViewport()
        let boundaries = HikingBoundaryOverlay()

        private func updateBoundaries(_ map: MKMapView) {
            guard let api = model.boundaryAPI else { return }
            if model.home.search != nil {
                boundaries.update(map, places: model.home.markerGroups.compactMap(\.place), api: api)
            } else {
                boundaries.update(map, places: [model.destination].compactMap { $0 }, api: api)
            }
        }
        private var lastSelection: String?
        private var manuallyPositioned = false
        private var lastMode: TrailMapStyle?
        private var placeCamera: (id: String, rect: MKMapRect)?

        init(_ model: HikingLiveMapSurface) {
            self.model = model
        }

        func update(_ map: MKMapView, model next: HikingLiveMapSurface) {
            // A version is immutable. Live position ticks must not rebuild track geometry
            // or reset the user's pan, zoom or selected route.
            let changed = !initialized || !model.routes.elementsEqual(next.routes, by: {
                $0.versionId == $1.versionId && ($0.geometry == nil) == ($1.geometry == nil)
            })
            let selection = !initialized || lastSelection != next.selectedID || model.home.focus != next.home.focus
            lastSelection = next.selectedID
            // Precision changes invalidate the overlay, never the user's camera.
            let precisionChanged = model.detail?.versionID != next.detail?.versionID
            let layersChanged = model.showTracks != next.showTracks
            let redraw = changed || precisionChanged || selection || layersChanged
            // MapKit overlays do not inherit SwiftUI transitions. Fade only on a
            // mode switch within this place, never for individual position updates.
            if initialized, layersChanged, !next.reduceMotion, next.home.live,
               model.home.live, model.home.focus == next.home.focus {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.25
                map.layer.add(fade, forKey: "liveMode")
            }
            let mode: TrailMapStyle = next.home.live ? next.mode : (next.home.satellite ? .satellite : .standard)
            let style = lastMode != mode
            lastMode = mode
            let locate = model.location?.timestamp != next.location?.timestamp
            let focusChanged = selection || model.recenter != next.recenter || model.destination?.id != next.destination?.id
            if focusChanged { manuallyPositioned = false }
            let returningToPreview = model.home.search != nil && next.home.search == nil && next.home.preview != nil
            let previousPreview = model.home.preview
            let preview = next.home.preview
            if let previousPreview, previousPreview.route == nil, preview?.parentID == previousPreview.group.id {
                placeCamera = (previousPreview.group.id, map.visibleMapRect)
            }
            if next.home.search == nil, preview?.group.id != placeCamera?.id { placeCamera = nil }
            let resized = preview != nil && model.home.bottom != next.home.bottom
            let fit = focusChanged || ((changed || resized) && !manuallyPositioned)
            let focusMember = model.focusTarget?.id != next.focusTarget?.id
            model = next
            defer { updateBoundaries(map) }
            if style {
                mode.apply(to: map, muted: false, showPlaces: mode == .hybrid)
                map.isPitchEnabled = mode == .hybrid
                boundaries.refreshStyle(map, baseMapChanged: true)
            }
            if changed {
                overview = next.routes.enumerated().flatMap { index, route in
                    makeTracks(route.mapOverviewLines, id: route.versionId, index: index)
                }
            }
            if changed || precisionChanged {
                tracks = overview
                if let detail = next.detail, let index = next.routes.firstIndex(where: { $0.versionId == detail.versionID }) {
                    tracks.removeAll { $0.id == detail.versionID }
                    tracks += makeTracks(detail.lines, id: detail.versionID, index: index)
                }
            }
            if redraw { draw(on: map) }
            updateMarkers(map)
            updateStops(map, next)
            let photo = next.home.photoPin
            if photoPin !== photo {
                if let photoPin { map.removeAnnotation(photoPin) }
                photoPin = photo
                if let photo { map.addAnnotation(photo) }
            }
            next.layer.updatePeople(next.people, on: map, now: next.now)
            let home = next.home
            if home.focus == nil, home.location != nil, !map.showsUserLocation {
                let status = CLLocationManager().authorizationStatus
                map.showsUserLocation = HikingMapTracking.allowed(status)
            }
            viewport.update(map, input: home, animated: initialized && !next.reduceMotion)
            if home.focus == nil {
                initialized = true
                hasFrame = false
                return
            }
            if focusMember, let target = next.focusTarget {
                manuallyPositioned = true
                map.setRegion(.init(center: HikingCoordinates.display(target.coordinate),
                                    latitudinalMeters: 550, longitudinalMeters: 550), animated: !next.reduceMotion)
                return
            }
            if let saved = placeCamera, preview?.focusID == saved.id {
                placeCamera = nil
                manuallyPositioned = true
                hasFrame = true
                map.setVisibleMapRect(saved.rect, animated: !next.reduceMotion)
                return
            }
            if returningToPreview {
                // The viewport already restored the camera, including any manual pan.
                hasFrame = true
                return
            }
            if fit { hasFrame = false }
            if locate && next.location != nil { manuallyPositioned = true }
            if !hasFrame && !manuallyPositioned { frame(map, animated: initialized && !model.reduceMotion) }
            if (style && map.camera.pitch != 0) || ((style || fit) && mode == .hybrid) {
                let camera = map.camera.copy() as! MKMapCamera
                camera.pitch = mode == .hybrid ? 52 : 0
                map.setCamera(camera, animated: initialized && !next.reduceMotion)
            }
            if locate {
                if next.location != nil { map.showsUserLocation = true }
                if let fix = next.location {
                    map.setRegion(.init(center: HikingCoordinates.display(fix.coordinate),
                                        latitudinalMeters: 1100, longitudinalMeters: 1100),
                                  animated: !next.reduceMotion)
                }
            }
            initialized = true
        }

        private func makeTracks(_ lines: [[CLLocationCoordinate2D]], id: String, index: Int) -> [Track] {
            let color = UIColor(HikingTrailPalette.color(at: index))
            return lines.filter { $0.count >= 2 }.map { line in
                Track(id: id, color: color, path: .init(coordinates: line, count: line.count),
                      casing: .init(coordinates: line, count: line.count))
            }
        }

        private func draw(on map: MKMapView) {
            // Keep unchanged background paths and their renderers during route paging.
            let previous = inks
            inks.removeAll(keepingCapacity: true)
            guard model.showTracks else {
                map.removeOverlays(map.overlays.filter { previous[ObjectIdentifier($0)] != nil })
                return
            }
            let selected = model.selectedID
            var paths: [MKPolyline] = []
            let ordered = tracks.filter { $0.id != selected } + tracks.filter { $0.id == selected }
            for track in ordered {
                let active = track.id == selected
                let muted = selected != nil && !active
                var color = track.color
                if active, model.home.preview?.group.place == nil, model.home.preview?.route != nil {
                    color = viewport.color(for: track.id) ?? color
                }
                if !muted {
                    inks[ObjectIdentifier(track.casing)] = (.white.withAlphaComponent(0.96), active ? 9 : 7)
                    paths.append(track.casing)
                }
                inks[ObjectIdentifier(track.path)] = (color.withAlphaComponent(muted ? 0.28 : 1), muted ? 3 : (active ? 5.5 : 4))
                paths.append(track.path)
            }
            let retained = Set(paths.compactMap { path -> ObjectIdentifier? in
                let key = ObjectIdentifier(path)
                guard let old = previous[key], let next = inks[key],
                      next.1 == 3, old.1 == next.1, old.0 == next.0 else { return nil }
                return key
            })
            map.removeOverlays(map.overlays.filter {
                let key = ObjectIdentifier($0)
                return previous[key] != nil && !retained.contains(key)
            })
            map.addOverlays(paths.filter { !retained.contains(ObjectIdentifier($0)) }, level: .aboveRoads)
        }

        private func updateMarkers(_ map: MKMapView) {
            var entries: [(String, CLLocationCoordinate2D, String)] = []
            var names = Set<String>()
            if let destination = model.destination, let center = destination.center, model.selectedID == nil {
                entries.append((destination.name, HikingCoordinates.display(center), "mountain.2.fill"))
            }
            if model.showTracks, let selected = model.selectedID {
                if let first = tracks.first(where: { $0.id == selected })?.path,
                   let last = tracks.last(where: { $0.id == selected })?.path {
                    let start = first.points()[0].coordinate
                    let end = last.points()[last.pointCount - 1].coordinate
                    entries.append((L10n.ui("起点"), start, "figure.hiking"))
                    if MKMapPoint(start).distance(to: MKMapPoint(end)) > 25 {
                        entries.append((L10n.ui("终点"), end, "flag.checkered"))
                    }
                }
            }
            for place in model.places where names.insert(place.name).inserted {
                let point = CLLocationCoordinate2D(latitude: place.point.lat, longitude: place.point.lon)
                entries.append((place.name, HikingCoordinates.display(point), "mappin"))
            }
            for sight in model.destination?.guide?.sights ?? [] where !names.contains(sight.name) {
                if let point = sight.coordinate { entries.append((sight.name, HikingCoordinates.display(point), "mountain.2.fill")) }
            }
            let keys = entries.map { "\($0.0)|\($0.1.latitude)|\($0.1.longitude)|\($0.2)" }
            guard markerKeys != keys else { return }
            markerKeys = keys
            map.removeAnnotations(pins)
            pins = entries.compactMap { name, point, symbol in
                guard CLLocationCoordinate2DIsValid(point) else { return nil }
                let pin = MKPointAnnotation()
                pin.title = name
                pin.coordinate = point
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
            if bounds.isNull, let place = model.destination, let frame = HikingBoundaryDisplay.frame(place) {
                bounds = frame
            }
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
                let bottom: CGFloat
                let right: CGFloat
                if model.home.preview != nil {
                    bottom = min(max(0, map.bounds.height - top - 60), model.home.bottom + map.safeAreaInsets.bottom + 28)
                    right = 38
                } else {
                    bottom = min(map.bounds.height * 0.49, 210 + map.safeAreaInsets.bottom)
                    right = 76
                }
                map.setVisibleMapRect(bounds, edgePadding: .init(top: top, left: 38, bottom: bottom, right: right),
                                      animated: animated)
                hasFrame = true
            } else if let center = model.destination?.center ?? model.people.first?.coordinate {
                map.setRegion(.init(center: HikingCoordinates.display(center), latitudinalMeters: 3500,
                                    longitudinalMeters: 3500), animated: animated)
                hasFrame = true
            }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let renderer = model.layer.hike.renderer(overlay) { return renderer }
            if let polygon = overlay as? MKPolygon { return MKPolygonRenderer(boundary: polygon) }
            guard let path = overlay as? MKPolyline, let ink = inks[ObjectIdentifier(path)]
                ?? viewport.previewInks[ObjectIdentifier(path)] else {
                return MKOverlayRenderer(overlay: overlay)
            }
            return MKPolylineRenderer(trail: path, color: ink.0, width: ink.1)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let pins = PublicRoutePin.group(annotation) {
                return PublicRoutePin.view(annotation, pins: pins, map: mapView)
            }
            if let photo = annotation as? HomePhotoPin, let api = model.boundaryAPI {
                return photo.view(api: api)
            }
            if let pin = annotation as? LiveHikePin { return LiveHikeInspector.view(pin, on: mapView) }
            if let marker = annotation as? HomeMarker {
                if marker.pin.style != .route {
                    let key = "home.place"
                    let view = mapView.dequeueReusableAnnotationView(withIdentifier: key) as? HomePlaceMarkerView
                        ?? HomePlaceMarkerView(annotation: marker, reuseIdentifier: key)
                    view.bind(marker)
                    return view
                }
                let key = "home.marker"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: key) as? HomeMarkerView
                    ?? HomeMarkerView(annotation: marker, reuseIdentifier: key)
                view.bind(marker)
                return view
            }
            if let view = model.layer.view(for: annotation, on: mapView) { return view }
            guard let pin = annotation as? MKPointAnnotation else { return nil }
            let key = "live.map.landmark"
            let marker = (mapView.dequeueReusableAnnotationView(withIdentifier: key) as? MKMarkerAnnotationView)
                ?? MKMarkerAnnotationView(annotation: pin, reuseIdentifier: key)
            marker.annotation = pin
            marker.displayPriority = pin.subtitle == "flag.checkered" || pin.subtitle == "figure.hiking" ? .required : .defaultLow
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
            if let pins = PublicRoutePin.group(annotation) {
                mapView.deselectAnnotation(annotation, animated: false)
                guard let version = stopsVersion,
                      let route = model.detail?.route ?? model.routes.first(where: { $0.versionId == version }),
                      route.versionId == version, pins.allSatisfy({ stops.contains($0) }) else { return }
                model.showStops?(PublicRouteStops(route: route, points: pins.map(\.point)))
                return
            }
            if let photo = annotation as? HomePhotoPin {
                mapView.deselectAnnotation(photo, animated: false)
                photo.open()
                return
            }
            if let pin = annotation as? LiveHikePin {
                mapView.deselectAnnotation(pin, animated: false)
                model.layer.hike.selected = pin.markerID
                return
            }
            if let marker = annotation as? HomeMarker, model.home.focus == nil {
                mapView.deselectAnnotation(marker, animated: false)
                viewport.select(marker, on: mapView, input: model.home, animated: !model.reduceMotion)
                return
            }
            _ = model.layer.select(annotation, on: mapView)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            LiveAvatarLayer.isBackground(touch)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

        func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
            guard !animated, mapView.isUserInteractionEnabled else { return }
            let dragging = ([mapView as UIView] + mapView.subviews).contains { view in
                view.gestureRecognizers?.contains { $0.state == .began || $0.state == .changed } == true
            }
            guard dragging else { return }
            model.layer.hike.panned()
            manuallyPositioned = true
            if model.home.focus == nil { viewport.beganPan() }
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            viewport.moved(mapView, input: model.home)
            updateBoundaries(mapView)
            boundaries.refreshStyle(mapView)
        }

        @objc func tap(_ recognizer: UITapGestureRecognizer) {
            if !model.layer.selection.isEmpty { model.layer.dismiss(); return }
            guard let map = recognizer.view as? MKMapView, model.showTracks else { return }
            if !model.home.live, model.home.search == nil, model.home.preview == nil {
                if model.home.focus != nil { model.home.closePreview() }
                return
            }
            selectTrack(at: recognizer.location(in: map), on: map)
        }

        func selectTrack(at position: CGPoint, on map: MKMapView) {
            let point = MKMapPoint(map.convert(position, toCoordinateFrom: map))
            let tolerance = 12 * map.visibleMapRect.width / max(1, map.bounds.width)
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
            let home = model.home
            if let search = home.search {
                if let selected, let group = home.groups.first(where: { $0.routes.first?.versionId == selected }) {
                    home.select(group)
                } else if search.selected != nil {
                    search.dismissPreview()
                }
            } else if home.preview != nil {
                home.handlePreviewTap(versionID: selected)
            } else if let selected { model.selectedID = selected }
        }
    }
}
