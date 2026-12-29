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

/// One continuous progress scale, separate subpaths for GPS gaps. Rendering on the
/// main layer tree keeps the line visible independently of MapKit tile scheduling.
final class ReplayRouteInk: UIView {
    private let outline = CAShapeLayer()
    private let remaining = CAShapeLayer()
    private let covered = CAShapeLayer()
    private let geometry = CGMutablePath()
    private let origin: MKMapPoint
    private let offsets: [Double]
    private let lengths: [Double]
    private let total: Double
    let extent: MKMapRect

    init(path: HikingReplayPath) {
        let start = MKMapPoint(path.parts[0][0].coordinate)
        origin = start
        var starts = [Double](), spans = [Double]()
        var sum = 0.0
        for part in path.parts {
            starts.append(sum)
            let length = part.last?.projected ?? 0
            spans.append(length)
            sum += length
            for (index, vertex) in part.enumerated() {
                let point = MKMapPoint(vertex.coordinate)
                let local = CGPoint(x: point.x - start.x, y: point.y - start.y)
                if index == 0 { geometry.move(to: local) } else { geometry.addLine(to: local) }
            }
        }
        let rect = geometry.boundingBoxOfPath
        extent = MKMapRect(x: start.x + rect.minX, y: start.y + rect.minY,
                           width: rect.width, height: rect.height)
        offsets = starts
        lengths = spans
        total = max(sum, 1e-12)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        for stroke in [outline, remaining, covered] {
            stroke.fillColor = nil
            stroke.lineCap = .round
            stroke.lineJoin = .round
            layer.addSublayer(stroke)
        }
        outline.strokeColor = UIColor.white.withAlphaComponent(0.95).cgColor
        remaining.strokeColor = UIColor(red: 0.04, green: 0.34, blue: 0.25, alpha: 1).cgColor
        covered.strokeColor = UIColor(red: 1, green: 0.36, blue: 0.06, alpha: 1).cgColor
        covered.strokeEnd = 0
    }

    required init?(coder: NSCoder) { nil }
    var hasRoute: Bool { remaining.path?.isEmpty == false }
    var progress: CGFloat { covered.strokeEnd }

    func project(in map: MKMapView) {
        let visible = map.visibleMapRect
        guard visible.width > 0, visible.height > 0, !visible.isNull else { return }
        let sx = map.bounds.width / visible.width
        let sy = map.bounds.height / visible.height
        var transform = CGAffineTransform(a: sx, b: 0, c: 0, d: sy,
                                          tx: (origin.x - visible.minX) * sx,
                                          ty: (origin.y - visible.minY) * sy)
        let projected = geometry.copy(using: &transform)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = map.bounds
        let width = min(5, max(3, map.bounds.height / 130))
        for stroke in [outline, remaining, covered] {
            stroke.frame = bounds
            stroke.path = projected
            stroke.lineWidth = stroke === outline ? width + 2.6 : width
        }
        CATransaction.commit()
    }

    func advance(_ frame: HikingReplayPath.Frame) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        covered.strokeEnd = (offsets[frame.part] + lengths[frame.part] * frame.stroke) / total
        CATransaction.commit()
    }
}

struct HikingReplayMap: UIViewRepresentable {
    let path: HikingReplayPath
    let progress: Double
    let overview: Bool
    let look: TrailLook
    let celebration: Double
    let cheerTime: Double
    let sound: Bool
    let resting: Bool
    let poseTime: Double?
    let photo: URL?
    var stops: [HikingReplayStop] = []
    let highlights: [URL]

    func makeCoordinator() -> Coordinator { Coordinator(path: path, stops: stops, look: look) }

    func makeUIView(context: Context) -> MKMapView {
        let map = ReplayMapCanvas()
        map.refit = { [weak coordinator = context.coordinator] map in
            coordinator?.refitIfNeeded(map)
        }
        map.isUserInteractionEnabled = false
        map.showsCompass = false
        map.delegate = context.coordinator
        context.coordinator.install(on: map, highlights: highlights)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.show(progress, overview: overview, celebration: celebration, cheerTime: cheerTime,
                                 sound: sound, resting: resting, poseTime: poseTime, photo: photo, map: map)
    }

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) {
        map.delegate = nil
        coordinator.clearTransition()
        coordinator.walker.scene = nil
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        let path: HikingReplayPath
        let walker: HikingReplayWalker
        private let traveler = UIView()
        private let start = MKPointAnnotation()
        private let finish = MKPointAnnotation()
        private let summit = MKPointAnnotation()
        private let ink: ReplayRouteInk
        private var lastPart = 0
        private var coordinate: CLLocationCoordinate2D?
        private var actorScale = 1.0
        private var jumpHeight = 0.0
        private var projectedRect = CGRect.null
        private var fitting = false
        private var preparing: Task<Void, Never>?
        private var transitionTiles: MKMapSnapshotter.Snapshot?
        private let transitionView = UIImageView()
        private var finishing = false
        private let sparkles = (0..<7).map { _ in UIView() }
        private var lastProgress = -1.0
        private var lastTime = CACurrentMediaTime()
        private var facing = 0.0
        private var phase = 0.0
        private var cadence = 1.0
        private var slope = 0.0
        private var strength = 0.0
        private let shadow = UIView()
        private let flash = UIView()
        private var card: UIView?
        private var displayedPhoto: URL?
        private var previews: [URL: UIImage] = [:]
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
            ink = ReplayRouteInk(path: path)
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

        func install(on map: MKMapView, highlights: [URL] = []) {
            map.addSubview(ink)
            // Only the two timed shots need a large thumbnail before the shutter.
            for url in highlights {
                Task { [weak self] in
                    let image = await HikingImageDecoder.shared.image(at: url, pixels: 900)
                    self?.previews[url] = image
                }
            }
            for (index, spark) in sparkles.enumerated() {
                spark.backgroundColor = [UIColor.systemOrange, .systemYellow, .white, .systemTeal][index % 4]
                spark.bounds.size = CGSize(width: 4, height: 9)
                spark.layer.cornerRadius = 2
                spark.isHidden = true
                traveler.addSubview(spark)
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
        func show(_ progress: Double, overview: Bool, celebration: Double, cheerTime: Double, sound: Bool,
                  resting: Bool, poseTime: Double?, photo: URL?, map: MKMapView) {
            let frame = path.frame(at: progress)
            let now = CACurrentMediaTime()
            let elapsed = min(0.08, max(0, now - lastTime))
            lastTime = now
            let reset = lastProgress < 0 || progress < lastProgress || frame.part != lastPart
            let travel = reset ? 0 : max(0, progress - lastProgress) * path.length
            let moved = progress > lastProgress
            lastPart = frame.part
            lastProgress = progress
            finishing = overview
            coordinate = frame.coordinate
            refitIfNeeded(map)
            ink.advance(frame)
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
            traveler.isHidden = !walker.ready
            // Anticipation, takeoff, landing and a softer rebound.
            let flight = min(1, max(0, (cheerTime - 0.24) / 0.58))
            let jump = 4 * flight * (1 - flight)
            let crouch = max(0, 1 - abs(cheerTime - 0.15) / 0.11)
                       + 0.7 * max(0, 1 - abs(cheerTime - 0.89) / 0.09)
            let burst = min(1, max(0, (cheerTime - 0.33) / 0.78))
            for (i, spark) in sparkles.enumerated() {
                spark.isHidden = burst <= 0 || burst >= 1
                guard !spark.isHidden else { continue }
                let angle = (Double(i) - 3) * 0.48
                let radius = 30 + 54 * (1 - pow(1 - burst, 2))
                spark.center = CGPoint(x: sin(angle) * radius, y: -82 - cos(angle) * radius + 24 * burst * burst)
                spark.transform = CGAffineTransform(rotationAngle: angle + burst * 3)
                spark.alpha = min(1, (1 - burst) * 3)
            }
            let range = max(6, path.length * 0.013)
            let direction = course(frame.part, meters: progress * path.length, behind: range * 0.7, ahead: range * 1.35,
                                   fallback: reset ? frame.bearing : facing)
            if reset {
                facing = direction
                phase = 0
                strength = 0
                slope = 0
            }
            let walking = !resting && progress > 0 && progress < 1
            strength += ((walking ? 1.0 : 0.0) - strength) * (1 - exp(-elapsed / 0.09))
            if walking && moved && !reset {
                facing = turn(from: facing, toward: direction, elapsed: elapsed, response: 0.20,
                              limit: 175, deadZone: 4)
                slope += ((path.grade(at: progress) ?? 0) - slope) * (1 - exp(-elapsed / 0.38))
                let step = Int(phase * 2)
                let speed = map.bounds.width / max(1, map.visibleMapRect.width)
                    * MKMapPointsPerMeterAtLatitude(frame.coordinate.latitude)
                let strideRate = min(1.65, max(0.68, speed * travel / max(elapsed, 0.001) / 36))
                cadence += (strideRate - cadence) * (1 - exp(-elapsed / 0.24))
                phase += elapsed * cadence / (1 + min(0.22, abs(slope) / 180))
                if sound && step != Int(phase * 2) { RecapSounds.play("step") }
            }
            walker.pose(phase: phase, heading: facing, walking: strength > 0.01, grade: slope,
                        celebration: celebration, poseTime: poseTime, strength: strength,
                        cheerTime: cheerTime, jump: jump, crouch: crouch)
            let t = poseTime ?? 0
            let focus = max(0, min(1, t / 0.45, (HikingRecapTimeline.photoDuration - t) / 0.48))
            let scale = 1 + 0.65 * focus * focus * (3 - 2 * focus) + 0.2 * min(1, celebration * 3)
            flash.alpha = max(0, 1 - abs(t - HikingRecapTimeline.shutter) / 0.09)
            actorScale = scale
            jumpHeight = jump
            positionActor(in: map)
            updatePhoto(photo, at: traveler.center, map: map)
        }

        private func positionActor(in map: MKMapView) {
            guard let coordinate, !map.bounds.isEmpty else { return }
            let feet = map.convert(coordinate, toPointTo: map)
            guard feet.x.isFinite && feet.y.isFinite else { return }
            let blend = min(1, max(0, (map.bounds.height - 236) / 500))
            let height = 56 + (70 * actorScale - 56) * blend
            let canvas: CGFloat = 116
            let factor = height / canvas
            let lift = 18 * jumpHeight
            traveler.center = feet
            traveler.transform = CGAffineTransform(scaleX: factor, y: factor)
            walker.frame = CGRect(x: -canvas / 2, y: -canvas * 0.90 - lift / factor, width: canvas, height: canvas)
            shadow.frame = CGRect(x: -19, y: -3, width: 38, height: 6)
            shadow.layer.cornerRadius = 3
            shadow.alpha = 1 - 0.58 * jumpHeight
            flash.frame = CGRect(x: -6, y: -canvas * 0.66, width: 12, height: 12)
            flash.layer.cornerRadius = 8
            map.bringSubviewToFront(traveler)
            let reserved = CGRect(x: feet.x - height * 0.36, y: feet.y - height - lift,
                                  width: height * 0.72, height: height + lift + 7)
            for annotation in map.annotations(in: map.visibleMapRect) {
                guard let pin = annotation as? MKAnnotation, let view = map.view(for: pin) else { continue }
                let point = map.convert(pin.coordinate, toPointTo: map)
                let box = CGRect(x: point.x - 22, y: point.y - 46, width: 44, height: 60)
                let overlaps = reserved.intersects(box)
                view.alpha = overlaps ? 0 : 1
            }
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
            let preview = previews[url]
            let view = UIHostingConfiguration {
                Group {
                    if let preview {
                        Image(uiImage: preview).resizable().scaledToFill()
                    } else {
                        HikingWaypointThumbnail(url: url, pixels: 900)
                    }
                }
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

        // Cover both viewport aspect ratios with one georeferenced MapKit render.
        // No screen capture, annotations, route or avatar are baked into these tiles.
        private func prepareTransition(_ map: MKMapView) {
            guard preparing == nil, !finishing, size.height > 300 else { return }
            let visible = map.visibleMapRect
            let side = max(visible.width, visible.height, ink.extent.height * 4.5) * 1.12
            let options = MKMapSnapshotter.Options()
            options.mapRect = MKMapRect(x: ink.extent.midX - side / 2, y: ink.extent.midY - side / 2,
                                        width: side, height: side)
            options.size = CGSize(width: 960, height: 960)
            options.traitCollection = UITraitCollection(traitsFrom: [
                UITraitCollection(userInterfaceStyle: .light), UITraitCollection(displayScale: 2)
            ])
            options.preferredConfiguration = map.preferredConfiguration
            preparing = Task { [weak self] in
                let renderer = MKMapSnapshotter(options: options)
                defer { renderer.cancel() }
                guard let tiles = try? await renderer.start(), !Task.isCancelled else { return }
                self?.transitionTiles = tiles
            }
        }

        fileprivate func clearTransition() {
            preparing?.cancel()
            transitionTiles = nil
            transitionView.removeFromSuperview()
            transitionView.image = nil
        }

        private func alignTransition(_ map: MKMapView) {
            guard finishing, let tiles = transitionTiles else { return }
            let visible = map.visibleMapRect
            let a = tiles.point(for: visible.origin.coordinate)
            let b = tiles.point(for: MKMapPoint(x: visible.maxX, y: visible.maxY).coordinate)
            guard b.x > a.x, b.y > a.y else { return }
            let sx = size.width / (b.x - a.x), sy = size.height / (b.y - a.y)
            let image = tiles.image
            let frame = CGRect(x: -a.x * sx, y: -a.y * sy, width: image.size.width * sx, height: image.size.height * sy)
            guard frame.contains(map.bounds) else { transitionView.removeFromSuperview(); return }
            if transitionView.superview == nil {
                transitionView.image = image
                map.insertSubview(transitionView, belowSubview: ink)
            }
            transitionView.frame = frame
            if size.height <= 236.5 {
                transitionTiles = nil
                UIView.animate(withDuration: 0.2, delay: 0.24, options: .curveEaseOut) {
                    self.transitionView.alpha = 0
                } completion: { _ in self.clearTransition() }
            }
        }

        fileprivate func refitIfNeeded(_ map: MKMapView) {
            guard !map.bounds.isEmpty, !fitting else { return }
            fitting = true
            defer { fitting = false }
            let resized = size != map.bounds.size
            if resized {
                size = map.bounds.size
                let margin = MKMapPointsPerMeterAtLatitude(ink.extent.origin.coordinate.latitude) * min(40, path.length * 0.04)
                let rect = ink.extent.insetBy(dx: -margin, dy: -margin)
                let t = min(1, max(0, (size.height - 236) / 520))
                let inset = min(size.width * 0.19, 48 + 10 * t)
                let padding = UIEdgeInsets(top: min(size.height * 0.36, 86 + 120 * t), left: inset,
                                           bottom: min(size.height * 0.23, 32 + 114 * t), right: inset)
                map.setVisibleMapRect(rect, edgePadding: padding, animated: false)
            }
            let rect = map.visibleMapRect
            let projection = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
            if resized || projectedRect != projection {
                projectedRect = projection
                if resized { prepareTransition(map) }
                alignTransition(map)
                ink.project(in: map)
                positionActor(in: map)
            }
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            refitIfNeeded(mapView)
        }

        func mapView(_ mapView: MKMapView, didAdd views: [MKAnnotationView]) {
            positionActor(in: mapView)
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
