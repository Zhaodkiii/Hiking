import SceneKit
import MapKit
import SwiftUI

struct HikingReplayMap: UIViewRepresentable {
    let path: HikingReplayPath
    let progress: Double
    let overview: Bool
    let reduceMotion: Bool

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
        context.coordinator.show(progress, overview: overview, reduceMotion: reduceMotion, map: map)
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
        private var heading = 0.0
        private var size = CGSize.zero

        init(path: HikingReplayPath) { self.path = path }

        func install(on map: MKMapView) {
            for (index, part) in path.parts.enumerated() {
                let coords = part.map(\.coordinate)
                let base = MKPolyline(coordinates: coords, count: coords.count)
                let trace = MKPolyline(coordinates: coords, count: coords.count)
                lines.append(trace)
                indices[ObjectIdentifier(trace)] = index
                bounds = bounds.union(base.boundingMapRect)
                map.addOverlays([base, trace], level: .aboveLabels)
            }
            start.coordinate = path.frame(at: 0).coordinate
            finish.coordinate = path.frame(at: 1).coordinate
            traveler.coordinate = start.coordinate
            map.addAnnotations([start, finish, traveler])
            if let peak = path.peak {
                summit.coordinate = peak.coordinate
                summit.title = "最高点 · \(Int(peak.altitude.rounded())) m"
                map.addAnnotation(summit)
            }
        }

        private func amount(_ i: Int, _ frame: HikingReplayPath.Frame) -> CGFloat {
            if i == frame.part { return frame.stroke }
            return i < frame.part ? 1 : 0
        }

        func show(_ progress: Double, overview: Bool, reduceMotion: Bool, map: MKMapView) {
            let frame = path.frame(at: progress)
            let changed = showingAll != overview || size != map.bounds.size
            let jumping = previous?.part != frame.part || abs(progress-lastProgress) > 0.02
            let old = previous?.part ?? 0
            previous = frame
            lastProgress = progress
            if showingAll != overview {
                if overview {
                    let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
                    config.pointOfInterestFilter = .excludingAll
                    map.preferredConfiguration = config
                } else {
                    let config = MKHybridMapConfiguration(elevationStyle: .realistic)
                    config.pointOfInterestFilter = .excludingAll
                    map.preferredConfiguration = config
                }
            }
            showingAll = overview
            size = map.bounds.size
            for index in min(old, frame.part)...max(old, frame.part) {
                (map.renderer(for: lines[index]) as? MKPolylineRenderer)?.strokeEnd = amount(index, frame)
            }
            let delta = (frame.bearing - heading) * Double.pi / 180
            heading += atan2(sin(delta),cos(delta)) * 180 / .pi * (jumping || reduceMotion ? 1 : 0.15)
            if overview {
                if changed {
                    let margin = max(1, MKMapPointsPerMeterAtLatitude(frame.coordinate.latitude) * 35)
                    let rect = bounds.insetBy(dx: -margin, dy: -margin)
                    let camera = map.camera.copy() as! MKMapCamera
                    camera.pitch = 0
                    camera.heading = 0
                    map.setCamera(camera, animated: false)
                    map.setVisibleMapRect(rect, edgePadding: UIEdgeInsets(top: 125, left: 46, bottom: 80, right: 46), animated: false)
                }
            } else {
                let zoom = max(220, min(2000, path.length / path.duration * 6))
                let camera = MKMapCamera(lookingAtCenter: frame.coordinate, fromDistance: zoom,
                                         pitch: 55, heading: heading - 32)
                map.setCamera(camera, animated: false)
            }
            traveler.coordinate = frame.coordinate
            walker.pose(phase: progress * path.duration * 0.95, heading: overview ? heading : 32,
                        walking: !reduceMotion && progress > 0 && progress < 1)
            walker.isHidden = reduceMotion || !walker.ready
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let line = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            if let i = indices[ObjectIdentifier(line)] {
                let renderer = MKGradientPolylineRenderer(polyline: line)
                renderer.setColors([.systemOrange, .systemYellow, .systemOrange], locations: [0, 0.55, 1])
                renderer.lineWidth = 6
                renderer.lineCap = .round
                renderer.strokeEnd = previous.map { amount(i, $0) } ?? 0
                return renderer
            }
            let renderer = MKPolylineRenderer(polyline: line)
            renderer.strokeColor = UIColor.systemTeal.withAlphaComponent(0.65)
            renderer.lineWidth = 4
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation === traveler {
                let pin = MKAnnotationView(annotation: traveler, reuseIdentifier: nil)
                pin.bounds.size = CGSize(width: 18, height: 18)
                pin.layer.cornerRadius = 9
                pin.layer.borderColor = UIColor.white.cgColor
                pin.layer.borderWidth = 3
                pin.backgroundColor = .systemOrange
                pin.displayPriority = .required
                pin.zPriority = .max
                pin.clipsToBounds = false
                walker.frame = CGRect(x: -41, y: -79, width: 100, height: 100)
                pin.addSubview(walker)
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
