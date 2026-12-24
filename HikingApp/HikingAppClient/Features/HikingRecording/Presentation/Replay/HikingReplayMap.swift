import SceneKit
import MapKit
import SwiftUI

struct HikingReplayMap: UIViewRepresentable {
    let path: HikingReplayPath
    let progress: Double
    let overview: Bool
    let reduceMotion: Bool
    let satellite: Bool
    let resting: Bool
    let pullingBack: Double
    let scrubbing: Bool
    let opening: Double
    let summit: Bool

    func makeCoordinator() -> Coordinator { Coordinator(path: path) }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.isUserInteractionEnabled = false
        map.showsCompass = false
        map.delegate = context.coordinator
        context.coordinator.install(on: map)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.show(progress, overview: overview, reduceMotion: reduceMotion, satellite: satellite, resting: resting,
                                 pullingBack: pullingBack, scrubbing: scrubbing, opening: opening,
                                 atSummit: summit, map: map)
    }

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) {
        map.delegate = nil
        coordinator.walker.scene = nil
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        let path: HikingReplayPath
        let walker = HikingReplayWalker()
        private let traveler = MKPointAnnotation()
        private let start = MKPointAnnotation()
        private let finish = MKPointAnnotation()
        private let summit = MKPointAnnotation()
        private var lines: [MKPolyline] = []
        private var indices: [ObjectIdentifier: Int] = [:]
        private var bounds = MKMapRect.null
        private var previous: HikingReplayPath.Frame?
        private var lastProgress = -1.0
        private var showingAll: Bool?
        private var usingSatellite = false
        private var bases: [MKPolyline] = []
        private var lastTime = CACurrentMediaTime()
        private var facing = 0.0
        private var phase = 0.0
        private var slope = 0.0
        private var heading = 0.0
        private var elevation = 0.0
        private var leadCorrection = 0.0
        private var safetyLift = 0.0
        private var summitBlend = 0.0
        private let shadow = UIView()
        private let fallback = UIView()
        private weak var travelerPin: MKAnnotationView?
        private var size = CGSize.zero

        init(path: HikingReplayPath) { self.path = path }

        func install(on map: MKMapView) {
            for (index, part) in path.parts.enumerated() {
                let coords = part.map(\.coordinate)
                let base = MKPolyline(coordinates: coords, count: coords.count)
                let trace = MKPolyline(coordinates: coords, count: coords.count)
                bases.append(base)
                lines.append(trace)
                indices[ObjectIdentifier(trace)] = index
                bounds = bounds.union(base.boundingMapRect)
                map.addOverlays([base, trace], level: .aboveLabels)
            }
            start.coordinate = path.frame(at: 0).coordinate
            finish.coordinate = path.frame(at: 1).coordinate
            traveler.coordinate = start.coordinate
            shadow.backgroundColor = UIColor.black.withAlphaComponent(0.32)
            shadow.layer.shadowColor = UIColor.black.cgColor
            shadow.layer.shadowOpacity = 0.55
            shadow.layer.shadowRadius = 3
            shadow.layer.shadowOffset = .zero
            fallback.isUserInteractionEnabled = false
            fallback.isHidden = true
            map.addSubview(fallback)
            map.addAnnotations([start, finish, traveler])
            if let peak = path.peak, peak.distance > 30, path.length - peak.distance > 30 {
                summit.coordinate = peak.coordinate
                summit.title = "最高点 · \(Int(peak.altitude.rounded())) m"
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

        // Smooth translation independently of the exact annotation and progress line.
        private func cameraTarget(_ frame: HikingReplayPath.Frame, meters: Double) -> MKMapPoint {
            let here = MKMapPoint(frame.coordinate)
            let before = sample(frame.part, meters: meters - 40)
            let after = sample(frame.part, meters: meters + 40)
            return MKMapPoint(x: (before.x + 2 * here.x + after.x) / 4,
                              y: (before.y + 2 * here.y + after.y) / 4)
        }

        func show(_ progress: Double, overview: Bool, reduceMotion: Bool, satellite: Bool,
                  resting: Bool, pullingBack: Double, scrubbing: Bool, opening: Double,
                  atSummit: Bool, map: MKMapView) {
            let frame = path.frame(at: progress)
            let now = CACurrentMediaTime()
            let elapsed = min(0.1, max(0, now - lastTime))
            lastTime = now
            let first = previous == nil
            let switching = showingAll != overview
            let resized = size != map.bounds.size
            let moved = progress != lastProgress
            let reset = first || scrubbing || progress < lastProgress
            let old = previous?.part ?? 0
            let travel = max(0, progress - lastProgress) * path.length
            previous = frame
            lastProgress = progress
            showingAll = overview
            size = map.bounds.size

            // Keep the terrain configuration stable throughout the flight.
            if first || usingSatellite != satellite {
                usingSatellite = satellite
                if satellite {
                    let config = MKHybridMapConfiguration(elevationStyle: .realistic)
                    config.pointOfInterestFilter = .excludingAll
                    map.preferredConfiguration = config
                } else {
                    let config = MKStandardMapConfiguration(elevationStyle: .realistic, emphasisStyle: .muted)
                    config.pointOfInterestFilter = .excludingAll
                    map.preferredConfiguration = config
                }
            }
            if switching && !first {
                for line in bases + lines {
                    guard let renderer = map.renderer(for: line) as? MKPolylineRenderer else { continue }
                    renderer.lineWidth = width(for: line)
                    renderer.setNeedsDisplay()
                }
            }
            for index in min(old, frame.part)...max(old, frame.part) {
                (map.renderer(for: lines[index]) as? MKPolylineRenderer)?.strokeEnd = amount(index, frame)
            }

            let meters = progress * path.length
            let forward = course(frame.part, meters: meters, behind: 55, ahead: 100,
                                 fallback: reset ? frame.bearing : heading)
            let direction = course(frame.part, meters: meters, behind: 9, ahead: 18,
                                   fallback: reset ? forward : facing)
            let grade = path.grade(at: progress) ?? 0
            if reset || switching {
                leadCorrection = 0
                safetyLift = 0
                elevation = max(0, frame.altitude ?? 0)
                summitBlend = 0
            }
            if reset {
                heading = forward
                facing = direction
                slope = grade
                phase = 0
            } else if moved {
                heading = turn(from: heading, toward: forward, elapsed: elapsed, response: 1.15,
                               limit: 11, deadZone: 7)
                facing = turn(from: facing, toward: direction, elapsed: elapsed, response: 0.19,
                              limit: 110, deadZone: 2)
                slope += (grade - slope) * (1 - exp(-elapsed / 0.35))
                // Keep a readable stride at 4x while slowing naturally on steep climbs.
                let cadence = min(1.13, 0.67 + travel / max(elapsed, 0.001) / 780)
                phase += elapsed * cadence / (1 + min(0.22, abs(slope) * 0.005))
            }

            if overview {
                if (switching || resized), !map.bounds.isEmpty {
                    let margin = MKMapPointsPerMeterAtLatitude(frame.coordinate.latitude) * 45
                    let rect = bounds.insetBy(dx: -margin, dy: -margin)
                    let height = size.height
                    let padding = UIEdgeInsets(top: min(135, height * 0.23), left: 42,
                                               bottom: min(320, height * 0.39), right: 42)
                    map.setVisibleMapRect(rect, edgePadding: padding,
                                          animated: !first && !reduceMotion && !scrubbing && !resized)
                }
            } else {
                if !reset && !switching && !resized && !resting {
                    correctProjection(map: map, elapsed: elapsed)
                }
                if let altitude = frame.altitude {
                    elevation += (max(0, altitude) - elevation) * (1 - exp(-elapsed / 0.65))
                }
                let summitAtFinish = (path.peak?.distance ?? 0) >= path.length * 0.95 && progress >= 1
                let summitTarget = (atSummit || summitAtFinish) ? 1.0 : 0.0
                summitBlend += (summitTarget - summitBlend) * (1 - exp(-elapsed / 0.32))
                let intro = 1 - opening * opening * (3 - 2 * opening)
                let steepness = min(1, abs(slope) / 45)
                let baseline = min(1900, 1280 + path.length * 0.062)
                // Allow extra clearance above high ridges and damp changes in local grade.
                let clearance = min(950, elevation * 0.32) + 210 * steepness + 850 * safetyLift
                let zoom = (baseline + clearance) * (1 + 0.32 * intro + 0.10 * summitBlend + 0.28 * pullingBack)
                let pitch = 60 - 5 * steepness - 17 * intro - 23 * safetyLift - 15 * pullingBack
                let bearing = heading - 19 - 5 * summitBlend
                let radians = bearing * .pi / 180
                let point = cameraTarget(frame, meters: meters)
                let lead = zoom * (0.105 + leadCorrection) * MKMapPointsPerMeterAtLatitude(frame.coordinate.latitude)
                let center = MKMapPoint(x: point.x + sin(radians) * lead, y: point.y - cos(radians) * lead)
                let camera = MKMapCamera(lookingAtCenter: center.coordinate, fromDistance: zoom,
                                         pitch: pitch, heading: bearing)
                map.setCamera(camera, animated: false)
            }
            traveler.coordinate = frame.coordinate
            let walking = !reduceMotion && !resting && progress > 0 && progress < 1
            walker.pose(phase: phase, heading: facing - map.camera.heading, walking: walking, grade: slope)
            walker.isHidden = reduceMotion || !walker.ready
            let side: CGFloat = overview ? 32 : 56 - 16 * pullingBack
            placeWalker(on: map, side: side, overview: overview, walking: walking)
            map.view(for: summit)?.isHidden = !overview && abs((path.peak?.distance ?? 0) - meters) < 100
            map.view(for: start)?.isHidden = !overview && meters < 80
            map.view(for: finish)?.isHidden = !overview && path.length - meters < 100
        }

        private func anchor(in map: MKMapView) -> CGPoint? {
            guard let pin = travelerPin, pin.superview != nil, !pin.isHidden else { return nil }
            let point = pin.convert(CGPoint(x: pin.bounds.midX, y: pin.bounds.midY), to: map)
            return point.x.isFinite && point.y.isFinite ? point : nil
        }

        // MapKit drapes annotations on terrain. Measure the preceding frame's actual
        // pin position rather than assuming that recorded GPS altitude equals terrain height.
        private func correctProjection(map: MKMapView, elapsed: Double) {
            guard size.height > 0 else { return }
            guard let anchor = anchor(in: map) else {
                safetyLift = min(1, safetyLift + elapsed * 1.8)
                return
            }
            let error = 0.59 - anchor.y / size.height
            if abs(error) > 0.025 {
                let step = min(0.24, max(-0.24, error * 1.45)) * elapsed
                leadCorrection = min(0.65, max(-0.38, leadCorrection + step))
            }
            if abs(error) > 0.23 {
                safetyLift = min(1, safetyLift + elapsed * 1.6)
            } else if abs(error) < 0.07 {
                safetyLift = max(0, safetyLift - elapsed * 0.13)
            }
        }

        private func placeWalker(on map: MKMapView, side: CGFloat, overview: Bool, walking: Bool) {
            guard size.width > 0, size.height > 0 else { return }
            let actual = anchor(in: map)
            let target = CGPoint(x: size.width * 0.5, y: size.height * 0.59)
            let anchor = actual ?? target
            let top = min(125 + side, size.height * 0.45)
            let bottom = max(top, size.height - min(220, size.height * 0.34))
            let safe = CGPoint(x: min(size.width - side / 2, max(side / 2, anchor.x)),
                               y: min(bottom, max(top, anchor.y)))
            // Keep the character visible during a terrain LOD change or annotation cull.
            let detached = !overview && (actual == nil || safe != anchor)
            fallback.isHidden = !detached
            if detached && actual == nil { fallback.alpha = 0.9 } else { fallback.alpha = 1 }
            let host: UIView
            if detached {
                fallback.frame = CGRect(x: safe.x - 4, y: safe.y - 4, width: 8, height: 8)
                map.bringSubviewToFront(fallback)
                host = fallback
            } else if let pin = travelerPin {
                host = pin
            } else { return }
            if walker.superview !== host {
                host.addSubview(shadow)
                host.addSubview(walker)
            }
            travelerPin?.backgroundColor = walker.isHidden ? .systemOrange : .clear
            shadow.isHidden = walker.isHidden
            let pulse = walking ? abs(sin(phase * 2 * .pi)) : 0
            let width = side * CGFloat(0.34 + 0.03 * pulse)
            shadow.frame = CGRect(x: 4 - width / 2, y: 1, width: width, height: 6)
            shadow.layer.cornerRadius = 3
            walker.frame = CGRect(x: 4 - side / 2, y: 4 - side * 0.9, width: side, height: side)
        }

        private func width(for line: MKPolyline) -> CGFloat {
            let covered = indices[ObjectIdentifier(line)] != nil
            return showingAll == true ? (covered ? 2.25 : 1.5) : (covered ? 3 : 1.75)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let line = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let renderer = MKPolylineRenderer(polyline: line)
            renderer.lineWidth = width(for: line)
            renderer.lineCap = .round
            renderer.lineJoin = .round
            if let i = indices[ObjectIdentifier(line)] {
                renderer.strokeColor = UIColor(red: 0.23, green: 0.79, blue: 0.68, alpha: 0.97)
                renderer.strokeEnd = previous.map { amount(i, $0) } ?? 0
            } else {
                renderer.strokeColor = UIColor.white.withAlphaComponent(0.62)
            }
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation === traveler {
                let pin = MKAnnotationView(annotation: traveler, reuseIdentifier: nil)
                pin.bounds.size = CGSize(width: 8, height: 8)
                pin.layer.cornerRadius = 4
                pin.backgroundColor = walker.isHidden ? .systemOrange : .clear
                travelerPin = pin
                pin.displayPriority = .required
                pin.zPriority = .max
                pin.clipsToBounds = false
                if fallback.isHidden {
                    pin.addSubview(shadow)
                    pin.addSubview(walker)
                }
                return pin
            }
            let marker = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: nil)
            marker.markerTintColor = annotation === start ? .systemGreen : annotation === finish ? .systemRed : .systemIndigo
            if annotation === summit {
                marker.glyphImage = UIImage(systemName: "mountain.2.fill")
                marker.titleVisibility = .visible
            } else { marker.glyphText = annotation === start ? "起" : "终" }
            return marker
        }
    }
}

/// Prepare the final view without changing the active camera's tile level at arrival.
struct ReplayOverview: View {
    let path: HikingReplayPath
    let satellite: Bool
    let reveal: Double
    @State private var image: UIImage?

    private struct Request: Equatable {
        let size: CGSize
        let satellite: Bool
    }

    var body: some View {
        GeometryReader { proxy in
            let request = Request(size: proxy.size, satellite: satellite)
            ZStack {
                if let image {
                    Image(uiImage: image).resizable()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .transition(.opacity)
                }
            }
            .opacity(reveal)
            .animation(.easeInOut(duration: 0.32), value: image != nil)
            .task(id: request) {
                image = nil
                guard request.size.width > 0, request.size.height > 0 else { return }
                let result = await render(request)
                guard !Task.isCancelled else { return }
                image = result
            }
        }.accessibilityHidden(true)
    }

    private func render(_ request: Request) async -> UIImage? {
        let size = request.size
        var rect = MKMapRect.null
        for segment in path.parts {
            for vertex in segment {
                rect = rect.union(MKMapRect(origin: MKMapPoint(vertex.coordinate), size: .init(width: 1, height: 1)))
            }
        }
        guard !rect.isNull else { return nil }
        let scale = max(3, rect.width / (size.width * 0.73), rect.height / (size.height * 0.43))
        let width = size.width * scale
        let height = size.height * scale
        let options = MKMapSnapshotter.Options()
        options.size = size
        options.mapRect = MKMapRect(x: rect.midX - width / 2, y: rect.midY - height * 0.385,
                                    width: width, height: height)
        options.traitCollection = UITraitCollection(userInterfaceStyle: .dark)
        if request.satellite {
            let config = MKHybridMapConfiguration(elevationStyle: .flat)
            config.pointOfInterestFilter = .excludingAll
            options.preferredConfiguration = config
        } else {
            let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
            config.pointOfInterestFilter = .excludingAll
            options.preferredConfiguration = config
        }
        let snapshotter = MKMapSnapshotter(options: options)
        defer { snapshotter.cancel() }
        guard let snapshot = try? await snapshotter.start(), !Task.isCancelled else { return nil }
        return UIGraphicsImageRenderer(size: size).image { _ in
            snapshot.image.draw(in: CGRect(origin: .zero, size: size))
            let route = UIBezierPath()
            route.lineCapStyle = .round
            route.lineJoinStyle = .round
            for segment in path.parts {
                guard let first = segment.first else { continue }
                route.move(to: snapshot.point(for: first.coordinate))
                for vertex in segment.dropFirst() {
                    route.addLine(to: snapshot.point(for: vertex.coordinate))
                }
            }
            UIColor.black.withAlphaComponent(0.4).setStroke()
            route.lineWidth = 4
            route.stroke()
            UIColor(red: 0.29, green: 0.86, blue: 0.73, alpha: 1).setStroke()
            route.lineWidth = 2.5
            route.stroke()
            for fraction in [0.0, 1.0] {
                let point = snapshot.point(for: path.frame(at: fraction).coordinate)
                let dot = UIBezierPath(ovalIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10))
                (fraction == 0 ? UIColor.systemGreen : UIColor.systemOrange).setFill()
                dot.fill()
                UIColor.white.setStroke()
                dot.lineWidth = 2
                dot.stroke()
            }
        }
    }
}
