import MapKit
import SwiftUI

enum HikingMapActivity: Equatable {
    case explore
    case live
    case recording

    var showsLiveControls: Bool { self != .explore }
    var usesRecordingCamera: Bool { self == .recording }
}

extension EnvironmentValues {
    @Entry var recordingMapPresented = false
}

class TrailMapCanvas: MKMapView {
    var afterLayout: ((MKMapView) -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        afterLayout?(self)
    }
}

/// Only for full-screen map backgrounds. Only a real window resize (rotation,
/// multitasking) should resize MapKit's drawable. SwiftUI can propose transient
/// fractional heights during keyboard, screenshot and navigation transitions.
final class FullScreenMapHost: UIView {
    let map: TrailMapCanvas

    private let surface: String
    var onFirstLayout: ((TrailMapCanvas) -> Void)?

    init(map: TrailMapCanvas, surface: String) {
        self.surface = surface
        self.map = map
        super.init(frame: .zero)
        autoresizesSubviews = false
        map.autoresizingMask = []
        addSubview(map)
    }

    required init?(coder: NSCoder) { fatalError("Use init(map:surface:)") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let window, !window.bounds.isEmpty else { return }
        let size = window.bounds.size
        guard map.bounds.size != size else { return }
        #if DEBUG
        let scale = window.screen.scale
        print("[MapFrame] \(surface) \(ObjectIdentifier(map)) -> \(Int(size.width * scale))x\(Int(size.height * scale))")
        #endif
        UIView.performWithoutAnimation {
            map.frame = CGRect(origin: .zero, size: size)
        }
        let firstLayout = onFirstLayout
        onFirstLayout = nil
        firstLayout?(map)
    }
}

enum TrailMapStyle: String, CaseIterable {
    case standard = "标准", hybrid = "混合", satellite = "卫星"
    static let liveChoices: [Self] = [.standard, .satellite, .hybrid]

    var liveTitle: String {
        switch self {
        case .standard: "地形"
        case .satellite: "卫星"
        case .hybrid: "3D"
        }
    }

    var type: MKMapType {
        switch self {
        case .standard: .standard
        case .hybrid: .hybrid
        case .satellite: .satellite
        }
    }

    var symbol: String {
        switch self {
        case .standard: "map"
        case .hybrid: "square.2.layers.3d"
        case .satellite: "globe.asia.australia.fill"
        }
    }
}

@MainActor protocol HikingMapContent: View {
    associatedtype Coordinator: NSObject & MKMapViewDelegate
    func makeCoordinator() -> Coordinator
    var mapMode: HikingMapActivity { get }
    func createMap() -> TrailMapCanvas
    func configure(_ map: TrailMapCanvas, coordinator: Coordinator)
    func render(_ map: TrailMapCanvas, coordinator: Coordinator)
    static func releaseMap(_ map: TrailMapCanvas, coordinator: Coordinator)
}

extension HikingMapContent {
    var body: some View { HikingMapFramework(content: self) }
    func createMap() -> TrailMapCanvas { TrailMapCanvas() }
}

/// A single MapKit lifecycle for exploration, live channels and recording.
/// A mode change inside an existing map keeps its viewport and annotation identity.
private struct HikingMapFramework<Content: HikingMapContent>: UIViewRepresentable {
    let content: Content
    func makeCoordinator() -> Content.Coordinator { content.makeCoordinator() }

    func makeUIView(context: Context) -> FullScreenMapHost {
        let map = content.createMap()
        let mapMode = content.mapMode
        map.delegate = context.coordinator
        map.showsCompass = false
        map.showsScale = !mapMode.usesRecordingCamera
        map.isRotateEnabled = mapMode.usesRecordingCamera
        content.configure(map, coordinator: context.coordinator)
        return FullScreenMapHost(map: map, surface: mapMode.usesRecordingCamera ? "recording" : "home")
    }

    func updateUIView(_ host: FullScreenMapHost, context: Context) {
        if host.map.bounds.isEmpty && !content.mapMode.usesRecordingCamera {
            host.onFirstLayout = { [weak coordinator = context.coordinator] map in
                if let coordinator { content.render(map, coordinator: coordinator) }
            }
        } else {
            host.onFirstLayout = nil
            content.render(host.map, coordinator: context.coordinator)
        }
    }

    static func dismantleUIView(_ host: FullScreenMapHost, coordinator: Coordinator) {
        host.onFirstLayout = nil
        host.map.delegate = nil
        host.map.showsUserLocation = false
        host.map.afterLayout = nil
        Content.releaseMap(host.map, coordinator: coordinator)
    }
}

extension TrailMapStyle {
    func apply(to map: MKMapView, muted: Bool, showPlaces: Bool) {
        let poi: MKPointOfInterestFilter = showPlaces ? .includingAll : .excludingAll
        switch self {
        case .standard:
            let config = MKStandardMapConfiguration(elevationStyle: muted ? .flat : .realistic,
                                                    emphasisStyle: muted ? .muted : .default)
            config.pointOfInterestFilter = poi
            map.preferredConfiguration = config
        case .hybrid:
            let config = MKHybridMapConfiguration(elevationStyle: .realistic)
            config.pointOfInterestFilter = poi
            map.preferredConfiguration = config
        case .satellite:
            map.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .realistic)
        }
    }
}

extension MKPolygonRenderer {
    convenience init(boundary: MKPolygon) {
        self.init(polygon: boundary)
        strokeColor = UIColor.systemGreen.withAlphaComponent(0.8)
        fillColor = UIColor.systemGreen.withAlphaComponent(0.05)
        lineWidth = 1.25
        lineDashPattern = [6, 4]
        lineCap = .round
        lineJoin = .round
    }
}

extension MKPolylineRenderer {
    convenience init(trail: MKPolyline, color: UIColor, width: CGFloat) {
        self.init(polyline: trail)
        strokeColor = color
        lineWidth = width
        lineCap = .round
        lineJoin = .round
    }
}
