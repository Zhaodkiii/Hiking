import SwiftUI
import MapKit

struct HikingSavedRouteMap: UIViewRepresentable {
    let segments: [[CLLocationCoordinate2D]]
    let waypoints: [HikingWaypoint]
    let interactive: Bool
    let onSelect: (HikingWaypoint) -> Void
    let onCluster: ([HikingWaypoint]) -> Void

    var samples: [[HikingMapSample]] = []
    var mode: HikingMapMode = .normal
    var bottomInset: CGFloat = 0
    var markerClearance: CGFloat = 0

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
        let display = mode == .normal ? segments.mapPreview() : segments
        let changed = state.projected.update(display)
        if changed || mode != state.mode || samples != state.samples {
            state.samples = samples
            state.mode = mode
            state.draw(on: map, original: display)
        }
        if let canvas = map as? SavedRouteCanvas {
            canvas.bottomInset = bottomInset
            canvas.markerClearance = markerClearance
            if changed || !state.fitted {
                var extent = MKMapRect.null
                for line in state.projected.lines {
                    for point in line { extent = extent.union(Self.rect(at: point)) }
                }
                for point in waypoints { extent = extent.union(Self.rect(at: HikingCoordinates.mapPoint(point.coordinate))) }
                guard !extent.isNull else { return }
                state.fitted = true
                let margin = 60 * MKMapPointsPerMeterAtLatitude(extent.origin.coordinate.latitude)
                canvas.pendingExtent = extent.insetBy(dx: -margin, dy: -margin)
                canvas.setNeedsLayout()
            }
        }
    }

    private static func rect(at coordinate: CLLocationCoordinate2D) -> MKMapRect {
        let p = MKMapPoint(coordinate)
        return MKMapRect(x: p.x, y: p.y, width: 1, height: 1)
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        let layer = HikingMapWaypoints()
        var fitted = false
        var projected = HikingProjectedLines()
        var samples: [[HikingMapSample]] = []
        var mode = HikingMapMode.normal
        private var tracks: [MKMultiPolyline] = []
        private var markers: [TrackMarker] = []
        private var arrows: [DirectionArrow] = []
        private var combined: Bool?

        func draw(on map: MKMapView, original: [[CLLocationCoordinate2D]]) {
            map.removeOverlays(tracks)
            tracks.removeAll()
            var groups: [Int: [MKPolyline]] = [:]
            // A projected border crossing can split one original segment in two.
            var sourceIndex = 0
            var offset = 0
            for line in projected.lines {
                while sourceIndex < original.count && offset == original[sourceIndex].count {
                    sourceIndex += 1
                    offset = 0
                }
                guard sourceIndex < original.count else { break }
                defer { offset += line.count }
                guard line.count > 1 else { continue }
                let raw = original[sourceIndex]
                guard mode != .normal, samples.indices.contains(sourceIndex), samples[sourceIndex].count == raw.count else {
                    groups[-2, default: []].append(MKPolyline(coordinates: line, count: line.count))
                    continue
                }
                let readings = samples[sourceIndex]
                var start = 0
                var current: Int?
                for index in 1..<line.count {
                    let i = index + offset
                    let value: Double?
                    if mode == .speed {
                        let meters = MKMapPoint(raw[i - 1]).distance(to: MKMapPoint(raw[i]))
                        value = readings[i - 1].speed(to: readings[i], meters: meters)
                    } else if let first = readings[i - 1].altitude, let second = readings[i].altitude {
                        value = (first + second) / 2
                    } else {
                        value = nil
                    }
                    let band = mode.band(value)
                    if let current, current != band {
                        let points = Array(line[start..<index])
                        groups[current, default: []].append(MKPolyline(coordinates: points, count: points.count))
                        start = index - 1
                    }
                    current = band
                }
                let tail = Array(line[start...])
                groups[current ?? -1, default: []].append(MKPolyline(coordinates: tail, count: tail.count))
            }
            for (band, lines) in groups {
                let overlay = MKMultiPolyline(lines)
                overlay.title = String(band)
                tracks.append(overlay)
                map.addOverlay(overlay, level: .aboveRoads)
            }
            combined = nil
            updateDecorations(on: map)
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            updateDecorations(on: mapView)
        }

        private func updateDecorations(on map: MKMapView) {
            map.removeAnnotations(arrows)
            arrows.removeAll()
            let lines = projected.lines
            guard let start = lines.first?.first, let end = lines.last?.last else {
                map.removeAnnotations(markers)
                markers.removeAll()
                return
            }
            let a = map.convert(start, toPointTo: map)
            let b = map.convert(end, toPointTo: map)
            let merge = hypot(a.x - b.x, a.y - b.y) < 38
            if combined != merge {
                combined = merge
                map.removeAnnotations(markers)
                let first = samples.first?.first?.timestamp
                let last = samples.last?.last?.timestamp
                markers = [TrackMarker(start, role: merge ? .both : .start, times: merge ? [first, last] : [first])]
                if !merge { markers.append(TrackMarker(end, role: .end, times: [last])) }
                // Keep split display pieces aligned with their source segment.
                var sourceIndex = 0
                var offset = 0
                for (index, line) in lines.enumerated() {
                    while sourceIndex < samples.count, offset >= samples[sourceIndex].count {
                        sourceIndex += 1
                        offset = 0
                    }
                    defer { offset += line.count }
                    guard index > 0, let point = line.first,
                          index < lines.count - 1 || line.count > 1 else { continue }
                    let sample = offset == 0 && samples.indices.contains(sourceIndex) ? samples[sourceIndex].first : nil
                    let role: TrackMarker.Role
                    switch sample?.segmentReason {
                    case "resume": role = .resumed
                    case "app_recovered": role = .reopened
                    case "signal_recovered": role = .signal
                    default:
                        guard line.count == 1 else { continue }
                        role = .isolated
                    }
                    markers.append(TrackMarker(point, role: role, times: [sample?.timestamp]))
                }
                map.addAnnotations(markers)
            }
            guard map.isUserInteractionEnabled, map.bounds.width > 0 else { return }
            let visible = map.visibleMapRect
            let excluded = map.annotations.compactMap { annotation -> CGPoint? in
                guard annotation is TrackMarker || annotation is HikingWaypointAnnotation else { return nil }
                return map.convert(annotation.coordinate, toPointTo: map)
            }
            var occupied = Set<Int>()
            for line in lines where line.count > 1 {
                var remaining: CGFloat = 52
                for (from, to) in zip(line, line.dropFirst()) {
                    let p = MKMapPoint(from), q = MKMapPoint(to)
                    guard visible.contains(p) || visible.contains(q) else { continue }
                    let origin = map.convert(from, toPointTo: map)
                    let target = map.convert(to, toPointTo: map)
                    let dx = target.x - origin.x, dy = target.y - origin.y
                    let length = hypot(dx, dy)
                    guard length.isFinite, length > 0 else { continue }
                    if remaining <= length {
                        let fraction = remaining / length
                        let center = CGPoint(x: origin.x + dx * fraction, y: origin.y + dy * fraction)
                        remaining = 80 - (length - remaining).truncatingRemainder(dividingBy: 80)
                        guard map.bounds.contains(center),
                              !excluded.contains(where: { hypot($0.x - center.x, $0.y - center.y) < 32 }),
                              occupied.insert(Int(center.x / 32) + 10000 * Int(center.y / 32)).inserted else { continue }
                        let arrow = DirectionArrow()
                        arrow.coordinate = map.convert(center, toCoordinateFrom: map)
                        arrow.angle = atan2(dy, dx)
                        arrows.append(arrow)
                    } else {
                        remaining -= length
                    }
                }
            }
            map.addAnnotations(arrows)
        }

        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let arrow = annotation as? DirectionArrow {
                let view = map.dequeueReusableAnnotationView(withIdentifier: "direction")
                    ?? MKAnnotationView(annotation: arrow, reuseIdentifier: "direction")
                view.annotation = arrow
                view.image = UIImage(systemName: "chevron.right", withConfiguration:
                    UIImage.SymbolConfiguration(pointSize: 11, weight: .black))?.withTintColor(.white, renderingMode: .alwaysOriginal)
                view.transform = CGAffineTransform(rotationAngle: arrow.angle)
                view.layer.shadowColor = UIColor.black.cgColor
                view.layer.shadowOpacity = 0.9
                view.layer.shadowOffset = .zero
                view.layer.shadowRadius = 1.5
                view.isEnabled = false
                view.isAccessibilityElement = false
                view.displayPriority = .defaultLow
                return view
            }
            if let marker = annotation as? TrackMarker { return marker.view(in: map) }
            return layer.view(for: annotation, on: map)
        }

        func mapView(_ map: MKMapView, didSelect view: MKAnnotationView) {
            layer.selectCluster(view.annotation, on: map)
        }

        func mapView(_ map: MKMapView, annotationView view: MKAnnotationView,
                     calloutAccessoryControlTapped control: UIControl) {
            layer.open(view.annotation)
        }

        func mapView(_ map: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let line = overlay as? MKMultiPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let renderer = MKMultiPolylineRenderer(multiPolyline: line)
            let band = Int(line.title ?? "") ?? -2
            renderer.strokeColor = band == -2 ? .systemGreen : band == -1 ? .systemGray : HikingMapMode.colors[band]
            if band == -1 { renderer.lineDashPattern = [5, 3] }
            renderer.lineWidth = 4
            renderer.lineJoin = .round
            renderer.lineCap = .round
            return renderer
        }
    }
}

private final class SavedRouteCanvas: MKMapView {
    var bottomInset: CGFloat = 0
    var markerClearance: CGFloat = 0
    var pendingExtent: MKMapRect?

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let rect = pendingExtent, bounds.width > 0, bounds.height > 0 else { return }
        pendingExtent = nil
        let padding = min(isUserInteractionEnabled ? 48 : 16, min(bounds.width, bounds.height) / 5)
        setVisibleMapRect(rect, edgePadding: .init(top: max(padding, min(markerClearance, bounds.height * 0.3)), left: padding, bottom: min(padding + bottomInset, bounds.height / 2), right: padding),
                          animated: false)
    }
}

private nonisolated final class DirectionArrow: MKPointAnnotation {
    var angle: CGFloat = 0
}

private nonisolated final class TrackMarker: MKPointAnnotation {
    enum Role: String {
        case start = "起点", end = "终点", both = "起终点", isolated = "孤立定位点"
        case resumed = "暂停后继续", reopened = "重新打开后继续", signal = "定位恢复"
    }

    let role: Role

    init(_ point: CLLocationCoordinate2D, role: Role, times: [Double?]) {
        self.role = role
        super.init()
        coordinate = point
        title = L10n.ui(role.rawValue)
        let stamps = times.compactMap { $0 }.map {
            Date(timeIntervalSince1970: $0).formatted(date: .omitted, time: .standard)
        }
        subtitle = stamps.isEmpty ? nil : stamps.joined(separator: " – ")
    }

    @MainActor func view(in map: MKMapView) -> MKAnnotationView {
        let key = "track-" + role.rawValue
        let marker = map.dequeueReusableAnnotationView(withIdentifier: key) as? MKMarkerAnnotationView
            ?? MKMarkerAnnotationView(annotation: self, reuseIdentifier: key)
        marker.annotation = self
        marker.accessibilityLabel = [title, subtitle].compactMap { $0 }.joined(separator: " ")
        marker.displayPriority = [.start, .end, .both].contains(role) ? .required : .defaultLow
        marker.canShowCallout = true
        marker.clusteringIdentifier = nil
        switch role {
        case .start: marker.glyphText = L10n.ui("起"); marker.markerTintColor = .systemGreen
        case .end: marker.glyphImage = UIImage(systemName: "flag.checkered"); marker.markerTintColor = .systemRed
        case .both: marker.glyphText = L10n.ui("起终"); marker.markerTintColor = .systemIndigo
        case .resumed, .reopened, .signal:
            marker.glyphImage = UIImage(systemName: role == .signal ? "location.fill" : "play.fill")
            marker.markerTintColor = .systemOrange
            marker.titleVisibility = .hidden
        case .isolated:
            marker.glyphImage = UIImage(systemName: "dot.circle")
            marker.markerTintColor = .systemGray
            marker.titleVisibility = .hidden
        }
        return marker
    }
}
