import SwiftUI
import MapKit

@MainActor
final class HikingWaypointMapPosition {
    weak var map: MKMapView?

    var location: CLLocation? {
        guard let map, map.showsUserLocation else { return nil }
        return map.userLocation.location
    }
}

struct HikingMapSurface: View {
    let isActive: Bool
    let isPaused: Bool
    let bottomInset: CGFloat
    let location: CLLocation?
    let segments: [[CLLocationCoordinate2D]]
    let reference: [[CLLocationCoordinate2D]]
    var referenceID: String? = nil
    var waypoints: [HikingWaypoint] = []
    var onCapture: (() -> Void)?
    var onMark: (() -> Void)?
    var onWaypointSelect: ((HikingWaypoint) -> Void)?
    var onWaypointCluster: (([HikingWaypoint]) -> Void)?
    var waypointPosition: HikingWaypointMapPosition?
    let onRequestLocation: () -> Void
    let onClose: () -> Void

    @State private var style = TrailMapStyle.standard
    @State private var showPlaces = true
    @State private var showTrack = true
    @State private var searchTarget: HikingMapSearchTarget?
    @State private var details = false
    @State private var sheet: Inspector?
    @State private var trackingMode = MKUserTrackingMode.none
    @State private var navigationFeedback: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Inspector: Int, Identifiable {
        case layers, gps, search
        var id: Int { rawValue }
    }

    private func gpsStatus(at now: Date) -> String {
        guard let location, location.horizontalAccuracy >= 0 else { return "等待定位" }
        if now.timeIntervalSince(location.timestamp) > 30 { return "上次定位" }
        return location.horizontalAccuracy > 65 ? "定位较弱" : "GPS"
    }

    var body: some View {
        GeometryReader { geo in
            let available = geo.size.height - bottomInset
            ZStack(alignment: .top) {
                TrailMapView(location: location, segments: segments, reference: reference, referenceID: referenceID,
                             style: style, showPlaces: showPlaces, showTrack: showTrack,
                             trackingMode: $trackingMode, reduceMotion: reduceMotion,
                             searchTarget: searchTarget, bottomInset: bottomInset,
                             waypoints: waypoints, onWaypointSelect: onWaypointSelect,
                             onWaypointCluster: onWaypointCluster, waypointPosition: waypointPosition)
                    .ignoresSafeArea()

                if available > 90 {
                    VStack(spacing: 4) {
                        if isPaused {
                            Text("已暂停").font(.subheadline.bold()).frame(maxWidth: .infinity)
                                .padding(.vertical, 6).background(Color(red: 1, green: 0.83, blue: 0.27))
                        }
                        HStack(alignment: .top) {
                            tool("chevron.down", "收起记录页面", action: onClose)
                                .accessibilityIdentifier("recording.close")
                            Spacer()
                            if isActive {
                                Button { sheet = .gps } label: {
                                    TimelineView(.periodic(from: .now, by: 5)) { timeline in
                                        Label(gpsStatus(at: timeline.date), systemImage: "cellularbars")
                                    }.font(.caption2.bold())
                                        .padding(.horizontal, 8).padding(.vertical, 5)
                                        .foregroundStyle(.white)
                                        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5))
                                }
                            } else {
                                Button { sheet = .layers } label: {
                                    HikingMapLayerTile(center: reference.first?.first ?? location?.coordinate,
                                                       mapType: style == .standard ? .standard : style == .hybrid ? .hybrid : .satellite,
                                                       label: style.rawValue, symbol: style.symbol)
                                }.accessibilityLabel("地图图层")
                            }
                        }.padding(.horizontal, 14)
                    }.padding(.top, 4)
                }

                if available > 180 {
                    VStack {
                        Spacer()
                        HStack(alignment: .bottom) {
                            navigationButton
                            Spacer()
                            VStack(spacing: 5) {
                                if isActive, let onCapture {
                                    tool("camera", "拍摄沿途照片", action: onCapture)
                                        .accessibilityIdentifier("recording.capture")
                                }
                                if isActive, let onMark {
                                    tool("mappin.and.ellipse", "添加路况标记", action: onMark)
                                        .accessibilityIdentifier("recording.mark")
                                }
                                if available >= 330 || !isActive {
                                    if isActive { tool("square.2.layers.3d", "地图图层") { sheet = .layers } }
                                    tool("magnifyingglass", "搜索地点") { sheet = .search }
                                    tool("info.circle", "位置详情") { sheet = .gps }
                                } else {
                                    Menu {
                                        Button("地图图层", systemImage: "square.2.layers.3d") { sheet = .layers }
                                        Button("搜索地点", systemImage: "magnifyingglass") { sheet = .search }
                                        Button("位置详情", systemImage: "info.circle") { sheet = .gps }
                                    } label: {
                                        Image(systemName: "ellipsis").frame(width: 44, height: 44)
                                            .background(.regularMaterial, in: Circle())
                                    }.accessibilityLabel("更多地图工具")
                                }
                            }
                        }.padding(.horizontal, 14)
                    }.padding(.bottom, max(0, bottomInset) + 10)
                }
                if let item = sheet, available > 130 {
                    VStack {
                        HStack {
                            Spacer()
                            tool("xmark", "关闭地图面板") { sheet = nil }
                        }
                        ScrollView { inspector(item) }
                    }
                    .padding(10)
                    .frame(maxWidth: 410, maxHeight: min(330, available - 12))
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                    .shadow(radius: 4)
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .accessibilityElement(children: .contain)
                }
            }
        }
        .onChange(of: sheet) { _, item in
            if item == .gps { onRequestLocation() }
        }
        .onAppear {
            if isActive && referenceID == nil { trackingMode = .follow }
        }
        .onChange(of: isActive) { _, active in
            if active { trackingMode = .follow }
        }
        .onChange(of: trackingMode) { navigationFeedback = modeName }
        .task(id: navigationFeedback) {
            guard navigationFeedback != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { navigationFeedback = nil }
        }
        .foregroundStyle(Color(red: 0.08, green: 0.12, blue: 0.09))
    }

    @ViewBuilder private func inspector(_ item: Inspector) -> some View {
            switch item {
            case .layers:
                VStack(alignment: .leading, spacing: 20) {
                    Picker("地图设置", selection: $details) {
                        Text("图层").tag(false)
                        Text("细节").tag(true)
                    }.pickerStyle(.segmented).frame(width: 166).frame(maxWidth: .infinity)
                    if details {
                        Toggle("地图兴趣点", isOn: $showPlaces)
                        Toggle("本次轨迹", isOn: $showTrack)
                    } else {
                        Text("底图").font(.headline)
                        HStack(spacing: 10) {
                            ForEach(TrailMapStyle.allCases, id: \.self) { item in
                                Button {
                                    style = item
                                } label: {
                                    VStack(spacing: 9) {
                                        Image(systemName: item.symbol).font(.title2)
                                        Text(item.rawValue).font(.subheadline)
                                    }.frame(maxWidth: .infinity).padding(.vertical, 14)
                                        .background(.green.opacity(style == item ? 0.19 : 0.06), in: RoundedRectangle(cornerRadius: 12))
                                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(style == item ? Color.primary : .clear))
                                }.accessibilityAddTraits(style == item ? .isSelected : [])
                            }
                        }
                        Text("Apple 地图提供底图。离线时，已采集的位置和轨迹仍可显示。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                }.padding(.horizontal, 12).padding(.bottom, 12)
            case .search:
                if searchTarget != nil {
                    Button("移除搜索标记") { searchTarget = nil }
                }
                HikingMapPlaceSearch(center: reference.first?.first ?? location?.coordinate) { place in
                    searchTarget = place
                    sheet = nil
                }.padding(.horizontal, 12)
            case .gps:
                VStack(alignment: .leading, spacing: 14) {
                    Label("位置详情", systemImage: "location.circle").font(.title2.bold())
                    if let fix = location, CLLocationCoordinate2DIsValid(fix.coordinate) {
                        LabeledContent("经度", value: String(format: "%.6f°", fix.coordinate.longitude))
                        LabeledContent("纬度", value: String(format: "%.6f°", fix.coordinate.latitude))
                        if fix.horizontalAccuracy >= 0 {
                            LabeledContent("水平精度", value: "±\(Int(fix.horizontalAccuracy.rounded())) 米")
                        }
                        if let meters = HikingRouteProximity.meters(from: fix.coordinate, to: reference) {
                            LabeledContent("至参考线路的估算距离",
                                           value: meters.formatted(.number.precision(.fractionLength(0))) + " 米")
                        }
                        LabeledContent("采样时间", value: fix.timestamp.formatted(date: .omitted, time: .standard))
                    } else {
                        Text("尚未获得有效的位置。").foregroundStyle(.secondary)
                        Button("请求当前位置", action: onRequestLocation)
                    }
                    Spacer()
                }.padding(.horizontal, 12).padding(.bottom, 12)
            }
    }

    private var modeName: String {
        switch trackingMode {
        case .follow: "北向跟随"
        case .followWithHeading: "航向跟随"
        default: "自由浏览"
        }
    }

    private var navigationButton: some View {
        let symbol: String
        let next: MKUserTrackingMode
        switch trackingMode {
        case .follow:
            symbol = "location.fill"
            next = .followWithHeading
        case .followWithHeading:
            symbol = "location.north.line.fill"
            next = .none
        default:
            symbol = "location"
            next = .follow
        }
        return tool(symbol, "地图导航模式") { selectTracking(next) }
            .accessibilityIdentifier("recording.recenter")
            .accessibilityValue(modeName)
            .accessibilityHint("轻点切换模式，长按选择。没有指南针时按移动方向跟随，静止时朝北。")
            .contextMenu {
                Picker("地图导航模式", selection: Binding(get: { trackingMode }, set: selectTracking)) {
                    Text("自由浏览").tag(MKUserTrackingMode.none)
                    Text("北向跟随").tag(MKUserTrackingMode.follow)
                    Text("航向跟随").tag(MKUserTrackingMode.followWithHeading)
                }.pickerStyle(.inline)
            }
            .overlay(alignment: .leading) {
                if let navigationFeedback {
                    Text(navigationFeedback)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                        .fixedSize().offset(x: 50)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }

    private func selectTracking(_ mode: MKUserTrackingMode) {
        trackingMode = mode
        if mode != .none { onRequestLocation() }
    }

    private func tool(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 19, weight: .medium))
                .frame(width: 42, height: 42).background(.white.opacity(0.94), in: Circle())
                .overlay(Circle().stroke(.black.opacity(0.1), lineWidth: 0.7)).frame(width: 44, height: 44)
        }.accessibilityLabel(title)
    }
}

private enum TrailMapStyle: String, CaseIterable {
    case standard = "标准", hybrid = "混合", satellite = "卫星"
    var symbol: String {
        switch self {
        case .standard: "map"
        case .hybrid: "square.2.layers.3d"
        case .satellite: "globe.asia.australia.fill"
        }
    }
}

private final class TrailMapCanvas: MKMapView {
    var afterLayout: ((MKMapView) -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        afterLayout?(self)
    }
}

private struct TrailMapView: UIViewRepresentable {
    let location: CLLocation?
    let segments: [[CLLocationCoordinate2D]]
    let reference: [[CLLocationCoordinate2D]]
    let referenceID: String?
    let style: TrailMapStyle
    let showPlaces: Bool
    let showTrack: Bool
    @Binding var trackingMode: MKUserTrackingMode
    let reduceMotion: Bool
    let searchTarget: HikingMapSearchTarget?
    let bottomInset: CGFloat

    let waypoints: [HikingWaypoint]
    let onWaypointSelect: ((HikingWaypoint) -> Void)?
    let onWaypointCluster: (([HikingWaypoint]) -> Void)?
    let waypointPosition: HikingWaypointMapPosition?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = TrailMapCanvas()
        map.delegate = context.coordinator
        context.coordinator.map = map
        waypointPosition?.map = map
        context.coordinator.observeAuthorization()
        map.showsCompass = false
        map.showsScale = false
        let scale = MKScaleView(mapView: map)
        scale.scaleVisibility = .visible
        scale.translatesAutoresizingMaskIntoConstraints = false
        map.addSubview(scale)
        let compass = MKCompassButton(mapView: map)
        compass.compassVisibility = .adaptive
        compass.translatesAutoresizingMaskIntoConstraints = false
        compass.accessibilityIdentifier = "recording.compass"
        map.addSubview(compass)
        NSLayoutConstraint.activate([
            compass.leadingAnchor.constraint(equalTo: map.safeAreaLayoutGuide.leadingAnchor, constant: 18),
            compass.topAnchor.constraint(equalTo: scale.bottomAnchor, constant: 8),
            scale.leadingAnchor.constraint(equalTo: map.leadingAnchor, constant: 18),
            scale.topAnchor.constraint(equalTo: map.safeAreaLayoutGuide.topAnchor, constant: 54)
        ])
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let state = context.coordinator
        (map as? TrailMapCanvas)?.afterLayout = { [weak state] view in
            state?.fitReferenceIfVisible(on: view, bottomInset: bottomInset, animated: false)
        }
        let margin = min(max(0, bottomInset), max(0, map.bounds.height - 120))
        if map.layoutMargins.bottom != margin {
            map.layoutMargins = UIEdgeInsets(top: 12, left: 10, bottom: margin, right: 10)
        }
        if state.style != style || state.showsPlaces != showPlaces {
            let poi: MKPointOfInterestFilter = showPlaces ? .includingAll : .excludingAll
            switch style {
            case .standard:
                let config = MKStandardMapConfiguration(elevationStyle: .realistic)
                config.pointOfInterestFilter = poi
                map.preferredConfiguration = config
            case .hybrid:
                let config = MKHybridMapConfiguration(elevationStyle: .realistic)
                config.pointOfInterestFilter = poi
                map.preferredConfiguration = config
            case .satellite:
                map.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .realistic)
            }
            state.style = style
            state.showsPlaces = showPlaces
        }

        state.publishMode = { newMode in
            if trackingMode != newMode { trackingMode = newMode }
        }
        state.reduceMotion = reduceMotion
        state.applyTracking(trackingMode, on: map, animated: !reduceMotion)
        if let location { state.followCourse(location, on: map) }
        state.waypointLayer.onSelect = onWaypointSelect
        state.waypointLayer.onCluster = onWaypointCluster
        state.waypointLayer.draw(waypoints, on: map)
        state.drawTracks(showTrack ? segments : [], on: map)
        state.drawReference(reference, id: referenceID, on: map)
        state.fitReferenceIfVisible(on: map, bottomInset: bottomInset, animated: !reduceMotion)
        state.showSearchTarget(searchTarget, on: map, animated: !reduceMotion)
    }

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) {
        map.delegate = nil
        map.showsUserLocation = false
        coordinator.authorization.delegate = nil
        (map as? TrailMapCanvas)?.afterLayout = nil
    }

    final class Coordinator: NSObject, MKMapViewDelegate, @preconcurrency CLLocationManagerDelegate {
        var style: TrailMapStyle?
        var showsPlaces: Bool?
        weak var map: MKMapView?
        let authorization = CLLocationManager()
        var publishMode: ((MKUserTrackingMode) -> Void)?
        private var desiredMode: MKUserTrackingMode = .none
        private var lastRequestedMode: MKUserTrackingMode?
        private var searchID: UUID?
        private var searchPin: MKPointAnnotation?
        let waypointLayer = HikingMapWaypoints()
        var reduceMotion = false
        private var lastCourseFix: CLLocation?
        private var usesGPSCourse: Bool {
            desiredMode == .followWithHeading && !CLLocationManager.headingAvailable()
        }

        func observeAuthorization() {
            authorization.delegate = self
            updateAuthorization()
        }

        func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
            updateAuthorization()
        }

        private func updateAuthorization() {
            guard let map else { return }
            let status = authorization.authorizationStatus
            let allowed = status == .authorizedWhenInUse || status == .authorizedAlways
            // Permission prompts are initiated by the recording screen's explicit user actions.
            map.showsUserLocation = allowed
            if allowed {
                setNativeMode(desiredMode, on: map, animated: false)
            } else if status == .denied || status == .restricted {
                releaseCamera(on: map)
            }
        }

        func applyTracking(_ mode: MKUserTrackingMode, on map: MKMapView, animated: Bool) {
            guard mode != lastRequestedMode else { return }
            lastRequestedMode = mode
            desiredMode = mode
            if mode != .none { pendingReferenceRect = nil }
            if map.showsUserLocation {
                setNativeMode(mode, on: map, animated: animated)
            } else if authorization.authorizationStatus == .denied || authorization.authorizationStatus == .restricted {
                releaseCamera(on: map)
            }
        }

        private func setNativeMode(_ mode: MKUserTrackingMode, on map: MKMapView, animated: Bool) {
            lastCourseFix = nil
            if usesGPSCourse {
                if map.userTrackingMode != .none { map.setUserTrackingMode(.none, animated: false) }
                if let fix = map.userLocation.location { followCourse(fix, on: map) }
                return
            }
            if mode == .follow && abs(map.camera.heading) > 0.1,
               let camera = map.camera.copy() as? MKMapCamera {
                camera.heading = 0
                map.setCamera(camera, animated: false)
            }
            if map.userTrackingMode != mode { map.setUserTrackingMode(mode, animated: animated) }
        }

        private func releaseCamera(on map: MKMapView) {
            updateModeFromMap(.none)
            if map.userTrackingMode != .none { map.setUserTrackingMode(.none, animated: false) }
        }

        private func updateModeFromMap(_ mode: MKUserTrackingMode) {
            desiredMode = mode
            DispatchQueue.main.async { [weak self] in
                guard let self, desiredMode == mode else { return }
                publishMode?(mode)
            }
        }

        func mapView(_ mapView: MKMapView, didChange mode: MKUserTrackingMode, animated: Bool) {
            // MapKit ends follow on a pan. Its own mode event also covers the compass and accessibility gestures.
            guard mode == mapView.userTrackingMode, !usesGPSCourse else { return }
            updateModeFromMap(mode)
        }

        func mapView(_ mapView: MKMapView, didUpdate userLocation: MKUserLocation) {
            if let fix = userLocation.location { followCourse(fix, on: mapView) }
        }

        func followCourse(_ fix: CLLocation, on map: MKMapView) {
            guard usesGPSCourse, map.showsUserLocation, fix.horizontalAccuracy >= 0,
                  CLLocationCoordinate2DIsValid(fix.coordinate),
                  abs(fix.timestamp.timeIntervalSinceNow) <= 30,
                  lastCourseFix.map({ fix.timestamp > $0.timestamp }) ?? true,
                  let camera = map.camera.copy() as? MKMapCamera else { return }
            // Devices without a magnetometer can orient to an observed direction of travel.
            // Use north while stationary or when Core Location has no reliable course.
            let hasCourse = fix.course >= 0 && fix.speed >= 0.5 && fix.horizontalAccuracy <= 65
            camera.heading = hasCourse ? fix.course : 0
            camera.centerCoordinate = fix.coordinate
            if lastCourseFix == nil && map.region.span.latitudeDelta > 10 {
                camera.centerCoordinateDistance = 1000
            }
            lastCourseFix = fix
            map.setCamera(camera, animated: !reduceMotion)
        }

        func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
            if usesGPSCourse, isBrowsing(mapView) { releaseCamera(on: mapView) }
        }

        private func isBrowsing(_ view: UIView) -> Bool {
            if view.gestureRecognizers?.contains(where: {
                ($0 is UIPanGestureRecognizer || $0 is UIRotationGestureRecognizer) &&
                    ($0.state == .began || $0.state == .changed)
            }) == true { return true }
            return view.subviews.contains(where: isBrowsing)
        }

        func showSearchTarget(_ target: HikingMapSearchTarget?, on map: MKMapView, animated: Bool) {
            guard searchID != target?.id else { return }
            searchID = target?.id
            if let searchPin { map.removeAnnotation(searchPin); self.searchPin = nil }
            guard let target else { return }
            pendingReferenceRect = nil
            releaseCamera(on: map)
            let pin = MKPointAnnotation()
            pin.title = target.name
            pin.coordinate = target.coordinate
            searchPin = pin
            map.addAnnotation(pin)
            map.setRegion(.init(center: target.coordinate, latitudinalMeters: 850, longitudinalMeters: 850), animated: animated)
            map.selectAnnotation(pin, animated: false)
        }

        // Completed chunks are immutable. Only the growing tail needs a new renderer.
        private struct Chunk: Hashable { let segment: Int; let start: Int }
        private var lines: [Chunk: MKPolyline] = [:]
        private var guideID: String?
        private var guides: [MKPolyline] = []
        private var guidePins: [MKPointAnnotation] = []
        private var pendingReferenceRect: MKMapRect?

        static func samePoint(_ a: MKMapPoint, _ b: MKMapPoint) -> Bool { a.x == b.x && a.y == b.y }
        func drawTracks(_ segments: [[CLLocationCoordinate2D]], on map: MKMapView) {
            var keep = Set<Chunk>()
            for (segmentIndex, segment) in segments.enumerated() where segment.count > 1 {
                for start in stride(from: 0, to: segment.count - 1, by: 128) {
                    let key = Chunk(segment: segmentIndex, start: start)
                    keep.insert(key)
                    let end = min(start + 128, segment.count - 1)
                    if let existing = lines[key], existing.pointCount == end - start + 1,
                       Self.samePoint(existing.points()[0], MKMapPoint(segment[start])),
                       Self.samePoint(existing.points()[existing.pointCount-1], MKMapPoint(segment[end])) { continue }
                    if let old = lines[key] { map.removeOverlay(old) }
                    let coords = Array(segment[start...end])
                    let line = MKPolyline(coordinates: coords, count: coords.count)
                    lines[key] = line
                    map.addOverlay(line, level: .aboveRoads)
                }
            }
            for key in Set(lines.keys).subtracting(keep) {
                if let line = lines.removeValue(forKey: key) { map.removeOverlay(line) }
            }
        }
        func drawReference(_ segments: [[CLLocationCoordinate2D]], id: String?, on map: MKMapView) {
            // Saved records are immutable. Live GPS updates must leave the preview camera alone.
            guard id != guideID else { return }
            guideID = id
            map.removeOverlays(guides)
            map.removeAnnotations(guidePins)
            guides.removeAll()
            guidePins.removeAll()
            pendingReferenceRect = nil
            guard id != nil else { return }

            var extent = MKMapRect.null
            for segment in segments {
                if segment.count > 1 {
                    let line = MKPolyline(coordinates: segment, count: segment.count)
                    guides.append(line)
                    extent = extent.union(line.boundingMapRect)
                } else if let only = segment.first {
                    let pin = MKPointAnnotation()
                    pin.title = "参考轨迹点"
                    pin.coordinate = only
                    guidePins.append(pin)
                    let p = MKMapPoint(only)
                    extent = extent.union(MKMapRect(x: p.x, y: p.y, width: 1, height: 1))
                }
            }
            map.addOverlays(guides, level: .aboveRoads)
            map.addAnnotations(guidePins)
            if !extent.isNull {
                let pad = MKMapPointsPerMeterAtLatitude(extent.origin.coordinate.latitude) * 25
                pendingReferenceRect = extent.insetBy(dx: -pad, dy: -pad)
                releaseCamera(on: map)
            }
        }

        func fitReferenceIfVisible(on map: MKMapView, bottomInset: CGFloat, animated: Bool) {
            guard let rect = pendingReferenceRect, map.bounds.width > 0,
                  map.bounds.height - bottomInset > 160 else { return }
            pendingReferenceRect = nil
            let top = map.safeAreaInsets.top + 54
            let bottom = min(bottomInset + map.safeAreaInsets.bottom + 32, map.bounds.height - top - 45)
            map.setVisibleMapRect(rect, edgePadding: .init(top: top, left: 24, bottom: max(bottom, 0), right: 24),
                                  animated: animated)
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            waypointLayer.selectCluster(view.annotation, on: mapView)
        }

        func mapView(_ mapView: MKMapView, annotationView view: MKAnnotationView,
                     calloutAccessoryControlTapped control: UIControl) {
            waypointLayer.open(view.annotation)
        }

        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let view = waypointLayer.view(for: annotation, on: map) { return view }
            if guidePins.contains(where: { $0 === annotation }) {
                let marker = (map.dequeueReusableAnnotationView(withIdentifier: "guide-point") as? MKMarkerAnnotationView)
                    ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: "guide-point")
                marker.annotation = annotation
                marker.markerTintColor = .systemOrange
                return marker
            }
            if let searchPin, searchPin === annotation {
                let marker = (map.dequeueReusableAnnotationView(withIdentifier: "search-point") as? MKMarkerAnnotationView)
                    ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: "search-point")
                marker.annotation = annotation
                marker.canShowCallout = true
                marker.markerTintColor = .systemRed
                return marker
            }
            return nil // Native MKUserLocation includes the accuracy halo and heading indicator.
        }
        func mapView(_ map: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let line = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let renderer = MKPolylineRenderer(polyline: line)
            let isGuide = guides.contains { $0 === line }
            renderer.strokeColor = isGuide ? UIColor.systemOrange : UIColor(red: 0.08, green: 0.47, blue: 0.23, alpha: 1)
            renderer.lineWidth = isGuide ? 4 : 5
            renderer.lineCap = .round
            renderer.lineJoin = .round
            if isGuide { renderer.lineDashPattern = [7, 5] }
            return renderer
        }

    }
}
