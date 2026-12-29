import SceneKit
import MapKit
import SwiftUI

private final class ReplayMapCanvas: MKMapView {
    var refit: ((MKMapView) -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        refit?(self)
    }
}

/// A route print while MapKit is fetching tiles. The rings follow the recorded
/// polyline at equal distances, without inventing terrain or joining GPS gaps.
private nonisolated final class RecapPaper: NSObject, MKOverlay {
    let boundingMapRect = MKMapRect.world
    let coordinate = CLLocationCoordinate2D(latitude: 0, longitude: 0)
    let strokes: [[MKMapPoint]]

    init(_ path: HikingReplayPath) {
        strokes = path.parts.map { part in
            var result: [MKMapPoint] = []
            let interval = max(1, part.count / 600)
            for index in part.indices where index.isMultiple(of: interval) || index == part.count - 1 {
                result.append(MKMapPoint(part[index].coordinate))
            }
            return result
        }
    }
}

private nonisolated final class RecapPaperRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let paper = overlay as? RecapPaper, zoomScale > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setFillColor(red: 0.92, green: 0.97, blue: 0.925, alpha: 1)
        context.fill(rect(for: mapRect))
        let line = CGMutablePath()
        for points in paper.strokes {
            line.addLines(between: points.map { point(for: $0) })
        }
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for band in (1...10).reversed() {
            let width = CGFloat(band * 44) / zoomScale
            context.addPath(line)
            context.setLineWidth(width)
            context.setStrokeColor(red: 0.32, green: 0.70, blue: 0.56, alpha: 0.26)
            context.strokePath()
            context.addPath(line)
            context.setLineWidth(width - 1.6 / zoomScale)
            let shade = CGFloat(band) * 0.012
            context.setStrokeColor(red: 0.79 + shade, green: 0.91 + shade * 0.45, blue: 0.81 + shade, alpha: 1)
            context.strokePath()
        }
    }
}

struct HikingReplayMap: UIViewRepresentable {
    let path: HikingReplayPath
    let progress: Double
    let overview: Bool
    let look: TrailLook
    let celebration: Double
    let sound: Bool
    let resting: Bool
    let poseTime: Double?
    let photo: URL?
    var stops: [HikingReplayStop] = []

    func makeCoordinator() -> Coordinator { Coordinator(path: path, stops: stops, look: look) }

    func makeUIView(context: Context) -> MKMapView {
        let map = ReplayMapCanvas()
        map.refit = { [weak coordinator = context.coordinator] map in
            coordinator?.refitIfNeeded(map)
        }
        map.isUserInteractionEnabled = false
        map.showsCompass = false
        map.delegate = context.coordinator
        context.coordinator.install(on: map)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.show(progress, overview: overview, celebration: celebration,
                                 sound: sound, resting: resting, poseTime: poseTime, photo: photo, map: map)
    }

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) {
        map.delegate = nil
        coordinator.walker.scene = nil
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        let path: HikingReplayPath
        let walker: HikingReplayWalker
        private let traveler = UIView()
        private let start = MKPointAnnotation()
        private let finish = MKPointAnnotation()
        private let summit = MKPointAnnotation()
        private var lines: [MKPolyline] = []
        private var indices: [ObjectIdentifier: Int] = [:]
        private var bounds = MKMapRect.null
        private var paper: RecapPaper?
        private var previous: HikingReplayPath.Frame?
        private var lastProgress = -1.0
        private var lastTime = CACurrentMediaTime()
        private var facing = 0.0
        private var phase = 0.0
        private var slope = 0.0
        private var strength = 0.0
        private let shadow = UIView()
        private let flash = UIView()
        private var card: UIView?
        private var displayedPhoto: URL?
        private var size = CGSize.zero

        private nonisolated final class Stop: MKPointAnnotation {
            let item: HikingReplayStop
            @MainActor init(_ item: HikingReplayStop) {
                self.item = item
                super.init()
                coordinate = item.coordinate
                title = item.title
            }
        }
        private let stops: [Stop]
        private var revealed = 0

        init(path: HikingReplayPath, stops: [HikingReplayStop], look: TrailLook) {
            walker = HikingReplayWalker(look: look)
            self.path = path
            self.stops = stops.map(Stop.init)
        }

        private func configure(_ view: MKAnnotationView?, stop: Stop) {
            guard let view, let url = stop.item.photo else { return }
            let size = CGSize(width: 48, height: 48)
            view.subviews.forEach { $0.removeFromSuperview() }
            view.bounds.size = size
            view.centerOffset = CGPoint(x: 0, y: -size.height / 2 - 4)
            view.displayPriority = .defaultHigh
            view.zPriority = .defaultSelected
            let content = UIHostingConfiguration {
                HikingWaypointThumbnail(url: url, pixels: 180)
                    .overlay(alignment: .bottomTrailing) {
                        if stop.item.group.count > 1 {
                            Text("\(stop.item.group.count)").font(.caption2.bold()).foregroundStyle(.white)
                                .padding(4).background(.black.opacity(0.65), in: Circle()).padding(2)
                        }
                    }
                    .clipShape(.rect(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white, lineWidth: 2))
            }.margins(.all, 0).makeContentView()
            content.frame = view.bounds
            view.addSubview(content)
        }

        func mapViewDidFinishRenderingMap(_ mapView: MKMapView, fullyRendered: Bool) {
            guard fullyRendered, let paper, previous != nil else { return }
            self.paper = nil
            mapView.removeOverlay(paper)
        }

        func install(on map: MKMapView) {
            let background = RecapPaper(path)
            paper = background
            map.addOverlay(background, level: .aboveLabels)
            for (index, part) in path.parts.enumerated() {
                let coords = part.map(\.coordinate)
                let base = MKPolyline(coordinates: coords, count: coords.count)
                let trace = MKPolyline(coordinates: coords, count: coords.count)
                lines.append(trace)
                indices[ObjectIdentifier(trace)] = index
                indices[ObjectIdentifier(base)] = index
                bounds = bounds.union(base.boundingMapRect)
                map.addOverlays([base, trace], level: .aboveLabels)
            }
            start.coordinate = path.frame(at: 0).coordinate
            finish.coordinate = path.frame(at: 1).coordinate
            map.overrideUserInterfaceStyle = .light
            let config = MKStandardMapConfiguration(elevationStyle: .flat)
            config.pointOfInterestFilter = .excludingAll
            map.preferredConfiguration = config
            shadow.backgroundColor = UIColor.black.withAlphaComponent(0.32)
            shadow.layer.shadowColor = UIColor.black.cgColor
            shadow.layer.shadowOpacity = 0.55
            shadow.layer.shadowRadius = 3
            shadow.layer.shadowOffset = .zero
            traveler.isUserInteractionEnabled = false
            traveler.addSubview(shadow)
            traveler.addSubview(walker)
            flash.backgroundColor = .white
            flash.layer.shadowColor = UIColor.white.cgColor
            flash.layer.shadowOpacity = 1
            flash.layer.shadowRadius = 10
            flash.alpha = 0
            traveler.addSubview(flash)
            map.addSubview(traveler)
            map.addAnnotations([start, finish])
            size = .zero
            if let peak = path.peak, peak.distance > 30, path.length - peak.distance > 30 {
                summit.coordinate = peak.coordinate
                summit.title = L10n.ui("最高点 · {1} m", "\(Int(peak.altitude.rounded()))")
                map.addAnnotation(summit)
            }
        }

        private func amount(_ i: Int, _ frame: HikingReplayPath.Frame) -> CGFloat {
            if i == frame.part { return frame.stroke }
            return i < frame.part ? 1 : 0
        }

        private func turn(from current: Double, toward target: Double, elapsed: Double,
                          response: Double, limit: Double, deadZone: Double) -> Double {
            let delta = (target - current) * .pi / 180
            let degrees = atan2(sin(delta), cos(delta)) * 180 / .pi
            guard abs(degrees) > deadZone else { return current }
            let step = degrees * (1 - exp(-elapsed / response))
            return current + max(-limit * elapsed, min(limit * elapsed, step))
        }

        // Sample within the current recording segment, even at a gap or privacy cut.
        private func sample(_ part: Int, meters: Double) -> MKMapPoint {
            let segment = path.parts[part]
            let start = segment[0]
            let end = segment[segment.count - 1]
            if meters <= start.distance { return MKMapPoint(start.coordinate) }
            if meters >= end.distance { return MKMapPoint(end.coordinate) }
            return MKMapPoint(path.frame(at: meters / path.length).coordinate)
        }

        private func course(_ part: Int, meters: Double, behind: Double, ahead: Double,
                            fallback: Double) -> Double {
            let a = sample(part, meters: meters - behind)
            let b = sample(part, meters: meters + ahead)
            guard a.distance(to: b) > 2 else { return fallback }
            return atan2(b.x - a.x, a.y - b.y) * 180 / .pi
        }

        // Project every footfall into a single north-up viewport. No camera or annotation
        // animations compete with the replay clock, even at switchbacks and photo stops.
        func show(_ progress: Double, overview: Bool, celebration: Double, sound: Bool,
                  resting: Bool, poseTime: Double?, photo: URL?, map: MKMapView) {
            let frame = path.frame(at: progress)
            let now = CACurrentMediaTime()
            let elapsed = min(0.08, max(0, now - lastTime))
            lastTime = now
            let old = previous?.part ?? 0
            let reset = previous == nil || progress < lastProgress || frame.part != old
            let moved = progress > lastProgress
            previous = frame
            lastProgress = progress
            refitIfNeeded(map)
            for i in min(old, frame.part)...max(old, frame.part) {
                (map.renderer(for: lines[i]) as? MKPolylineRenderer)?.strokeEnd = amount(i, frame)
            }
            // Keep the next photograph a surprise until the shutter fires. Reset on replay.
            if progress == 0 && revealed > 0 {
                map.removeAnnotations(Array(stops.prefix(revealed)))
                revealed = 0
            }
            while revealed < stops.count {
                let stop = stops[revealed]
                let meters = progress * path.length
                let takingPhoto = poseTime != nil && stop.item.photo != nil && abs(stop.item.distance - meters) < 1
                guard overview || (stop.item.distance <= meters + 0.01 && !takingPhoto) else { break }
                map.addAnnotation(stop)
                revealed += 1
            }
            traveler.isHidden = overview
            guard !overview else {
                updatePhoto(nil, at: .zero, map: map)
                return
            }
            let range = max(6, path.length * 0.018)
            let direction = course(frame.part, meters: progress * path.length, behind: range, ahead: range,
                                   fallback: reset ? frame.bearing : facing)
            if reset {
                facing = direction
                phase = 0
                strength = 0
                slope = 0
            }
            let walking = !resting && progress > 0 && progress < 1
            strength += ((walking ? 1.0 : 0.0) - strength) * (1 - exp(-elapsed / 0.09))
            if walking && moved {
                facing = turn(from: facing, toward: direction, elapsed: elapsed, response: 0.20,
                              limit: 145, deadZone: 5)
                slope += ((path.grade(at: progress) ?? 0) - slope) * (1 - exp(-elapsed / 0.38))
                let step = Int(phase * 2)
                phase += elapsed * (1.08 - min(0.22, abs(slope) * 0.005))
                if sound && step != Int(phase * 2) { RecapSounds.play("step") }
            }
            walker.pose(phase: phase, heading: facing, walking: strength > 0.01, grade: slope,
                        celebration: celebration, poseTime: poseTime, strength: strength)
            let t = poseTime ?? 0
            let focus = max(0, min(1, t / 0.45, (HikingRecapTimeline.photoDuration - t) / 0.48))
            let scale = 1 + 0.65 * focus * focus * (3 - 2 * focus) + 0.2 * min(1, celebration * 3)
            let feet = map.convert(frame.coordinate, toPointTo: map)
            guard feet.x.isFinite && feet.y.isFinite else { return }
            let side: CGFloat = min(70, map.bounds.width * 0.19)
            // Keep the SceneKit drawable at a constant resolution while the actor leans in.
            let canvas = side * 1.65
            traveler.center = feet
            traveler.transform = CGAffineTransform(scaleX: scale / 1.65, y: scale / 1.65)
            walker.frame = CGRect(x: -canvas / 2, y: -canvas * 0.90, width: canvas, height: canvas)
            shadow.frame = CGRect(x: -canvas * 0.17, y: -3, width: canvas * 0.34, height: 6)
            shadow.layer.cornerRadius = 3
            flash.frame = CGRect(x: -8, y: -canvas * 0.62, width: 16, height: 16)
            flash.layer.cornerRadius = 8
            flash.alpha = max(0, 1 - abs(t - HikingRecapTimeline.shutter) / 0.10)
            map.bringSubviewToFront(traveler)
            updatePhoto(photo, at: feet, map: map)
        }

        private func updatePhoto(_ url: URL?, at feet: CGPoint, map: MKMapView) {
            guard displayedPhoto != url else { return }
            displayedPhoto = url
            if let old = card {
                UIView.animate(withDuration: 0.22) {
                    old.alpha = 0
                    old.center = feet
                    old.transform = CGAffineTransform(scaleX: 0.15, y: 0.15)
                } completion: { _ in old.removeFromSuperview() }
                card = nil
            }
            guard let url else { return }
            let view = UIHostingConfiguration {
                HikingWaypointThumbnail(url: url, pixels: 900)
                    .clipShape(.rect(cornerRadius: 9)).padding(4)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
            }.margins(.all, 0).makeContentView()
            let placement = photoPlacement(at: feet, map: map)
            view.bounds.size = placement.size
            view.center = feet
            view.layer.shadowOpacity = 0.2
            view.layer.shadowRadius = 9
            view.layer.shadowOffset = CGSize(width: 0, height: 5)
            view.transform = CGAffineTransform(scaleX: 0.12, y: 0.12)
            view.alpha = 0
            map.addSubview(view)
            card = view
            UIView.animate(withDuration: 0.29, delay: 0, options: .curveEaseOut) {
                view.center = CGPoint(x: placement.midX, y: placement.midY)
                view.transform = CGAffineTransform(rotationAngle: -0.055)
                view.alpha = 1
            }
        }

        // Score a small grid only at shutter time. Prefer a clear patch beside the hiker.
        private func photoPlacement(at feet: CGPoint, map: MKMapView) -> CGRect {
            let samples = (0...96).map { index in
                map.convert(path.frame(at: Double(index) / 96).coordinate, toPointTo: map)
            }
            let actor = CGRect(x: feet.x - 42, y: feet.y - 112, width: 84, height: 125)
            var best = CGRect.zero
            var penalty = CGFloat.infinity
            for fraction: CGFloat in [0.58, 0.49, 0.40] {
                let w = min(size.width * fraction, size.height * 0.35)
                let h = w * 0.65
                for row in 0...8 {
                    let y = 88 + max(0, size.height - 218 - h) * CGFloat(row) / 8
                    for column in 0...4 {
                        let x = 18 + (size.width - w - 36) * CGFloat(column) / 4
                        let rect = CGRect(x: x, y: y, width: w, height: h)
                        let padded = rect.insetBy(dx: -12, dy: -12)
                        var score = hypot(rect.midX - feet.x, rect.midY - feet.y) - w * 2
                        if padded.intersects(actor) { score += 100_000 }
                        for point in samples where padded.contains(point) { score += 500 }
                        if score < penalty {
                            best = rect
                            penalty = score
                        }
                    }
                }
            }
            return best
        }

        fileprivate func refitIfNeeded(_ map: MKMapView) {
            guard !map.bounds.isEmpty, size != map.bounds.size, !bounds.isNull else { return }
            size = map.bounds.size
            let margin = MKMapPointsPerMeterAtLatitude(bounds.origin.coordinate.latitude) * min(40, path.length * 0.04)
            let rect = bounds.insetBy(dx: -margin, dy: -margin)
            let padding = UIEdgeInsets(top: min(162, size.height * 0.25), left: 60,
                                       bottom: min(278, size.height * 0.39), right: 60)
            map.setVisibleMapRect(rect, edgePadding: padding, animated: false)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if overlay is RecapPaper { return RecapPaperRenderer(overlay: overlay) }
            guard let line = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let renderer = MKPolylineRenderer(polyline: line)
            renderer.lineWidth = 5
            renderer.lineCap = .round
            renderer.lineJoin = .round
            if let i = indices[ObjectIdentifier(line)] {
                if lines[i] === line {
                    renderer.strokeColor = UIColor(red: 1, green: 0.39, blue: 0.10, alpha: 1)
                    renderer.strokeEnd = previous.map { amount(i, $0) } ?? 0
                } else {
                    renderer.strokeColor = UIColor(red: 0.06, green: 0.34, blue: 0.26, alpha: 0.78)
                    renderer.lineWidth = 4
                }
            } else {
                renderer.strokeColor = UIColor.white.withAlphaComponent(0.62)
            }
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation is MKClusterAnnotation {
                let group = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: nil)
                group.markerTintColor = .systemTeal
                group.titleVisibility = .hidden
                return group
            }
            if let stop = annotation as? Stop {
                if stop.item.photo != nil {
                    let pin = MKAnnotationView(annotation: stop, reuseIdentifier: nil)
                    pin.clusteringIdentifier = "hikePhotos"
                    configure(pin, stop: stop)
                    return pin
                }
                let flag = MKMarkerAnnotationView(annotation: stop, reuseIdentifier: nil)
                flag.markerTintColor = .systemOrange
                flag.glyphImage = UIImage(systemName: stop.item.symbol) ?? UIImage(systemName: "flag.fill")
                flag.titleVisibility = .hidden
                return flag
            }
            if annotation === start || annotation === finish {
                let pin = MKAnnotationView(annotation: annotation, reuseIdentifier: nil)
                let end = annotation === finish
                let side: CGFloat = end ? 30 : 20
                pin.bounds.size = CGSize(width: side, height: side)
                pin.layer.cornerRadius = side / 2
                pin.layer.borderWidth = 3
                pin.layer.borderColor = UIColor.white.cgColor
                pin.backgroundColor = UIColor(red: 0.02, green: 0.4, blue: 0.24, alpha: 1)
                pin.displayPriority = .required
                pin.layer.shadowOpacity = 0.2
                pin.layer.shadowRadius = 3
                pin.layer.shadowOffset = CGSize(width: 0, height: 1)
                if end {
                    pin.zPriority = .defaultSelected
                    let flag = UIImageView(image: UIImage(systemName: "flag.checkered"))
                    flag.frame = pin.bounds.insetBy(dx: 7, dy: 7)
                    flag.contentMode = .scaleAspectFit
                    flag.tintColor = .white
                    pin.addSubview(flag)
                }
                return pin
            }
            let marker = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: nil)
            marker.markerTintColor = .systemIndigo
            marker.glyphImage = UIImage(systemName: "mountain.2.fill")
            marker.titleVisibility = .visible
            return marker
        }
    }
}
