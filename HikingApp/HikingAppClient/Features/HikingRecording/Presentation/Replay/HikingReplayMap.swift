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
    func teamColor(_ color: UIColor) {
        covered.strokeColor = color.cgColor
        remaining.strokeColor = color.withAlphaComponent(0.18).cgColor
        outline.strokeColor = UIColor.white.withAlphaComponent(0.5).cgColor
    }
    var hasRoute: Bool { remaining.path?.isEmpty == false }
    var progress: CGFloat { covered.strokeEnd }

    func project(in map: MKMapView) {
        let visible = map.visibleMapRect
        guard visible.width > 0, visible.height > 0, !visible.isNull else { return }
        let sx = map.bounds.width / visible.width
        let sy = map.bounds.height / visible.height
        let transform = CGAffineTransform(a: sx, b: 0, c: 0, d: sy,
                                          tx: (origin.x - visible.minX) * sx,
                                          ty: (origin.y - visible.minY) * sy)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = map.bounds
        let width = min(5, max(3, map.bounds.height / 130))
        for stroke in [outline, remaining, covered] {
            // Reuse the geometry across frames, including densely sampled imports.
            if stroke.path == nil { stroke.path = geometry }
            stroke.setAffineTransform(transform)
            stroke.lineWidth = (stroke === outline ? width + 2.6 : width) / sx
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

/// Fixed-time samples, independent of GPS vertex density and display frame rate.
/// A raised cosine fades samples in and out without kicks at window boundaries.
struct ReplayCameraTrack {
    private let points: [(part: Int, point: MKMapPoint)]
    private let rate: Double

    init(path: HikingReplayPath) {
        rate = 360 / path.replayWalkDuration
        points = (0...360).map { i in
            let frame = path.frame(at: path.walkingProgress(at: Double(i) / 360))
            return (frame.part, MKMapPoint(frame.coordinate))
        }
    }

    func center(at seconds: Double, part: Int, feet: MKMapPoint, width: Double) -> MKMapPoint {
        let mid = (seconds + 0.13) * rate
        let radius = 0.74 * rate
        var x = 0.0, y = 0.0, total = 0.0
        for i in Int(ceil(mid - radius))...Int(floor(mid + radius)) {
            let sample = points[min(points.count - 1, max(0, i))]
            guard sample.part == part else { continue }
            let weight = 1 + cos(.pi * (Double(i) - mid) / radius)
            x += (sample.point.x - feet.x) * weight
            y += (sample.point.y - feet.y) * weight
            total += weight
        }
        guard total > 0 else { return feet }
        // Keep the hiker inside the safe area even for tightly wound, very long routes.
        let limit = max(1e-9, width * 0.22)
        let divisor = max(total, hypot(x, y) / limit)
        return MKMapPoint(x: feet.x + x / divisor, y: feet.y + y / divisor)
    }
}

/// Presentation only. The camera, route ink and odometer still use the original frame.
/// Average by distance (not vertex count) so irregular GPS sampling cannot pull the actor.
struct ReplayWalkerMotion {
    let offset: CGVector
    let heading: Double

    init(path: HikingReplayPath, frame: HikingReplayPath.Frame, progress: Double,
         pointsPerMeter: Double, closeUp: Double, fallback: Double) {
        let segment = path.parts[frame.part]
        let start = segment[0].distance
        let end = segment[segment.count - 1].distance
        let distance = progress * path.length
        let origin = MKMapPoint(frame.coordinate)
        let scale = max(1e-9, pointsPerMeter)
        let radius = min(path.length * 0.027, 80 / scale)
        let unit = scale / MKMapPointsPerMeterAtLatitude(frame.coordinate.latitude)
        var dx = 0.0, dy = 0.0, weight = 0.0
        var east = 0.0, north = 0.0
        for index in -16...16 {
            let t = Double(index) / 16
            let meters = distance + t * radius
            let point: MKMapPoint
            if meters <= start { point = MKMapPoint(segment[0].coordinate) }
            else if meters >= end { point = MKMapPoint(segment[segment.count - 1].coordinate) }
            else { point = MKMapPoint(path.frame(at: meters / path.length).coordinate) }
            let x = (point.x - origin.x) * unit
            let y = (point.y - origin.y) * unit
            let w = 1 + cos(.pi * t)
            dx += x * w
            dy += y * w
            weight += w
            // Fit the direction across the stride, with a slight bias toward the next bend.
            let slopeWeight = w * t * (1 + 0.32 * t)
            east += x * slopeWeight
            north -= y * slopeWeight
        }
        dx /= weight
        dy /= weight
        // Never cut a large switchback. Return to the exact pin at stops and segment ends.
        var clearance = min(distance - start, end - distance)
        if let peak = path.summitFraction { clearance = min(clearance, abs(distance - peak * path.length)) }
        let f = min(1, max(0, clearance / radius))
        let gain = f * f * (3 - 2 * f) * (1 - closeUp) / max(1, hypot(dx, dy) / 10)
        offset = CGVector(dx: dx * gain, dy: dy * gain)
        heading = hypot(east, north) / weight > 0.48 ? atan2(east, north) * 180 / .pi : fallback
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
    var shot = HikingRecapTimeline.Shot()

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
                                 sound: sound, resting: resting, poseTime: poseTime, photo: photo, map: map, shot: shot)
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
        private let pins = UIView()
        private var sign: UIView?
        private var signTitle: String?
        private let start = MKPointAnnotation()
        private let finish = MKPointAnnotation()
        private let summit = MKPointAnnotation()
        private let ink: ReplayRouteInk
        private let camera: ReplayCameraTrack
        private var lastPart = 0
        private var coordinate: CLLocationCoordinate2D?
        private var walkerOffset = CGVector.zero
        private var actorScale = 1.0
        private var jumpHeight = 0.0
        private var projectedRect = CGRect.null
        private var fitting = false
        private var fullRect = MKMapRect.null
        private var requestedRect = CGRect.null
        private var shot = HikingRecapTimeline.Shot()
        private var bank = 0.0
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
        private var effort = 0.0
        private var pace = 0.0
        private let sweat = (0..<2).map { _ in UIImageView(image: UIImage(systemName: "drop.fill")) }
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
            camera = ReplayCameraTrack(path: path)
            walker = HikingReplayWalker(look: look)
            self.path = path
            self.stops = stops.map(Stop.init)
        }

        private func configure(_ view: UIView?, stop: Stop) {
            guard let view, let url = stop.item.photo else { return }
            let size = CGSize(width: 48, height: 48)
            view.subviews.forEach { $0.removeFromSuperview() }
            view.bounds.size = size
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
            pins.accessibilityIdentifier = "completed.foregroundPins"
            pins.isUserInteractionEnabled = false
            map.addSubview(pins)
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
            for drop in sweat {
                drop.tintColor = UIColor(red: 0.1, green: 0.68, blue: 1, alpha: 1)
                drop.contentMode = .scaleAspectFit
                drop.layer.shadowColor = UIColor.white.cgColor
                drop.layer.shadowRadius = 1
                drop.layer.shadowOpacity = 1
                drop.layer.shadowOffset = .zero
                drop.alpha = 0
                traveler.addSubview(drop)
            }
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

        // The original, unfiltered route point remains the camera anchor.
        private func viewport() -> MKMapRect {
            guard shot.follow > 0, !finishing, let coordinate, !fullRect.isNull else { return fullRect }
            let feet = MKMapPoint(coordinate)
            let zoom = 2.35 + 0.85 * shot.closeUp + 0.45 * shot.finish
            let w = fullRect.width / zoom, h = fullRect.height / zoom
            let center = camera.center(at: shot.seconds, part: lastPart, feet: feet, width: w)
            let x = center.x
            let y = center.y - h * (0.065 + 0.055 * shot.closeUp)
            let f = shot.follow
            let width = fullRect.width + (w - fullRect.width) * f
            let height = fullRect.height + (h - fullRect.height) * f
            return MKMapRect(x: fullRect.midX + (x - fullRect.midX) * f - width / 2,
                             y: fullRect.midY + (y - fullRect.midY) * f - height / 2,
                             width: width, height: height)
        }

        func show(_ progress: Double, overview: Bool, celebration: Double, cheerTime: Double, sound: Bool,
                  resting: Bool, poseTime: Double?, photo: URL?, map: MKMapView, shot: HikingRecapTimeline.Shot = .init()) {
            self.shot = shot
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
            refitIfNeeded(map, drive: true)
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
            let speed = map.bounds.width / max(1, map.visibleMapRect.width)
                * MKMapPointsPerMeterAtLatitude(frame.coordinate.latitude)
            let motion = ReplayWalkerMotion(path: path, frame: frame, progress: progress,
                                            pointsPerMeter: speed, closeUp: shot.closeUp,
                                            fallback: reset ? frame.bearing : facing)
            walkerOffset = resting || overview ? .zero : motion.offset
            let direction = motion.heading
            if reset {
                bank = 0
                effort = 0
                pace = 0
                facing = direction
                phase = 0
                strength = 0
                slope = 0
            }
            let walking = !resting && progress > 0 && progress < 1
            strength += ((walking ? 1.0 : 0.0) - strength) * (1 - exp(-elapsed / 0.09))
            let climbing = shot.badge?.symbol == "figure.hiking" ? shot.visibility : 0
            let load = max(climbing, min(0.65, max(0, (slope - 6) / 23)))
            effort += ((walking ? load : 0) - effort) * (1 - exp(-elapsed / 0.15))
            pace += ((walking ? shot.pace : 0) - pace) * (1 - exp(-elapsed / 0.14))
            if walking && moved && !reset {
                let steering = sin((direction - facing) * .pi / 180)
                bank += (steering - bank) * (1 - exp(-elapsed / 0.13))
                facing = turn(from: facing, toward: direction, elapsed: elapsed, response: 0.19,
                              limit: 185, deadZone: 7)
                slope += ((path.grade(at: progress) ?? 0) - slope) * (1 - exp(-elapsed / 0.38))
                let step = Int(phase * 2)
                let pointsPerSecond = speed * travel / max(elapsed, 0.001)
                let base = min(1.80, max(0.72, sqrt(pointsPerSecond / 100)))
                let strideRate = base * (1 + 0.33 * pace - 0.24 * effort)
                cadence += (strideRate - cadence) * (1 - exp(-elapsed / 0.24))
                phase += elapsed * cadence / (1 + min(0.22, abs(slope) / 180))
                if sound && step != Int(phase * 2) { RecapSounds.play("step") }
            }
            walker.pose(phase: phase, heading: facing, walking: strength > 0.01, grade: slope,
                        celebration: celebration, poseTime: poseTime, strength: strength,
                        cheerTime: cheerTime, jump: jump, crouch: crouch, bank: bank, pace: pace, effort: effort)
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
            let anchor = map.convert(coordinate, toPointTo: map)
            let feet = CGPoint(x: anchor.x + walkerOffset.dx, y: anchor.y + walkerOffset.dy)
            guard feet.x.isFinite && feet.y.isFinite else { return }
            let blend = min(1, max(0, (map.bounds.height - 236) / 500))
            let height = 56 + (70 * actorScale - 56) * blend
            let canvas: CGFloat = 116
            let factor = height / canvas
            let lift = 18 * jumpHeight
            traveler.center = feet
            traveler.transform = CGAffineTransform(scaleX: factor, y: factor)
            walker.frame = CGRect(x: -canvas / 2, y: -canvas * 0.90 - lift / factor, width: canvas, height: canvas)
            let radius = 21 - 6 * jumpHeight + 2 * strength * abs(sin(phase * 2 * .pi))
            shadow.frame = CGRect(x: -radius, y: -4, width: radius * 2, height: 8)
            shadow.layer.cornerRadius = 4
            shadow.layer.shadowPath = UIBezierPath(ovalIn: shadow.bounds).cgPath
            shadow.alpha = 1 - 0.58 * jumpHeight
            for (index, drop) in sweat.enumerated() {
                let t = (shot.age * 1.65 + Double(index) * 0.5).truncatingRemainder(dividingBy: 1)
                drop.frame = CGRect(x: 15 + 12 * t, y: -93 + 22 * t * t, width: 10, height: 14)
                drop.alpha = shot.badge?.symbol == "figure.hiking" ? shot.visibility * sin(t * .pi) : 0
            }
            flash.frame = CGRect(x: -6, y: -canvas * 0.66, width: 12, height: 12)
            flash.layer.cornerRadius = 8
            map.bringSubviewToFront(traveler)
            let reserved = CGRect(x: feet.x - height * 0.36, y: feet.y - height - lift,
                                  width: height * 0.72, height: height + lift + 7)
            pins.frame = map.bounds
            var active = Set<ObjectIdentifier>()
            for annotation in map.annotations(in: map.visibleMapRect) {
                guard let pin = annotation as? MKAnnotation, let anchor = map.view(for: pin) as? Anchor else { continue }
                let point = map.convert(pin.coordinate, toPointTo: map)
                let face = anchor.face
                face.center = CGPoint(x: point.x + anchor.centerOffset.x, y: point.y + anchor.centerOffset.y)
                face.isHidden = reserved.intersects(face.frame)
                if face.superview == nil { pins.addSubview(face) }
                active.insert(ObjectIdentifier(face))
            }
            for face in pins.subviews where !active.contains(ObjectIdentifier(face)) { face.removeFromSuperview() }
            showSign(in: map, feet: feet, height: height)
        }

        private func showSign(in map: MKMapView, feet: CGPoint, height: CGFloat) {
            guard let moment = shot.badge, !finishing else {
                sign?.removeFromSuperview()
                sign = nil
                signTitle = nil
                return
            }
            if signTitle != moment.title {
                sign?.removeFromSuperview()
                let title = moment.title
                let icon = moment.symbol
                let tint: Color = icon == "figure.hiking" ? .orange : (icon == "hare.fill" ? .red : .teal)
                let content = UIHostingConfiguration {
                    VStack(spacing: 3) {
                        HStack(spacing: 6) {
                            Image(systemName: icon == "figure.hiking" ? "flame.fill" : icon)
                                .foregroundStyle(tint)
                            Text(title).font(.system(.subheadline, design: .rounded, weight: .bold))
                                .foregroundStyle(Color(red: 0.03, green: 0.25, blue: 0.20))
                                .lineLimit(2).minimumScaleFactor(0.85)
                        }
                        .padding(.horizontal, 15).padding(.vertical, 10)
                        .background {
                            ZStack {
                                Capsule().fill(.white)
                                HStack(spacing: -6) {
                                    Circle().fill(.white).frame(width: 32, height: 32)
                                    Circle().fill(.white).frame(width: 43, height: 43).offset(y: -4)
                                    Circle().fill(.white).frame(width: 33, height: 33)
                                }.offset(y: -3)
                            }
                        }
                        Circle().fill(.white).frame(width: 8, height: 8).offset(x: 4)
                        Circle().fill(.white).frame(width: 4, height: 4)
                    }.padding(.top, 10)
                }.margins(.all, 0).makeContentView()
                let fit = content.sizeThatFits(CGSize(width: min(270, map.bounds.width - 28), height: 92))
                content.bounds.size = fit
                content.layer.shadowColor = UIColor.black.cgColor
                content.layer.shadowOpacity = 0.21
                content.layer.shadowRadius = 6
                content.layer.shadowOffset = CGSize(width: 0, height: 3)
                content.accessibilityIdentifier = "completed.replayMoment"
                content.isUserInteractionEnabled = false
                map.addSubview(content)
                sign = content
                signTitle = title
            }
            guard let sign else { return }
            let margin = sign.bounds.width / 2 + 10
            let v = shot.visibility
            let drift = sin(shot.age * 3.6) * 2
            sign.center = CGPoint(x: min(map.bounds.width - margin, max(margin, feet.x)),
                                  y: feet.y - height * 0.86 - sign.bounds.height / 2 - 6 + 10 * (1 - v) + drift)
            let scale = 0.82 + v * 0.18 + 0.035 * sin(v * .pi)
            sign.transform = CGAffineTransform(scaleX: scale, y: scale)
            sign.alpha = v
            map.bringSubviewToFront(sign)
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
            let placement = photoPlacement(at: feet, map: map)
            let preview = previews[url]
            let view = UIHostingConfiguration {
                Group {
                    if let preview {
                        Image(uiImage: preview).resizable().scaledToFill()
                    } else {
                        HikingWaypointThumbnail(url: url, pixels: 900)
                    }
                }
                    .frame(width: placement.width - 8, height: placement.height - 8)
                    .clipShape(.rect(cornerRadius: 9)).padding(4)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
            }.margins(.all, 0).makeContentView()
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
            // Reserve the safe areas, playback controls, chart and the rotated card corners.
            let insets = map.window?.safeAreaInsets ?? map.safeAreaInsets
            let top = max(90, insets.top + 78)
            let bottom = max(148, insets.bottom + 112)
            for fraction: CGFloat in [0.58, 0.49, 0.40] {
                let w = min(size.width * fraction, size.height * 0.35)
                let h = w * 0.65
                for row in 0...8 {
                    let y = top + max(0, size.height - top - bottom - h) * CGFloat(row) / 8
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

        fileprivate func refitIfNeeded(_ map: MKMapView, drive: Bool = false) {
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
                fullRect = map.mapRectThatFits(rect, edgePadding: padding)
            }
            if resized || drive {
                let target = viewport()
                let request = CGRect(x: target.minX, y: target.minY, width: target.width, height: target.height)
                if !target.isNull && !target.isEmpty && (resized || request != requestedRect) {
                    requestedRect = request
                    map.setVisibleMapRect(target, animated: false)
                }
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

        // MapKit manages visibility and clustering. The visual content lives in our own
        // foreground sibling so the route can never paint over a marker or a photograph.
        private final class Anchor: MKAnnotationView {
            let face = UIView()
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            let pin = Anchor(annotation: annotation, reuseIdentifier: nil)
            let face = pin.face
            let stop = annotation as? Stop
            let isEnd = annotation === finish
            let isStart = annotation === start
            let cluster = annotation as? MKClusterAnnotation
            let isPhoto = stop?.item.photo != nil
            let side: CGFloat = isPhoto ? 48 : (isStart ? 20 : 32)
            pin.bounds.size = CGSize(width: side, height: side)
            pin.centerOffset = CGPoint(x: 0, y: isStart || isEnd ? 0 : -side / 2 - 3)
            pin.displayPriority = isStart || isEnd ? .required : .defaultHigh
            face.bounds = pin.bounds
            face.layer.shadowOpacity = 0.22
            face.layer.shadowRadius = 3
            face.layer.shadowOffset = CGSize(width: 0, height: 2)
            face.accessibilityLabel = annotation.title ?? nil
            if let stop, isPhoto {
                pin.clusteringIdentifier = "hikePhotos"
                face.accessibilityIdentifier = "completed.photoPin"
                face.backgroundColor = .white
                face.layer.cornerRadius = 9
                configure(face, stop: stop)
                return pin
            }
            face.accessibilityIdentifier = "completed.routePin"
            face.layer.cornerRadius = side / 2
            face.layer.borderWidth = 2.5
            face.layer.borderColor = UIColor.white.cgColor
            face.backgroundColor = isStart || isEnd ? UIColor(red: 0.02, green: 0.4, blue: 0.24, alpha: 1)
                : (cluster != nil ? .systemTeal : (stop != nil ? .systemOrange : .systemIndigo))
            if let cluster {
                let count = UILabel(frame: face.bounds)
                count.font = .boldSystemFont(ofSize: 14)
                count.textColor = .white
                count.textAlignment = .center
                count.text = String(cluster.memberAnnotations.count)
                face.addSubview(count)
            } else if !isStart {
                let symbol = isEnd ? "flag.checkered" : (stop?.item.symbol ?? "mountain.2.fill")
                let glyph = UIImageView(image: UIImage(systemName: symbol) ?? UIImage(systemName: "flag.fill"))
                glyph.frame = face.bounds.insetBy(dx: 7, dy: 7)
                glyph.contentMode = .scaleAspectFit
                glyph.tintColor = .white
                face.addSubview(glyph)
            }
            return pin
        }
    }
}
