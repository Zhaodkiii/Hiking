import SwiftUI
import MapKit

struct HikingMapSurface: View {
    let isActive: Bool
    let isPaused: Bool
    let bottomInset: CGFloat
    let location: CLLocation?
    let segments: [[CLLocationCoordinate2D]]
    let reference: [[CLLocationCoordinate2D]]
    var referenceID: String? = nil
    let onRequestLocation: () -> Void
    let onClose: () -> Void

    @State private var style = TrailMapStyle.standard
    @State private var showPlaces = true
    @State private var showTrack = true
    @State private var details = false
    @State private var sheet: Inspector?
    @State private var centerRequest = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Inspector: Int, Identifiable {
        case layers, gps
        var id: Int { rawValue }
    }

    private var gpsStatus: String {
        guard let location, location.horizontalAccuracy >= 0 else { return "等待定位" }
        if Date().timeIntervalSince(location.timestamp) > 30 { return "上次定位" }
        return location.horizontalAccuracy > 65 ? "定位较弱" : "GPS"
    }

    var body: some View {
        GeometryReader { geo in
            let available = geo.size.height - bottomInset
            ZStack(alignment: .top) {
                TrailMapView(location: location, segments: segments, reference: reference, referenceID: referenceID,
                             style: style, showPlaces: showPlaces, showTrack: showTrack,
                             centerRequest: centerRequest, reduceMotion: reduceMotion,
                             bottomInset: bottomInset)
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
                                    Label(gpsStatus, systemImage: "cellularbars").font(.caption2.bold())
                                        .padding(.horizontal, 8).padding(.vertical, 5)
                                        .foregroundStyle(.white)
                                        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5))
                                }
                            } else {
                                Button { sheet = .layers } label: {
                                    VStack(spacing: 4) {
                                        Image(systemName: style.symbol)
                                            .font(.system(size: 23, weight: .medium))
                                            .frame(width: 57, height: 40)
                                            .background(.green.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                                        Text(style.rawValue).font(.caption2.bold())
                                    }.padding(6).background(.white, in: RoundedRectangle(cornerRadius: 13))
                                        .shadow(color: .black.opacity(0.16), radius: 4, y: 2)
                                }.accessibilityLabel("地图图层")
                            }
                        }.padding(.horizontal, 14)
                    }.padding(.top, 4)
                }

                if available > 180 {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            VStack(spacing: 5) {
                                if isActive { tool("square.2.layers.3d", "地图图层") { sheet = .layers } }
                                tool("location.fill", "回到我的位置") {
                                    centerRequest += 1
                                    onRequestLocation()
                                }.accessibilityIdentifier("recording.recenter")
                                tool("info.circle", "位置详情") { sheet = .gps }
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
            case .gps:
                VStack(alignment: .leading, spacing: 14) {
                    Label("位置详情", systemImage: "location.circle").font(.title2.bold())
                    if let fix = location, CLLocationCoordinate2DIsValid(fix.coordinate) {
                        LabeledContent("经度", value: String(format: "%.6f°", fix.coordinate.longitude))
                        LabeledContent("纬度", value: String(format: "%.6f°", fix.coordinate.latitude))
                        if fix.horizontalAccuracy >= 0 {
                            LabeledContent("水平精度", value: "±\(Int(fix.horizontalAccuracy.rounded())) 米")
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
    let centerRequest: Int
    let reduceMotion: Bool
    let bottomInset: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = TrailMapCanvas()
        map.delegate = context.coordinator
        map.showsUserLocation = false // The recording session owns location updates.
        map.showsCompass = false
        map.showsScale = false
        let scale = MKScaleView(mapView: map)
        scale.scaleVisibility = .visible
        scale.translatesAutoresizingMaskIntoConstraints = false
        map.addSubview(scale)
        NSLayoutConstraint.activate([
            scale.leadingAnchor.constraint(equalTo: map.leadingAnchor, constant: 18),
            scale.topAnchor.constraint(equalTo: map.safeAreaLayoutGuide.topAnchor, constant: 83)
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

        state.drawTracks(showTrack ? segments : [], on: map)
        state.drawReference(reference, id: referenceID, on: map)
        state.fitReferenceIfVisible(on: map, bottomInset: bottomInset, animated: !reduceMotion)

        if centerRequest != state.centerRequest {
            state.follow = true
            state.centerRequest = centerRequest
            state.lastCenter = nil
        }

        guard let fix = location, fix.horizontalAccuracy >= 0,
              CLLocationCoordinate2DIsValid(fix.coordinate) else {
            if let pin = state.pin { map.removeAnnotation(pin); state.pin = nil }
            return
        }
        if let pin = state.pin {
            if !Coordinator.equal(pin.coordinate, fix.coordinate) { pin.coordinate = fix.coordinate }
        } else {
            let pin = MKPointAnnotation()
            pin.coordinate = fix.coordinate
            pin.title = "我的位置"
            state.pin = pin
            map.addAnnotation(pin)
        }

        if state.follow && (state.lastCenter.map { $0.distance(from: fix) > 8 } ?? true) {
            let first = state.lastCenter == nil
            state.lastCenter = fix
            if first {
                let span = min(4500, max(850, fix.horizontalAccuracy * 6))
                map.setRegion(MKCoordinateRegion(center: fix.coordinate, latitudinalMeters: span,
                                                 longitudinalMeters: span), animated: !reduceMotion && centerRequest > 0)
            } else {
                map.setCenter(fix.coordinate, animated: !reduceMotion)
            }
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var style: TrailMapStyle?
        var showsPlaces: Bool?
        var centerRequest = 0
        var follow = true
        var lastCenter: CLLocation?
        var pin: MKPointAnnotation?
        // Completed chunks are immutable. Only the growing tail needs a new renderer.
        private struct Chunk: Hashable { let segment: Int; let start: Int }
        private var lines: [Chunk: MKPolyline] = [:]
        private var guideID: String?
        private var guides: [MKPolyline] = []
        private var guidePins: [MKPointAnnotation] = []
        private var pendingReferenceRect: MKMapRect?

        static func equal(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Bool {
            a.latitude == b.latitude && a.longitude == b.longitude
        }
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
                follow = false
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

        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if guidePins.contains(where: { $0 === annotation }) {
                let marker = (map.dequeueReusableAnnotationView(withIdentifier: "guide-point") as? MKMarkerAnnotationView)
                    ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: "guide-point")
                marker.annotation = annotation
                marker.markerTintColor = .systemOrange
                return marker
            }
            let view = map.dequeueReusableAnnotationView(withIdentifier: "session-fix")
                ?? MKAnnotationView(annotation: annotation, reuseIdentifier: "session-fix")
            view.annotation = annotation
            view.frame.size = CGSize(width: 20, height: 20)
            view.backgroundColor = .systemBlue
            view.layer.cornerRadius = 10
            view.layer.borderColor = UIColor.white.cgColor
            view.layer.borderWidth = 2.5
            view.layer.shadowColor = UIColor.systemBlue.cgColor
            view.layer.shadowRadius = 5
            view.layer.shadowOpacity = 0.6
            view.layer.shadowOffset = .zero
            view.accessibilityLabel = "我的位置"
            return view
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

        func mapView(_ map: MKMapView, regionWillChangeAnimated animated: Bool) {
            if userGesture(in: map) { follow = false }
        }
        private func userGesture(in view: UIView) -> Bool {
            if view.gestureRecognizers?.contains(where: { $0.state == .began || $0.state == .changed }) == true {
                return true
            }
            return view.subviews.contains(where: userGesture)
        }
    }
}
