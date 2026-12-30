import SwiftUI
import MapKit
import Combine

#if DEBUG
extension EnvironmentValues {
    @Entry var debugHikePicker: Binding<Bool> = .constant(false)
}
#endif

struct HikingMapSurface: View {
    #if DEBUG
    @Environment(\.debugHikePicker) private var debugPicker
    #endif
    let isActive: Bool
    let isPaused: Bool
    let bottomInset: CGFloat
    var viewportInset: CGFloat? = nil
    var drawer: RecordingDrawerGeometry? = nil
    var previewingRecovery = false
    let location: CLLocation?
    let segments: [[CLLocationCoordinate2D]]
    let reference: [[CLLocationCoordinate2D]]
    var referenceID: String? = nil
    var waypoints: [HikingWaypoint] = []
    var deviationStatus: HikingReferenceDeviation.Status?
    var offRoutePoint: CLLocationCoordinate2D? = nil
    var routePanelOpen = false
    var editingComment = false
    var deferMapUpdates = false
    var onCapture: (() -> Void)?
    var onMark: (() -> Void)?
    var onWaypointSelect: ((HikingWaypoint) -> Void)?
    var onWaypointCluster: (([HikingWaypoint]) -> Void)?
    var waypointClusterPresented: Bool? = nil
    var highlightedWaypointID: String? = nil
    var draftWaypoint: HikingWaypoint? = nil
    var recordingTools: RecordingMapTools? = nil
    var channelSession: RecordingLiveSession? = nil
    var boundaryID: String? = nil
    var routeGuidance: AnyView? = nil
    var focusTarget: HikingMapSearchTarget? = nil
    var onDiscoveryCenter: ((CLLocationCoordinate2D?) -> Void)?
    var nearbyTeams: [NearbyTeam] = []
    var onNearby: (([NearbyTeam]) -> Void)?
    var livePeople: [LivePerson] = []
    var inspector: LiveHikeInspector?
    var onLive: (([LivePerson]) -> Void)? = nil
    var overviewID = 0
    var nextMarker: HikingReferenceMarker? = nil
    var previewID: UUID? = nil
    let authorization: CLAuthorizationStatus
    var makeCanvas: () -> TrailMapCanvas = { TrailMapCanvas() }
    var heading: CLLocationDirection?
    var onHeadingFollow: ((Bool) -> Void)?
    let onRequestLocation: () -> Void
    let onClose: () -> Void

    @Environment(\.destinationAPI) private var destinationAPI
    @State private var boundaryPlace: HikingDestination?
    @State private var offlineTiles: HikingRasterTiles?
    @State private var showOffline = false
    @State private var style = TrailMapStyle.standard
    @State private var showPlaces = true
    @State private var showTrack = true
    @State private var searchTarget: HikingMapSearchTarget?
    @State private var details = false
    @State private var sheet: Inspector?
    @StateObject private var tracking = HikingMapTracking()
    private var authorized: Bool { HikingMapTracking.allowed(authorization) }
    @State private var toolbarHeight: CGFloat = 54
    @State private var inputHeight: CGFloat = 0
    @Environment(\.appFeedback) private var feedback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Inspector: Int, Identifiable {
        case layers, gps, search
        var id: Int { rawValue }
    }

    @ViewBuilder
    private func deviationBanner(_ status: HikingReferenceDeviation.Status) -> some View {
        switch status {
        case .approaching(let meters):
            Text(L10n.ui("尚未到达线路 · 距线路约 ") + RecordingRouteDistance.text(Double(meters)))
                .font(.footnote.bold()).padding(10).background(.regularMaterial, in: Capsule())
        case .offRoute(let meters):
            Label(L10n.ui("已偏离参考线路约 {1} 米", "\(meters)"), systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.bold())
                .padding(.horizontal, 14).padding(.vertical, 9)
                .foregroundStyle(.black)
                .background(.yellow, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityIdentifier("recording.offRoute")
        case .waiting, .weakSignal:
            Label(status == .weakSignal ? L10n.ui("定位精度不足，暂停偏航判断") : L10n.ui("等待可靠定位"), systemImage: "location.slash")
                .font(.footnote)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityIdentifier("recording.routeLocationUnavailable")
        case .onRoute:
            EmptyView()
        }
    }

    private func gpsStatus(at now: Date) -> String {
        guard let location, location.horizontalAccuracy >= 0 else { return L10n.ui("等待定位") }
        if now.timeIntervalSince(location.timestamp) > 30 { return L10n.ui("上次定位") }
        return location.horizontalAccuracy > 50 ? L10n.ui("定位较弱") : "GPS"
    }

    var body: some View {
        let hasComments = recordingTools?.live.room != nil && recordingTools?.live.commentsEnabled == true
        let canvas = TrailMapView(makeCanvas: makeCanvas, deferUpdates: deferMapUpdates, paused: isPaused, isRecordingActivity: isActive, toolbarHeight: toolbarHeight,
                     compassOnRight: hasComments || (routeGuidance != nil && referenceID != nil), previewingRecovery: previewingRecovery, location: location, segments: segments, reference: reference, referenceID: referenceID,
                     tiles: showOffline ? offlineTiles : nil, style: style, showPlaces: showPlaces, showTrack: showTrack,
                     tracking: tracking, authorization: authorization, reduceMotion: reduceMotion,
                     searchTarget: searchTarget, bottomInset: viewportInset ?? bottomInset,
                     waypoints: waypoints, onWaypointSelect: onWaypointSelect,
                     onWaypointCluster: onWaypointCluster, waypointClusterPresented: waypointClusterPresented,
                     highlightedWaypointID: highlightedWaypointID, draftWaypoint: draftWaypoint,
                     heading: heading,
                     boundaryPlace: boundaryPlace?.id == boundaryID && previewID == nil ? boundaryPlace : nil,
                     boundaryAPI: destinationAPI,
                     focusTarget: focusTarget, onDiscoveryCenter: onDiscoveryCenter, nearbyTeams: nearbyTeams, onNearby: onNearby, livePeople: livePeople, inspector: inspector, onLive: onLive, overviewID: overviewID,
                     nextMarker: nextMarker, previewID: previewID, offRoutePoint: offRoutePoint)
            .id(showOffline ? offlineTiles?.version : nil)
            .ignoresSafeArea()
        ZStack {
            canvas
            controls
        }
        .task(id: boundaryID) {
            boundaryPlace = nil
            guard let boundaryID, let destinationAPI else { return }
            let place = try? await destinationAPI.destination(boundaryID)
            if !Task.isCancelled, place?.id == boundaryID { boundaryPlace = place }
        }
        .task(id: referenceID) {
            await loadOfflineMap()
        }
    }

    private func loadOfflineMap() async {
        offlineTiles = nil
        showOffline = false
        guard let referenceID, let server = destinationAPI?.baseURL,
              let package = HikingOfflineRouteStore.shared.packages(server: server).first(where: {
                  $0.route.versionId == referenceID
              }) else { return }
        let url = package.directory.appendingPathComponent("basemap.mbtiles")
        let tiles = await Task.detached { try? HikingRasterTiles.inspect(url) }.value
        guard !Task.isCancelled else { return }
        offlineTiles = tiles
        showOffline = tiles != nil
    }

    var controlsInset: CGFloat {
        let liveHeight = drawer?.height ?? 0
        return editingComment ? 0 : (liveHeight > 0 ? liveHeight : bottomInset)
    }

    private var controls: some View {
        GeometryReader { geo in
            let available = geo.size.height - controlsInset - inputHeight
            let commentsTop = toolbarHeight + 28
            let showShortcuts = isActive && !isPaused && !editingComment && recordingTools != nil &&
                previewID == nil && available > toolbarHeight + 178
            let showToolRow = !routePanelOpen && available > max(180, toolbarHeight + 64) && !editingComment
            let bottomClearance: CGFloat = editingComment || routePanelOpen ? 12 : 128
            ZStack(alignment: .top) {
                if available > 90 {
                    VStack(spacing: 4) {
                        if isPaused {
                            Text(L10n.ui("已暂停")).font(.subheadline.bold()).frame(maxWidth: .infinity)
                                .padding(.vertical, 6).background(Color(red: 1, green: 0.83, blue: 0.27))
                        }
                        HStack(alignment: .top) {
                            tool("chevron.down", L10n.ui("收起记录页面"), action: onClose)
                                .accessibilityIdentifier("recording.close")
                            #if DEBUG
                            if isActive && !isPaused && !editingComment {
                                DebugMapImportButton(picking: debugPicker)
                            }
                            #endif
                            Spacer(minLength: 0)
                            if isActive {
                                if let channelSession {
                                    RecordingChannelButtons(live: channelSession)
                                }
                                Menu {
                                    if !showShortcuts {
                                        if let onCapture { Button(L10n.ui("拍摄沿途照片"), systemImage: "camera", action: onCapture) }
                                        if let onMark { Button(L10n.ui("添加路况标记"), systemImage: "mappin.and.ellipse", action: onMark) }
                                        Divider()
                                    }
                                    Button(L10n.ui("地图图层"), systemImage: "square.2.layers.3d") { sheet = .layers }
                                    Button(L10n.ui("搜索地点"), systemImage: "magnifyingglass") { sheet = .search }
                                    Button(L10n.ui("位置详情"), systemImage: "info.circle") { sheet = .gps }
                                } label: {
                                    TimelineView(.periodic(from: .now, by: 5)) { timeline in
                                        let weakGPS = gpsStatus(at: timeline.date) != "GPS"
                                        Image(systemName: weakGPS ? "location.slash.fill" : "ellipsis")
                                            .foregroundStyle(weakGPS ? Color.orange : .primary)
                                            .frame(width: 44, height: 44).glassEffect(.regular.interactive(), in: .circle)
                                            .accessibilityValue(gpsStatus(at: timeline.date))
                                    }
                                }.accessibilityLabel(L10n.ui("更多地图工具")).accessibilityIdentifier("recording.tools")
                            } else {
                                Button { sheet = .layers } label: {
                                    HikingMapLayerTile(center: reference.first?.first ?? location?.coordinate,
                                                       mapType: style == .standard ? .standard : style == .hybrid ? .hybrid : .satellite,
                                                       label: L10n.ui(style.rawValue), symbol: style.symbol)
                                }.accessibilityLabel(L10n.ui("地图图层"))
                            }
                        }
                        .padding(.horizontal, 14)
                        #if DEBUG
                        if isActive && !isPaused && previewingRecovery {
                            Label(L10n.ui("测试轨迹 · 已停止 GPS 采集"), systemImage: "hammer.fill")
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(.regularMaterial, in: Capsule())
                                .allowsHitTesting(false)
                        }
                        #endif
                        if !routePanelOpen, let routeGuidance {
                            routeGuidance.padding(.horizontal, 14)
                        } else if !routePanelOpen, isActive, !isPaused, previewID == nil, let deviationStatus {
                            TimelineView(.periodic(from: .now, by: 3)) { timeline in
                                let fresh = location.map { timeline.date.timeIntervalSince($0.timestamp) <= 12 } ?? false
                                deviationBanner(fresh ? deviationStatus : .waiting)
                            }
                            .padding(.horizontal, 14)
                            .allowsHitTesting(false)
                        }
                    }.padding(.top, 4)
                    .reserveFeedbackSpace()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        toolbarHeight = $0 + 8
                    }
                }

                if let tools = recordingTools, tools.live.joined {
                    RecordingMapComments(live: tools.live, recording: tools.session,
                                         availableHeight: available - commentsTop - bottomClearance)
                        .padding(.horizontal, 14)
                        .padding(.top, commentsTop)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .opacity(sheet == nil ? 1 : 0)
                        .allowsHitTesting(sheet == nil)
                        .accessibilityHidden(sheet != nil)
                    RecordingLiveInput(live: tools.live)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 6)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { inputHeight = $0 }
                        .onDisappear { inputHeight = 0 }
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, controlsInset)
                }

                if showToolRow {
                    HStack(alignment: .bottom) {
                        if !isActive {
                            navigationButton
                            Spacer()
                            VStack(spacing: 5) {
                                tool("magnifyingglass", L10n.ui("搜索地点")) { sheet = .search }
                                tool("info.circle", L10n.ui("位置详情")) { sheet = .gps }
                            }
                        } else {
                            recordingToolRow(showShortcuts: showShortcuts)
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, max(0, controlsInset) + inputHeight + (showShortcuts ? 20 : 10))
                }
                if let item = sheet, available > 130 {
                    VStack {
                        HStack {
                            Spacer()
                            tool("xmark", L10n.ui("关闭地图面板")) { sheet = nil }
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
            onHeadingFollow?(authorized && tracking.mode != .none)
            if !previewingRecovery && authorization == .notDetermined { onRequestLocation() }
        }
        .onChange(of: tracking.mode) {
            onHeadingFollow?(authorized && tracking.mode != .none)
        }
        .onDisappear { onHeadingFollow?(false) }
        .foregroundStyle(.primary)
    }

    @ViewBuilder
    private func recordingToolRow(showShortcuts: Bool) -> some View {
        if let tools = recordingTools {
            VStack(spacing: 8) {
                RecordingChatButton(live: tools.live)
                if showShortcuts, let onCapture {
                    tool("camera", L10n.ui("拍摄沿途照片"), action: onCapture)
                        .accessibilityIdentifier("recording.quickCamera")
                }
            }
        }
        Spacer(minLength: 0)
        if let tools = recordingTools {
            RecordingNavigationButton(session: tools.session) { tools.live.present(.routes) }
                .frame(maxWidth: 200, alignment: .trailing)
        }
        VStack(spacing: 8) {
            if showShortcuts, let onMark {
                tool("mappin.and.ellipse", L10n.ui("添加路况标记"), action: onMark)
                    .accessibilityIdentifier("recording.quickMark")
            }
            navigationButton
        }
    }

    @ViewBuilder private func inspector(_ item: Inspector) -> some View {
            switch item {
            case .layers:
                VStack(alignment: .leading, spacing: 20) {
                    Picker(L10n.ui("地图设置"), selection: $details) {
                        Text(L10n.ui("图层")).tag(false)
                        Text(L10n.ui("细节")).tag(true)
                    }.pickerStyle(.segmented).frame(width: 166).frame(maxWidth: .infinity)
                    if details {
                        Toggle(L10n.ui("地图兴趣点"), isOn: $showPlaces)
                        Toggle(L10n.ui("本次轨迹"), isOn: $showTrack)
                        if !showOffline, boundaryPlace?.sourceKind == "osm",
                           let copyright = URL(string: "https://www.openstreetmap.org/copyright") {
                            Link(L10n.ui("边界数据 © OpenStreetMap contributors · ODbL"), destination: copyright)
                                .font(.footnote)
                        }
                    } else {
                        Text(L10n.ui("底图")).font(.headline)
                        if let offlineTiles {
                            Toggle(L10n.ui("使用离线底图 · 级别 {1}–{2}", "\(offlineTiles.minZoom)", "\(offlineTiles.maxZoom)"), isOn: $showOffline)
                        }
                        HStack(spacing: 10) {
                            ForEach(TrailMapStyle.allCases, id: \.self) { item in
                                Button {
                                    showOffline = false
                                    style = item
                                } label: {
                                    VStack(spacing: 9) {
                                        Image(systemName: item.symbol).font(.title2)
                                        Text(L10n.ui(item.rawValue)).font(.subheadline)
                                    }.frame(maxWidth: .infinity).padding(.vertical, 14)
                                        .background(.green.opacity(style == item ? 0.19 : 0.06), in: RoundedRectangle(cornerRadius: 12))
                                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(style == item ? Color.primary : .clear))
                                }.accessibilityAddTraits(style == item ? .isSelected : [])
                            }
                        }
                        Text(showOffline ? L10n.ui("底图来自本地 MBTiles，覆盖范围外仍显示轨迹。") : L10n.ui("Apple 地图提供底图。离线时，已采集的位置和轨迹仍可显示。"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                }.padding(.horizontal, 12).padding(.bottom, 12)
            case .search:
                if searchTarget != nil {
                    Button(L10n.ui("移除搜索标记")) { searchTarget = nil }
                }
                HikingMapPlaceSearch(center: reference.first?.first ?? location?.coordinate) { place in
                    searchTarget = place
                    sheet = nil
                }.padding(.horizontal, 12)
            case .gps:
                VStack(alignment: .leading, spacing: 14) {
                    Label(L10n.ui("位置详情"), systemImage: "location.circle").font(.title2.bold())
                    if let fix = location, CLLocationCoordinate2DIsValid(fix.coordinate) {
                        LabeledContent(L10n.ui("经度"), value: String(format: "%.6f°", fix.coordinate.longitude))
                        LabeledContent(L10n.ui("纬度"), value: String(format: "%.6f°", fix.coordinate.latitude))
                        if fix.horizontalAccuracy >= 0 {
                            LabeledContent(L10n.ui("水平精度"), value: L10n.ui("±{1} 米", "\(Int(fix.horizontalAccuracy.rounded()))"))
                        }
                        if let meters = HikingRouteProximity.meters(from: fix.coordinate, to: reference) {
                            LabeledContent(L10n.ui("至参考线路的估算距离"),
                                           value: meters.formatted(.number.precision(.fractionLength(0))) + L10n.ui(" 米"))
                        }
                        LabeledContent(L10n.ui("采样时间"), value: fix.timestamp.formatted(date: .omitted, time: .standard))
                    } else {
                        Text(L10n.ui("尚未获得有效的位置。")).foregroundStyle(.secondary)
                        Button(L10n.ui("请求当前位置"), action: onRequestLocation)
                    }
                    Spacer()
                }.padding(.horizontal, 12).padding(.bottom, 12)
            }
    }

    private var modeName: String { authorized ? tracking.mode.hikingButton.title : L10n.ui("定位未授权") }

    private var trackingHint: String? {
        if case .approaching = deviationStatus, tracking.mode == .none, !isPaused, previewID == nil {
            return L10n.ui("回到我的位置")
        }
        return nil
    }

    private var navigationButton: some View {
        let button = tracking.mode.hikingButton
        return tool(HikingMapTracking.symbol(for: tracking.mode, authorization: authorization), tracking.mode == .none ? L10n.ui("回到我的位置") : L10n.ui("地图导航模式")) { selectTracking(button.next) }
            .accessibilityIdentifier("recording.recenter")
            .accessibilityValue(modeName)
            .accessibilityHint(L10n.ui("轻点切换跟随模式，长按选择。"))
            .contextMenu {
                Picker(L10n.ui("地图导航模式"), selection: Binding(get: { tracking.mode }, set: selectTracking)) {
                    Text(L10n.ui("自由浏览")).tag(MKUserTrackingMode.none)
                    Text(L10n.ui("北向跟随")).tag(MKUserTrackingMode.follow)
                    Text(L10n.ui("航向跟随")).tag(MKUserTrackingMode.followWithHeading)
                }.pickerStyle(.inline)
            }
            .overlay(alignment: isActive ? .trailing : .leading) {
                if let trackingHint {
                    Text(trackingHint)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                        .fixedSize()
                        .offset(x: isActive ? -52 : 52, y: recordingTools == nil ? 0 : -52)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }

    private func selectTracking(_ mode: MKUserTrackingMode) {
        guard authorized && !previewingRecovery else { onRequestLocation(); return }
        let previous = tracking.mode
        tracking.selectFromControl(mode, heading: heading, animated: !reduceMotion)
        // Panning, automatic fixes and restoring a session are not user requests for a mode change.
        if previous != mode { feedback.info(mode.hikingButton.title, source: "recording.tracking") }
    }

    private func tool(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 19, weight: .medium))
                .frame(width: 44, height: 44).glassEffect(.regular.interactive(), in: .circle)
        }.accessibilityLabel(title)
    }
}

private final class HikingPositionView: MKAnnotationView {
    private let beam = CAGradientLayer()
    private var targetAngle: CGFloat?

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        bounds.size = CGSize(width: 18, height: 18)
        clipsToBounds = false
        displayPriority = .required
        collisionMode = .none
        isEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = L10n.ui("当前位置")

        beam.bounds = CGRect(x: 0, y: 0, width: 32, height: 44)
        beam.anchorPoint = CGPoint(x: 0.5, y: 1)
        beam.position = CGPoint(x: 9, y: 9)
        let tint = UIColor(red: 0, green: 0.74, blue: 0.91, alpha: 1)
        beam.colors = [tint.withAlphaComponent(0).cgColor, tint.withAlphaComponent(0.9).cgColor]
        let wedge = UIBezierPath()
        wedge.move(to: CGPoint(x: 16, y: 44))
        wedge.addLine(to: .zero)
        wedge.addLine(to: CGPoint(x: 32, y: 0))
        wedge.close()
        let mask = CAShapeLayer()
        mask.path = wedge.cgPath
        beam.mask = mask
        layer.addSublayer(beam)

        let dot = CALayer()
        dot.frame = bounds
        dot.cornerRadius = 9
        dot.borderWidth = 2
        dot.borderColor = UIColor.white.cgColor
        dot.backgroundColor = UIColor.systemBlue.cgColor
        layer.addSublayer(dot)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic annotation only") }

    func orient(_ bearing: Double?, camera: Double, mode: MKUserTrackingMode, animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        beam.isHidden = bearing == nil
        guard mode == .follow, let bearing else {
            // In heading follow MapKit rotates the map under a fixed beam.
            targetAngle = nil
            beam.removeAnimation(forKey: "beamRotation")
            beam.setAffineTransform(.identity)
            return
        }

        let angle = CGFloat(bearing - camera) * .pi / 180
        // Ignore repeated map callbacks and compass noise, including across north.
        if let targetAngle,
           abs((angle - targetAngle).remainder(dividingBy: 2 * .pi)) < 1.5 * .pi / 180 {
            return
        }
        let current = (beam.presentation() ?? beam).affineTransform()
        let start = atan2(current.b, current.a)
        let shouldAnimate = animated && targetAngle != nil
        targetAngle = angle
        beam.setAffineTransform(CGAffineTransform(rotationAngle: angle))
        guard shouldAnimate else {
            beam.removeAnimation(forKey: "beamRotation")
            return
        }
        // Retarget from the visible angle along the shortest arc.
        let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
        rotation.fromValue = start
        rotation.toValue = start + (angle - start).remainder(dividingBy: 2 * .pi)
        rotation.duration = 0.12
        rotation.timingFunction = CAMediaTimingFunction(name: .linear)
        beam.add(rotation, forKey: "beamRotation")
    }
}

nonisolated final class HikingWaypointHighlight: MKPointAnnotation {
    // Only a new, unsaved waypoint uses the generic green location flag.
    let savedPoint: HikingWaypoint?

    @MainActor init(savedPoint: HikingWaypoint?) {
        self.savedPoint = savedPoint
        super.init()
    }
}

private struct TrailMapView: HikingMapContent {
    var mapMode: HikingMapActivity { .recording }
    let makeCanvas: () -> TrailMapCanvas
    let deferUpdates: Bool
    let paused: Bool
    let isRecordingActivity: Bool
    let toolbarHeight: CGFloat
    let compassOnRight: Bool
    let previewingRecovery: Bool
    let location: CLLocation?
    let segments: [[CLLocationCoordinate2D]]
    let reference: [[CLLocationCoordinate2D]]
    let referenceID: String?
    let tiles: HikingRasterTiles?
    let style: TrailMapStyle
    let showPlaces: Bool
    let showTrack: Bool
    let tracking: HikingMapTracking
    let authorization: CLAuthorizationStatus
    let reduceMotion: Bool
    let searchTarget: HikingMapSearchTarget?
    let bottomInset: CGFloat

    let waypoints: [HikingWaypoint]
    let onWaypointSelect: ((HikingWaypoint) -> Void)?
    let onWaypointCluster: (([HikingWaypoint]) -> Void)?
    let waypointClusterPresented: Bool?
    var highlightedWaypointID: String? = nil
    var draftWaypoint: HikingWaypoint? = nil
    let heading: CLLocationDirection?
    let boundaryPlace: HikingDestination?
    let boundaryAPI: DestinationAPI?
    let focusTarget: HikingMapSearchTarget?
    let onDiscoveryCenter: ((CLLocationCoordinate2D?) -> Void)?
    let nearbyTeams: [NearbyTeam]
    let onNearby: (([NearbyTeam]) -> Void)?
    let livePeople: [LivePerson]
    let inspector: LiveHikeInspector?
    let onLive: (([LivePerson]) -> Void)?
    let overviewID: Int
    let nextMarker: HikingReferenceMarker?
    let previewID: UUID?
    let offRoutePoint: CLLocationCoordinate2D?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func createMap() -> TrailMapCanvas { makeCanvas() }

    func configure(_ map: TrailMapCanvas, coordinator: Coordinator) {
        coordinator.tracking = tracking
        if let tiles, let offline = try? HikingRasterOverlay(tiles: tiles) {
            coordinator.useWGS84 = true
            map.addOverlay(offline, level: .aboveRoads)
        }
        let compass = MKCompassButton(mapView: map)
        compass.compassVisibility = .adaptive
        compass.translatesAutoresizingMaskIntoConstraints = false
        compass.accessibilityIdentifier = "recording.compass"
        map.addSubview(compass)
        let state = coordinator
        state.compassTop = compass.topAnchor.constraint(equalTo: map.safeAreaLayoutGuide.topAnchor)
        state.compassLeading = compass.leadingAnchor.constraint(equalTo: map.safeAreaLayoutGuide.leadingAnchor, constant: 18)
        state.compassTrailing = compass.trailingAnchor.constraint(equalTo: map.safeAreaLayoutGuide.trailingAnchor, constant: -18)
        state.positionCompass(top: toolbarHeight, onRight: compassOnRight)
        state.compassTop?.isActive = true
    }

    func render(_ map: TrailMapCanvas, coordinator: Coordinator) {
        // Keep the last frame's margins, overlays and annotations stable through
        // chat navigation. The recorder keeps collecting fixes independently.
        guard !deferUpdates else { return }
        let state = coordinator
        state.positionCompass(top: toolbarHeight, onRight: compassOnRight)
        map.afterLayout = { [weak state] view in
            state?.fitReferenceIfVisible(on: view, bottomInset: bottomInset, animated: false)
        }
        state.bottomInset = bottomInset
        if state.style != style || state.showsPlaces != showPlaces || state.recordingStyle != isRecordingActivity {
            style.apply(to: map, muted: isRecordingActivity, showPlaces: showPlaces)
            state.recordingStyle = isRecordingActivity
            state.style = style
            state.showsPlaces = showPlaces
        }

        tracking.configure(map, authorization: authorization, animated: !reduceMotion,
                           paused: paused && isRecordingActivity, preview: previewingRecovery)
        state.fix = location
        state.heading = heading
        state.onDiscoveryCenter = onDiscoveryCenter
        state.reportDiscoveryCenter(map)
        state.updateBoundary(boundaryPlace, api: boundaryAPI, on: map)
        state.community.updateTeams(nearbyTeams, on: map, offline: state.useWGS84, select: onNearby)
        state.inspector = inspector
        state.community.updatePeople(livePeople, on: map, now: Date(), offline: state.useWGS84,
                                     inspector: inspector, select: onLive)
        state.showMarker(nextMarker, on: map)
        state.waypointLayer.onSelect = onWaypointSelect
        state.waypointLayer.onCluster = onWaypointCluster
        if state.waypointClusterPresented == true, waypointClusterPresented != true {
            state.waypointLayer.clearGroupSelection(on: map)
        }
        state.waypointClusterPresented = waypointClusterPresented
        // Keep the selected item out of clustering while its enlarged pin is visible.
        let visiblePoints = highlightedWaypointID.map { id in waypoints.filter { $0.id != id } } ?? waypoints
        state.waypointLayer.draw(visiblePoints, on: map, useWGS84: state.useWGS84)
        state.updatePosition(on: map, animated: !reduceMotion)
        state.drawTracks(showTrack ? segments : [], on: map)
        state.updateGuide(self, on: map)
        if previewingRecovery { state.previewRecoveredTrack(segments) }
        // MapKit applies layoutMargins in addition to visibleMapRect padding.
        // Reserve the dock through exactly one of them, never both.
        let framing = state.framing
        let top = isRecordingActivity ? max(12, toolbarHeight) : 12
        let margin = min(max(0, bottomInset), max(0, map.bounds.height - top - 130))
        let margins = framing ? UIEdgeInsets.zero : UIEdgeInsets(top: top, left: 10, bottom: margin, right: 10)
        let sheetGrew = margins.bottom > map.layoutMargins.bottom + 1
        if map.layoutMargins != margins { map.layoutMargins = margins }
        state.fitReferenceIfVisible(on: map, bottomInset: bottomInset, animated: !reduceMotion)
        state.showSearchTarget(searchTarget, on: map, animated: !reduceMotion)
        state.focusMember(focusTarget, on: map, animated: !reduceMotion)
        state.highlight(draftWaypoint ?? highlightedWaypointID.flatMap { id in waypoints.first { $0.id == id } },
                        draft: draftWaypoint != nil, on: map, animated: !reduceMotion, sheetGrew: sheetGrew)
    }

    static func releaseMap(_ map: TrailMapCanvas, coordinator: Coordinator) {
        coordinator.boundaries.clear(map)
        coordinator.community.avatars.detach(from: map)
        coordinator.inspector?.detach(from: map)
        coordinator.cancelFit()
        coordinator.resumeFollow?.cancel()
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var useWGS84 = false
        let boundaries = HikingBoundaryOverlay()
        private var boundary: (place: HikingDestination, api: DestinationAPI)?

        func updateBoundary(_ place: HikingDestination?, api: DestinationAPI?, on map: MKMapView) {
            // Offline tiles take WGS84, while destination polygons use Apple's display projection.
            guard !useWGS84, let place, let api else {
                if boundary != nil { boundaries.clear(map); boundary = nil }
                return
            }
            boundary = (place, api)
            boundaries.update(map, places: [place], api: api)
        }

        private func display(_ point: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
            useWGS84 ? point : HikingCoordinates.mapPoint(point)
        }

        var recordingStyle = false
        var style: TrailMapStyle?
        var showsPlaces: Bool?
        weak var tracking: HikingMapTracking?
        var compassTop: NSLayoutConstraint?
        var compassLeading: NSLayoutConstraint?
        var compassTrailing: NSLayoutConstraint?

        func positionCompass(top: CGFloat, onRight: Bool) {
            compassTop?.constant = top
            let inactive = onRight ? compassLeading : compassTrailing
            let active = onRight ? compassTrailing : compassLeading
            inactive?.isActive = false
            active?.isActive = true
        }

        var fix: CLLocation?
        var heading: CLLocationDirection?
        private var accuracyCircle: MKCircle?
        private var searchID: UUID?
        private var searchPin: MKPointAnnotation?
        let waypointLayer = HikingMapWaypoints()
        var waypointClusterPresented: Bool?
        weak var inspector: LiveHikeInspector?
        let community = MapCommunityLayer(avatars: LiveAvatarLayer { await AvatarImages.load($0.author.avatarUrl) })
        private var markerPin: MKPointAnnotation?
        private var activeWaypoint: String?
        private var highlightPin: MKPointAnnotation?
        private var priorTracking: MKUserTrackingMode = .none

        func highlight(_ point: HikingWaypoint?, draft: Bool, on map: MKMapView, animated: Bool, sheetGrew: Bool = false) {
            // The measured sheet can grow after the pin was first selected.
            guard activeWaypoint != point?.id else {
                if sheetGrew, let highlightPin {
                    reveal(highlightPin, draft: draft, on: map, animated: animated)
                }
                return
            }
            if let highlightPin { map.removeAnnotation(highlightPin) }
            highlightPin = nil
            if activeWaypoint == nil { priorTracking = map.userTrackingMode }
            activeWaypoint = point?.id
            guard let point else {
                if priorTracking != .none { tracking?.select(priorTracking, animated: animated) }
                return
            }
            resumeFollow?.cancel()
            cancelFit()
            tracking?.cancelHeadingTransition()
            map.setUserTrackingMode(.none, animated: false)
            let pin = HikingWaypointHighlight(savedPoint: draft ? nil : point)
            pin.coordinate = display(point.coordinate)
            highlightPin = pin
            map.addAnnotation(pin)
            reveal(pin, draft: draft, on: map, animated: animated)
            if !draft { map.selectAnnotation(pin, animated: animated) }
        }

        private func reveal(_ pin: MKPointAnnotation, draft: Bool, on map: MKMapView, animated: Bool) {
            // Keep the zoom level and only pan when the sheet would hide the pin.
            let visible = map.bounds.inset(by: map.layoutMargins)
                .inset(by: UIEdgeInsets(top: draft ? 38 : 90, left: 44, bottom: 38, right: 44))
            if !visible.contains(map.convert(pin.coordinate, toPointTo: map)) {
                map.setCenter(pin.coordinate, animated: animated)
            }
        }

        func showMarker(_ marker: HikingReferenceMarker?, on map: MKMapView) {
            guard let marker, CLLocationCoordinate2DIsValid(marker.coordinate) else {
                if let markerPin { map.removeAnnotation(markerPin); self.markerPin = nil }
                return
            }
            let target = display(marker.coordinate)
            if let markerPin {
                if markerPin.title == marker.name && markerPin.coordinate.latitude == target.latitude &&
                    markerPin.coordinate.longitude == target.longitude { return }
                map.removeAnnotation(markerPin)
            }
            let next = MKPointAnnotation()
            next.coordinate = target
            next.title = marker.name
            markerPin = next
            map.addAnnotation(next)
        }

        func mapView(_ mapView: MKMapView, didChange mode: MKUserTrackingMode, animated: Bool) {
            if mode != .none { cancelFit() }
            // MapKit may call back inside updateUIView. Read the latest mode after the update.
            DispatchQueue.main.async { [weak self, weak mapView] in
                guard let self, let mapView else { return }
                tracking?.synchronize(mapView)
                updatePosition(on: mapView, animated: false)
            }
        }

        func mapView(_ mapView: MKMapView, didUpdate userLocation: MKUserLocation) {
            tracking?.locationReady(on: mapView)
            updatePosition(on: mapView, animated: false)
        }

        var onDiscoveryCenter: ((CLLocationCoordinate2D?) -> Void)?

        func reportDiscoveryCenter(_ map: MKMapView) {
            onDiscoveryCenter?(MapCommunityLayer.discoveryCenter(map, offline: useWGS84))
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            tracking?.finishHeadingTransition(on: mapView)
            for case let pin as RouteDirectionPin in guidePins {
                mapView.view(for: pin)?.transform = pin.rotation(on: mapView)
            }
            reportDiscoveryCenter(mapView)
            if let boundary {
                boundaries.update(mapView, places: [boundary.place], api: boundary.api)
                boundaries.refreshStyle(mapView)
            }
            updateWaypointLayout(on: mapView)
        }

        // MapKit can reuse a stationary fix with an older timestamp. Identical
        // coordinates still describe the same point for display projection.
        private func matchesNativeFix(_ fix: CLLocation, _ native: CLLocation) -> Bool {
            abs(fix.timestamp.timeIntervalSince(native.timestamp)) < 5 ||
                fix.distance(from: native) < 1
        }

        private func updateWaypointLayout(on map: MKMapView) {
            var user: CLLocationCoordinate2D?
            if map.showsUserLocation, let native = map.userLocation.location {
                user = map.userLocation.coordinate
                if let fix, matchesNativeFix(fix, native) {
                    user = HikingMapTracking.markerCoordinate(raw: fix.coordinate, native: map.userLocation.coordinate,
                                                             offline: useWGS84)
                }
            }
            waypointLayer.separateFromLocation(user, on: map)
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            orientPointer(on: mapView, animated: false)
        }

        func updatePosition(on map: MKMapView, animated: Bool) {
            orientPointer(on: map, animated: animated)
            updateWaypointLayout(on: map)
            guard map.showsUserLocation, let fix, fix.horizontalAccuracy >= 0 else {
                if let accuracyCircle { map.removeOverlay(accuracyCircle) }
                accuracyCircle = nil
                return
            }
            let coordinate = display(fix.coordinate)
            if let accuracyCircle {
                if accuracyCircle.coordinate.latitude == coordinate.latitude,
                   accuracyCircle.coordinate.longitude == coordinate.longitude,
                   accuracyCircle.radius == fix.horizontalAccuracy { return }
                map.removeOverlay(accuracyCircle)
            }
            let circle = MKCircle(center: coordinate, radius: fix.horizontalAccuracy)
            accuracyCircle = circle
            map.addOverlay(circle, level: .aboveRoads)
        }

        private func orientPointer(on map: MKMapView, animated: Bool) {
            guard let view = map.view(for: map.userLocation) as? HikingPositionView else { return }
            configure(view, on: map, animated: animated)
        }

        private func configure(_ view: HikingPositionView, on map: MKMapView, animated: Bool) {
            let bearing = (fix ?? map.userLocation.location).flatMap {
                map.userTrackingMode.hikingBearing(compass: heading, fix: $0)
            }
            view.orient(bearing, camera: map.camera.heading, mode: map.userTrackingMode, animated: animated)
            // MapKit owns its location and camera. Correct only the glyph when the layer
            // uses a different datum. Never feed this display coordinate back to the recorder.
            var offset = CGPoint.zero
            if let fix, let native = map.userLocation.location,
               matchesNativeFix(fix, native) {
                let origin = map.userLocation.coordinate
                let target = HikingMapTracking.markerCoordinate(raw: fix.coordinate, native: origin, offline: useWGS84)
                if target.latitude != origin.latitude || target.longitude != origin.longitude {
                    let a = map.convert(origin, toPointTo: map)
                    let b = map.convert(target, toPointTo: map)
                    if a.x.isFinite && a.y.isFinite && b.x.isFinite && b.y.isFinite {
                        offset = CGPoint(x: b.x - a.x, y: b.y - a.y)
                    }
                }
            }
            if view.centerOffset != offset { view.centerOffset = offset }
        }

        private var memberFocusID: UUID?
        func focusMember(_ target: HikingMapSearchTarget?, on map: MKMapView, animated: Bool) {
            guard let target, memberFocusID != target.id else { return }
            memberFocusID = target.id
            cancelFit()
            tracking?.cancelHeadingTransition()
            map.setUserTrackingMode(.none, animated: false)
            map.setRegion(.init(center: display(target.coordinate), latitudinalMeters: 450, longitudinalMeters: 450), animated: animated)
        }

        func showSearchTarget(_ target: HikingMapSearchTarget?, on map: MKMapView, animated: Bool) {
            guard searchID != target?.id else { return }
            searchID = target?.id
            if let searchPin { map.removeAnnotation(searchPin); self.searchPin = nil }
            guard let target else { return }
            cancelFit()
            tracking?.cancelHeadingTransition()
            map.setUserTrackingMode(.none, animated: false)
            let pin = MKPointAnnotation()
            pin.title = target.name
            pin.coordinate = useWGS84 ? HikingCoordinates.fromMap(target.coordinate) : target.coordinate
            searchPin = pin
            map.addAnnotation(pin)
            map.setRegion(.init(center: pin.coordinate, latitudinalMeters: 850, longitudinalMeters: 850), animated: animated)
            map.selectAnnotation(pin, animated: false)
        }

        // Completed chunks are immutable. Only the growing tail needs a new renderer.
        private struct Chunk: Hashable { let segment: Int; let start: Int }
        private var lines: [Chunk: [MKPolyline]] = [:]
        private var trackInputs: [Chunk: ArraySlice<CLLocationCoordinate2D>] = [:]
        private var projectedGuide = HikingProjectedLines()
        private var guideID: String?
        private var guides: [MKPolyline] = []
        private var casings: [MKPolyline] = []
        private var extent: MKMapRect?
        private var overviewID: Int?
        private var wasPreviewing = false
        private var savedCamera: MKMapCamera?
        private var savedTracking = MKUserTrackingMode.none
        private var savedReference: String?
        private weak var guideStart: MKPointAnnotation?
        private var guidePins: [MKPointAnnotation] = []
        private var pendingReferenceRect: MKMapRect?
        private var settledFit: Task<Void, Never>?
        var resumeFollow: Task<Void, Never>?
        var bottomInset: CGFloat = 0
        private(set) var framing = false

        func cancelFit() {
            pendingReferenceRect = nil
            settledFit?.cancel()
            settledFit = nil
            framing = false
        }

        func drawTracks(_ segments: [[CLLocationCoordinate2D]], on map: MKMapView) {
            var keep = Set<Chunk>()
            for (segmentIndex, segment) in segments.enumerated() where segment.count > 1 {
                for start in stride(from: 0, to: segment.count - 1, by: 128) {
                    let key = Chunk(segment: segmentIndex, start: start)
                    keep.insert(key)
                    let end = min(start + 128, segment.count - 1)
                    let input = segment[start...end]
                    if let previous = trackInputs[key], previous.elementsEqual(input, by: {
                        $0.latitude == $1.latitude && $0.longitude == $1.longitude
                    }) { continue }
                    if let old = lines[key] { map.removeOverlays(old) }
                    let copy = Array(input)
                    trackInputs[key] = copy[...]
                    let parts = useWGS84 ? [copy] : HikingCoordinates.project([copy])
                    let overlays = parts.filter { $0.count > 1 }.map {
                        MKPolyline(coordinates: $0, count: $0.count)
                    }
                    lines[key] = overlays
                    map.addOverlays(overlays, level: .aboveRoads)
                }
            }
            for key in Set(lines.keys).subtracting(keep) {
                trackInputs.removeValue(forKey: key)
                if let old = lines.removeValue(forKey: key) { map.removeOverlays(old) }
            }
        }
        private static let arrowImage: UIImage = {
            let size = CGSize(width: 13, height: 13)
            return UIGraphicsImageRenderer(size: size).image { _ in
                UIColor.routeForest.setFill()
                UIBezierPath(ovalIn: CGRect(origin: .zero, size: size)).fill()
                UIColor.white.setStroke()
                let arrow = UIBezierPath()
                arrow.move(to: CGPoint(x: 5, y: 3))
                arrow.addLine(to: CGPoint(x: 8.5, y: 6.5))
                arrow.addLine(to: CGPoint(x: 5, y: 10))
                arrow.lineWidth = 2.2
                arrow.lineCapStyle = .round
                arrow.lineJoinStyle = .round
                arrow.stroke()
            }
        }()

        private var deviationLine: MKPolyline?
        private var deviationFix: Date?
        private func updateDeviation(_ target: CLLocationCoordinate2D?, on map: MKMapView) {
            guard target == nil || deviationFix != fix?.timestamp || deviationLine == nil else { return }
            if let deviationLine { map.removeOverlay(deviationLine) }
            deviationLine = nil
            guard let target, let fix else { return }
            deviationFix = fix.timestamp
            let line = MKPolyline(coordinates: [display(fix.coordinate), display(target)], count: 2)
            deviationLine = line
            map.addOverlay(line, level: .aboveRoads)
        }

        func updateGuide(_ input: TrailMapView, on map: MKMapView) {
            let preview = input.previewID != nil
            let key = input.previewID?.uuidString ?? input.referenceID
            let changed = guideID != key
            let requested = overviewID != nil && overviewID != input.overviewID
            overviewID = input.overviewID
            if requested || preview { resumeFollow?.cancel() }
            if preview && !wasPreviewing {
                savedCamera = map.camera.copy() as? MKMapCamera
                savedTracking = map.userTrackingMode
                savedReference = input.referenceID
            }
            defer { wasPreviewing = preview }
            drawReference(input.reference, id: key, on: map)
            updateDeviation(input.offRoutePoint, on: map)
            if requested || (changed && (preview || !input.isRecordingActivity)) {
                guard var bounds = extent else { return }
                if requested, let fix, CLLocationCoordinate2DIsValid(fix.coordinate) {
                    let point = MKMapPoint(display(fix.coordinate))
                    bounds = bounds.union(MKMapRect(x: point.x, y: point.y, width: 1, height: 1))
                }
                tracking?.select(.none, animated: false)
                pendingReferenceRect = bounds
                framing = true
            } else if !preview && wasPreviewing {
                let cancelled = input.referenceID == savedReference
                if cancelled, let savedCamera { map.setCamera(savedCamera, animated: !input.reduceMotion) }
                let mode = cancelled ? savedTracking : .follow
                if mode != .none {
                    // Changing layout margins while dismissing the sheet cancels
                    // MapKit's animated follow. Restore only after the dock settles.
                    resumeFollow = Task { @MainActor [weak self, weak map] in
                        do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                        guard let self, let map, !framing, !wasPreviewing,
                              map.delegate != nil, map.userTrackingMode == .none else { return }
                        tracking?.select(mode, animated: false)
                    }
                }
                savedCamera = nil
                savedReference = nil
            }
        }

        func drawReference(_ segments: [[CLLocationCoordinate2D]], id: String?, on map: MKMapView) {
            // Saved records are immutable. Live GPS updates must leave the preview camera alone.
            let updated = projectedGuide.update(segments, useWGS84: useWGS84)
            guard id != guideID || updated else { return }
            guideID = id
            map.removeOverlays(guides + casings)
            casings.removeAll()
            extent = nil
            map.removeAnnotations(guidePins)
            guides.removeAll()
            guidePins.removeAll()
            cancelFit()
            guard id != nil else { return }

            var extent = MKMapRect.null
            for segment in projectedGuide.lines {
                if segment.count > 1 {
                    let line = MKPolyline(coordinates: segment, count: segment.count)
                    guides.append(line)
                    casings.append(MKPolyline(coordinates: segment, count: segment.count))
                    extent = extent.union(line.boundingMapRect)
                } else if let only = segment.first {
                    let pin = MKPointAnnotation()
                    pin.title = L10n.ui("参考轨迹点")
                    pin.coordinate = only
                    guidePins.append(pin)
                    let p = MKMapPoint(only)
                    extent = extent.union(MKMapRect(x: p.x, y: p.y, width: 1, height: 1))
                }
            }
            let paths = projectedGuide.lines.filter { $0.count > 1 }
            if let start = paths.first?.first, let end = paths.last?.last {
                func addPin(_ point: CLLocationCoordinate2D, _ name: String, isStart: Bool = false) {
                    let pin = MKPointAnnotation()
                    pin.coordinate = point
                    pin.title = L10n.ui(name)
                    if isStart { guideStart = pin }
                    guidePins.append(pin)
                }
                if HikingReferencePath.shape(paths) == .loop {
                    addPin(start, "起终点")
                } else {
                    addPin(start, "起点", isStart: true)
                    addPin(end, "终点")
                }
                if let path = paths.max(by: { $0.count < $1.count }) {
                    guidePins += RouteDirectionPin.arrows(along: path)
                }
            }
            // Keep recorded tracks above the reference.
            if let firstTrack = map.overlays.first(where: { $0 is MKPolyline }) {
                for line in casings + guides { map.insertOverlay(line, below: firstTrack) }
            } else {
                map.addOverlays(casings + guides, level: .aboveRoads)
            }
            map.addAnnotations(guidePins)
            if !extent.isNull {
                let pad = MKMapPointsPerMeterAtLatitude(extent.origin.coordinate.latitude) * 25
                self.extent = extent.insetBy(dx: -pad, dy: -pad)
            }
        }

        private var didPreviewRecovery = false

        func previewRecoveredTrack(_ segments: [[CLLocationCoordinate2D]]) {
            guard !didPreviewRecovery else { return }
            didPreviewRecovery = true
            var extent = MKMapRect.null
            for line in lines.values.joined() { extent = extent.union(line.boundingMapRect) }
            for segment in segments where segment.count == 1 {
                let point = MKMapPoint(display(segment[0]))
                extent = extent.union(MKMapRect(x: point.x, y: point.y, width: 1, height: 1))
            }
            if !extent.isNull {
                let pad = MKMapPointsPerMeterAtLatitude(extent.origin.coordinate.latitude) * 50
                pendingReferenceRect = extent.insetBy(dx: -pad, dy: -pad)
                framing = true
            }
        }

        func fitReferenceIfVisible(on map: MKMapView, bottomInset: CGFloat, animated: Bool) {
            guard let rect = pendingReferenceRect, map.bounds.width > 0,
                  map.bounds.height - bottomInset > 160 else { return }
            pendingReferenceRect = nil
            applyFit(rect, on: map, animated: animated)
            settledFit?.cancel()
            // A half sheet dismisses before SwiftUI reports the final dock height.
            // Use the latest layout once the transition has settled.
            settledFit = Task { @MainActor [weak self, weak map] in
                do { try await Task.sleep(for: .milliseconds(480)) } catch { return }
                guard let self, let map, map.userTrackingMode == .none, framing,
                      map.delegate != nil, !map.isHidden else { return }
                applyFit(rect, on: map, animated: false)
            }
        }

        private func applyFit(_ rect: MKMapRect, on map: MKMapView, animated: Bool) {
            let safe = map.window?.safeAreaInsets ?? map.safeAreaInsets
            let top = safe.top + max(54, compassTop?.constant ?? 0) + 28
            let bottom = min(bottomInset + safe.bottom + 38, map.bounds.height - top - 72)
            let right = min(78, map.bounds.width * 0.21)
            map.setVisibleMapRect(rect, edgePadding: .init(top: top, left: 50, bottom: max(bottom, 0), right: right),
                                  animated: animated)
        }

        func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
            if mapView.subviews.contains(where: { view in
                view.gestureRecognizers?.contains { $0.state == .began || $0.state == .changed } == true
            }) {
                tracking?.cancelHeadingTransition()
                inspector?.panned()
                settledFit?.cancel()
                resumeFollow?.cancel()
            }
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            // The enlarged photo is selected programmatically after opening the sheet.
            // Only the original waypoint should trigger presentation.
            if let pin = view.annotation as? HikingWaypointAnnotation, pin.waypoint.photoURL != nil {
                mapView.deselectAnnotation(pin, animated: false)
                waypointLayer.open(pin)
                return
            }
            if let pin = view.annotation as? LiveHikePin {
                mapView.deselectAnnotation(pin, animated: false)
                inspector?.selected = pin.markerID
                return
            }
            if let annotation = view.annotation, community.select(annotation, on: mapView) { return }
            waypointLayer.selectCluster(view.annotation, on: mapView, keepSelected: waypointClusterPresented != nil)
        }

        func mapView(_ mapView: MKMapView, annotationView view: MKAnnotationView,
                     calloutAccessoryControlTapped control: UIControl) {
            waypointLayer.open(view.annotation)
        }

        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let pin = annotation as? LiveHikePin { return LiveHikeInspector.view(pin, on: map) }
            if let pin = annotation as? HikingWaypointHighlight {
                if let point = pin.savedPoint, let url = point.photoURL {
                    let photo = WaypointPhotoPin(annotation: pin, reuseIdentifier: nil)
                    photo.load(url, count: point.photoURLs.count)
                    photo.displayPriority = .required
                    photo.zPriority = .max
                    photo.accessibilityLabel = point.title
                    return photo
                }
                let marker = map.dequeueReusableAnnotationView(withIdentifier: "waypoint-highlight") as? MKMarkerAnnotationView
                    ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: "waypoint-highlight")
                marker.annotation = annotation
                marker.markerTintColor = pin.savedPoint.map { HikingWaypointAnnotation.tint(for: $0.symbol) } ?? UIColor(Color.outingGreen)
                marker.glyphImage = UIImage(systemName: pin.savedPoint?.symbol ?? "flag.fill")
                marker.accessibilityLabel = pin.savedPoint?.title
                marker.canShowCallout = false
                marker.titleVisibility = .hidden
                marker.zPriority = .max
                marker.displayPriority = .required
                return marker
            }
            if annotation is MKUserLocation {
                let view = (map.dequeueReusableAnnotationView(withIdentifier: "session-location") as? HikingPositionView)
                    ?? HikingPositionView(annotation: annotation, reuseIdentifier: "session-location")
                view.annotation = annotation
                configure(view, on: map, animated: false)
                return view
            }
            if let view = community.view(for: annotation, on: map) { return view }
            if let view = waypointLayer.view(for: annotation, on: map) {
                if view is WaypointPhotoPin {
                    view.canShowCallout = false
                    view.rightCalloutAccessoryView = nil
                }
                return view
            }
            if let markerPin, markerPin === annotation {
                let view = (map.dequeueReusableAnnotationView(withIdentifier: "next-marker") as? MKMarkerAnnotationView)
                    ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: "next-marker")
                view.annotation = markerPin
                view.glyphImage = UIImage(systemName: "flag.fill")
                view.markerTintColor = .systemOrange
                view.titleVisibility = .visible
                view.displayPriority = .defaultHigh
                view.accessibilityLabel = markerPin.title
                return view
            }
            if let pin = annotation as? RouteDirectionPin {
                let view = map.dequeueReusableAnnotationView(withIdentifier: "route-direction")
                    ?? MKAnnotationView(annotation: pin, reuseIdentifier: "route-direction")
                view.annotation = pin
                view.image = Self.arrowImage
                view.transform = pin.rotation(on: map)
                view.displayPriority = .defaultLow
                view.isEnabled = false
                return view
            }
            if guidePins.contains(where: { $0 === annotation }) {
                let marker = (map.dequeueReusableAnnotationView(withIdentifier: "guide-point") as? MKMarkerAnnotationView)
                    ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: "guide-point")
                marker.annotation = annotation
                marker.markerTintColor = .routeForest
                marker.glyphImage = UIImage(systemName: annotation === guideStart ? "play.fill" : "flag.checkered")
                marker.titleVisibility = .hidden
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
            return nil
        }
        func mapView(_ map: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let renderer = inspector?.renderer(overlay) { return renderer }
            if let raster = overlay as? MKTileOverlay { return MKTileOverlayRenderer(tileOverlay: raster) }
            if let circle = overlay as? MKCircle {
                let renderer = MKCircleRenderer(circle: circle)
                renderer.fillColor = UIColor.systemBlue.withAlphaComponent(0.10)
                renderer.strokeColor = UIColor.systemBlue.withAlphaComponent(0.25)
                renderer.lineWidth = 1
                return renderer
            }
            guard let line = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let isGuide = guides.contains { $0 === line }
            if line === deviationLine {
                let renderer = MKPolylineRenderer(trail: line, color: .systemOrange, width: 3)
                renderer.lineDashPattern = [5, 5]
                return renderer
            }
            if casings.contains(where: { $0 === line }) {
                return MKPolylineRenderer(trail: line, color: .white, width: 8)
            }
            return MKPolylineRenderer(trail: line, color: isGuide ? .routeForest : .systemOrange, width: isGuide ? 6 : 4)
        }

    }
}

#if DEBUG
private struct DebugMapImportButton: View {
    @Binding var picking: Bool

    var body: some View {
        let busy = HikingDebugImport.shared.busy
        Button { picking = true } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    icon(busy)
                    Text(busy ? L10n.ui("导入中") : L10n.ui("导入")).font(.subheadline.weight(.medium))
                }.fixedSize().padding(.horizontal, 12)
                icon(busy).frame(width: 44)
            }
            .frame(height: 44)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .disabled(busy)
        .accessibilityLabel(busy ? L10n.ui("正在导入测试行程") : L10n.ui("导入测试行程"))
        .accessibilityHint(L10n.ui("用文件替换本次记录的轨迹和标记"))
        .accessibilityIdentifier("recording.debugImport")
    }

    @ViewBuilder private func icon(_ busy: Bool) -> some View {
        if busy { ProgressView() } else { Image(systemName: "square.and.arrow.down") }
    }
}
#endif

private extension UIColor {
    static let routeForest = UIColor(red: 0.01, green: 0.39, blue: 0.23, alpha: 1)
}

nonisolated private final class RouteDirectionPin: MKPointAnnotation {
    var angle: Double = 0

    @MainActor func rotation(on map: MKMapView) -> CGAffineTransform {
        CGAffineTransform(rotationAngle: angle - map.camera.heading * .pi / 180)
    }

    static func arrows(along path: [CLLocationCoordinate2D]) -> [RouteDirectionPin] {
        let points = path.map { MKMapPoint($0) }
        let edges = zip(points, points.dropFirst())
        let total = edges.reduce(0.0) { $0 + $1.0.distance(to: $1.1) }
        guard total > 0, total.isFinite else { return [] }
        let step = total / 7
        var next = step
        var offset = 0.0
        var pins = [RouteDirectionPin]()
        for (a, b) in edges {
            let meters = a.distance(to: b)
            defer { offset += meters }
            guard abs(b.x - a.x) < MKMapSize.world.width / 2 else { return [] }
            guard meters > 0 else { continue }
            while next <= offset + meters && next < total - step / 2 {
                let t = (next - offset) / meters
                let pin = RouteDirectionPin()
                pin.coordinate = MKMapPoint(x: a.x + t * (b.x - a.x), y: a.y + t * (b.y - a.y)).coordinate
                pin.angle = atan2(b.y - a.y, b.x - a.x)
                pins.append(pin)
                next += step
            }
        }
        return pins
    }
}
