import SwiftUI
import CoreLocation
import MapKit

private enum RecordingSheet: String, Identifiable {
    case activity, gps, history, routes, referenceDetail, conditions
    var id: Self { self }
}

private struct HikingMiniDetent: CustomPresentationDetent {
    static func height(in context: Context) -> CGFloat? {
        max(context.dynamicTypeSize.isAccessibilitySize ? 104 : 72, context.maxDetentValue * 0.12)
    }
}

enum HikingDrawer {
    static let mini = PresentationDetent.custom(HikingMiniDetent.self)
    static let standard = PresentationDetent.fraction(0.30)

    static func preferred(for phase: TrailPhase) -> PresentationDetent {
        switch phase {
        case .ready: standard
        case .recording: mini
        case .paused: .large
        }
    }
}

// SwiftUI onAppear can run before the presenting full-screen cover has its final safe area.
private struct RecordingPresentationReady: UIViewControllerRepresentable {
    let ready: () -> Void

    final class Observer: UIViewController {
        var ready: (() -> Void)?
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            ready?()
        }
    }

    func makeUIViewController(context: Context) -> Observer { Observer() }
    func updateUIViewController(_ controller: Observer, context: Context) { controller.ready = ready }
}

struct HikingRecordingView: View {
    @ObservedObject var session: HikingRecordingSession
    let onClose: () -> Void

    private static let low = HikingDrawer.mini
    private static let middle = HikingDrawer.standard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawerHeight: CGFloat = 0
    @State private var windowBottomInset: CGFloat = 0
    @State private var requestedRecoveryLocation = false
    private var previewingRecovery: Bool {
        session.restoredOnLaunch && session.phase == .paused && !requestedRecoveryLocation
    }
    private let ink = Color(red: 0.087, green: 0.115, blue: 0.078)
    private let lime = Color(red: 0.57, green: 1, blue: 0.43)
    @State private var detent = middle
    @State private var openTeamAfterDrawer = false
    @State private var drawerOpen = false
    @State private var closing = false
    @State private var confirmClosePhoto = false
    @Environment(\.destinationAPI) private var destinationAPI
    private var live: RecordingLiveSession { session.liveInteraction }
    @State private var prepared = false
    @State private var dockHeight: CGFloat = 150
    @State private var previewLines: [[CLLocationCoordinate2D]] = []
    @State private var previewID: UUID?
    @State private var overviewID = 0
    @State private var overviewAfterDismiss = false
    private var inline: Bool { session.phase == .recording && !drawerOpen }
    @Environment(\.hikingActivityCloudSync) private var photoCloud
    private var savedMessage: String {
        let album = savedMarkerID == session.unlocatedPhotoID?.uuidString
        guard album || session.waypoints.last?.photoURL != nil else { return "已保存到活动地图" }
        if let photoCloud, photoCloud.isEnabled, photoCloud.waitingForPhotoNetwork {
            return photoCloud.wifiOnly ? "照片已保存，等待 Wi-Fi" : "照片已保存，等待联网"
        }
        return album ? "已保存到活动相册" : "照片已保存"
    }
    private var savedFeedback: some View {
        let url = savedMarkerID == session.unlocatedPhotoID?.uuidString
            ? session.unlocatedPhotoThumbnail : session.waypoints.last?.photoURL
        return HStack(spacing: 6) {
            if let url {
                HikingWaypointThumbnail(url: url).frame(width: 28, height: 28).clipShape(Circle())
            } else {
                Image(systemName: "checkmark.circle.fill")
            }
            Text(savedMessage)
        }
        .accessibilityElement(children: .combine)
    }
    @State private var savedMarkerID: String?
    @State private var cameraOpen = false
    @State private var waypointGroup: HikingWaypointGroup?
    @State private var showingAllWaypoints = false
    @State private var selectedWaypoint: HikingWaypoint?
    @State private var sheet: RecordingSheet?
    @State private var savedRecord: HikingSavedRecord?
    @State private var returnToRecording = false
    @State private var confirmDiscard = false
    @State private var endAtCheckpoint = true
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scene
    @AppStorage("hiking.recording.screenOn") private var screenOn = false

    private var previewRecord: HikingSavedRecord? {
        guard !session.canResume, let id = session.referenceRecordID else { return nil }
        return session.records.first { $0.id == id }
    }

    var body: some View {
        NavigationStack {
            presentations(recordingMap, drawer: false)
                .toolbar(.hidden, for: .navigationBar)
                .recordingLive(live)
        }
        .environmentObject(session)
        .background {
            RecordingPresentationReady {
                guard !closing, !prepared else { return }
                prepared = true
                detent = HikingDrawer.preferred(for: session.phase)
                drawerOpen = session.phase != .recording
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { windowBottomInset = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { containerHeight = $0 }
        .onAppear {
            updateMapMonitoring()
            updateScreen()
        }
        .sheet(isPresented: $drawerOpen, onDismiss: {
            if closing { onClose() }
            else if openTeamAfterDrawer {
                openTeamAfterDrawer = false
                live.panel = live.activeTeam ? .details : .join
            }
        }) {
            presentations(recordingDrawer, drawer: true)
        }
        .onChange(of: detent) {
            if detent == Self.low && session.phase == .recording { drawerOpen = false }
        }
        .onChange(of: live.presenting) {
            if !live.presenting && session.phase == .paused && !closing { drawerOpen = true }
        }
        .onChange(of: session.waypoints.last?.id) { _, id in savedMarkerID = id }
        .onChange(of: session.unlocatedPhotoID) { _, id in savedMarkerID = id?.uuidString }
        .task(id: savedMarkerID) {
            guard savedMarkerID != nil else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { savedMarkerID = nil }
        }
        .onChange(of: screenOn) { updateScreen() }
        .onChange(of: session.phase) { _, new in
            updateScreen()
            updateMapMonitoring()
            endAtCheckpoint = true
            // Keep the current presenter alive while showing the saved detail.
            if new == .ready && savedRecord != nil { return }
            if new != .recording && !drawerOpen { sheet = nil }
            if !closing { drawerOpen = new != .recording && !live.presenting }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) {
                detent = HikingDrawer.preferred(for: new)
            }
        }
        .onChange(of: scene) {
            updateScreen()
            updateMapMonitoring()
        }
        .onDisappear {
            session.setMapVisible(false)
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private var recordingMap: some View {
        GeometryReader { geo in
            let inset = inline ? (sheet == .routes ? geo.size.height * 0.52 : dockHeight)
                : (drawerHeight > 0 ? drawerHeight : geo.size.height * 0.30)
            HikingMapSurface(isActive: session.canResume, isPaused: session.phase == .paused,
                             bottomInset: inset, previewingRecovery: previewingRecovery, location: session.location, segments: session.segments,
                             reference: previewLines.isEmpty ? session.referenceSegments : previewLines, referenceID: session.mapReferenceID,
                             waypoints: session.waypoints, deviationStatus: session.deviationStatus,
                             editingComment: live.inputOpen || live.composing,
                             onCapture: session.canResume ? { presentWaypoint(.camera) } : nil,
                             onMark: session.canResume ? { presentWaypoint(.conditions) } : nil,
                             onWaypointSelect: { waypoint in
                                 selectedWaypoint = waypoint
                             },
                             onWaypointCluster: { members in
                                 waypointGroup = HikingWaypointGroup(members: members)
                             },
                             liveHeader: inline ? AnyView(RecordingLiveEntry(live: live)) : nil,
                             routeGuidance: inline && previewID == nil ? AnyView(RecordingChannelNotice(live: live, session: session) { overviewID += 1 }) : nil,
                             focusTarget: live.focusedMember,
                             onDiscoveryCenter: { [weak live] in live?.discoveryCenter = $0 },
                             nearbyTeams: inline && live.discoverTeams && !live.inputOpen && previewID == nil ? live.team.nearby : [],
                             onNearby: { if !live.presenting { live.nearbySelection = .init(teams: $0) } },
                             livePeople: live.people, onLive: live.showPeople, overviewID: overviewID,
                             nextMarker: previewID == nil ? session.recordingRouteMarker(at: .now) : nil,
                             previewID: previewID,
                             authorization: session.mapAuthorization, heading: session.heading,
                             onHeadingFollow: session.setHeadingFollow,
                             onRequestLocation: {
                                 requestedRecoveryLocation = true
                                 session.setMapVisible(scene != .background)
                                 session.requestMapLocation()
                             }, onClose: close)
            .overlay(alignment: .bottom) {
                if inline && sheet != .routes {
                    recordingDock
                }
            }
        }
    }

    private var recordingDock: some View {
        VStack(spacing: 10) {
            if live.joined {
                RecordingLiveInput(live: live, hideComments: session.recordingRouteOffCourse(at: .now))
            }
            if !live.composing {
                VStack(spacing: 3) {
                    Capsule().fill(.quaternary).frame(width: 34, height: 4)
                    RecordingRouteRow(session: session, live: live) { sheet = .routes }
                    Divider().padding(.horizontal, 18)
                    compactCard
                }
                .padding(.top, 8).padding(.bottom, 12)
                // The map tools sit beside the feed. Only the card and its bottom padding reserve space.
                .onGeometryChange(for: CGFloat.self) { $0.size.height + 6 } action: { dockHeight = $0 }
                .background(.background, in: RoundedRectangle(cornerRadius: 30))
                .shadow(color: .black.opacity(0.1), radius: 10, y: 3)
                .simultaneousGesture(DragGesture(minimumDistance: 16).onEnded { value in
                    if value.translation.height < -24 { detent = Self.middle; drawerOpen = true }
                })
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 16).padding(.bottom, 6)
        .overlay(alignment: .top) {
            if savedMarkerID != nil {
                savedFeedback
                    .font(.caption.bold()).padding(8).background(.regularMaterial, in: Capsule())
                    .offset(y: -44).allowsHitTesting(false)
            }
        }
    }

    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var containerHeight: CGFloat = 0
    private var miniHeight: CGFloat { max(dynamicType.isAccessibilitySize ? 104 : 72, containerHeight * 0.12) }
    private var standardHeight: CGFloat { containerHeight * 0.30 }

    private func publishedCard(_ reference: HikingPublishedReference) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Label("参考线路 · 第 \(reference.versionNo) 版", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(reference.title).font(.headline).lineLimit(2)
                }
                Spacer(minLength: 8)
                Button { session.selectReference(nil) } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }.accessibilityLabel("取消参考线路")
            }
            pill("开始记录", color: lime, labelColor: ink, id: "recording.start", action: start)
        }.padding(.horizontal, 20)
    }

    private var recordingDrawer: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            let compact = height < (miniHeight + 36)
            let expanded = height > max(320, standardHeight + 50)
            // A floating sheet may already sit above the home indicator. Apply only
            // missing bottom clearance on the full-height sheet.
            let missingInset = expanded ? max(0, windowBottomInset - proxy.safeAreaInsets.bottom) : 0
            Group {
                if compact {
                    compactCard
                } else if !expanded, let record = previewRecord {
                    referenceCard(record)
                } else if !expanded, !session.canResume, let reference = session.publishedReference {
                    publishedCard(reference)
                } else {
                    ScrollView {
                        expandedContent(expanded: expanded).padding(.horizontal, 22).padding(.top, 4)
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        VStack(spacing: 0) {
                            if session.canResume { Divider() }
                            footer
                        }
                        .padding(.bottom, missingInset)
                        .background(.white)
                    }
                }
            }
            .padding(.top, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            if height > 0 { drawerHeight = height }
        }
        .presentationDetents([Self.low, Self.middle, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.resizes)
        .presentationBackgroundInteraction(.enabled(upThrough: Self.middle))
        .interactiveDismissDisabled()
        .presentationCornerRadius(28)
        .presentationBackground(.white)
        .preferredColorScheme(.light)
        .foregroundStyle(ink)
        .tint(ink)
        .overlay(alignment: .top) {
            if savedMarkerID != nil {
                savedFeedback
                    .font(.caption.bold()).padding(8)
                    .background(.regularMaterial, in: Capsule()).allowsHitTesting(false)
            }
        }
    }

    // Map actions present from the visible host, including when the larger drawer is open.
    private func presentations<Content: View>(_ content: Content, drawer: Bool) -> some View {
        let active = drawerOpen == drawer
        return content
        .sheet(item: active ? $savedRecord : .constant(nil), onDismiss: completionDismissed) { record in
            HikingCompletionFlow(session: session, record: record, onOpenRecording: {
                returnToRecording = true
                savedRecord = nil
            }, onDone: { savedRecord = nil })
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .confirmationDialog("放弃未发送图片并收起记录页面？",
                            isPresented: active ? $confirmClosePhoto : .constant(false), titleVisibility: .visible) {
            Button("放弃并收起", role: .destructive) {
                live.discardPhoto()
                finishClose()
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("放弃本次记录及其沿途标记和照片？",
                            isPresented: active ? $confirmDiscard : .constant(false), titleVisibility: .visible) {
            Button("放弃记录", role: .destructive) {
                if session.discardUntrackedActivity() { detent = Self.middle }
            }
            Button("取消", role: .cancel) {}
        }
        .fullScreenCover(isPresented: active ? $cameraOpen : .constant(false)) {
            HikingWaypointComposer(session: session, mode: .camera)
        }
        .sheet(item: active ? $selectedWaypoint : .constant(nil)) { HikingWaypointDetail(waypoint: $0).presentationDetents([.medium, .large]) }
        .sheet(item: active ? $waypointGroup : .constant(nil)) { HikingWaypointClusterList(waypoints: $0.members).presentationDetents([.medium, .large]) }
        .sheet(isPresented: active ? $showingAllWaypoints : .constant(false)) {
            HikingWaypointClusterList(waypoints: session.waypoints, title: "沿途标记").presentationDetents([.medium, .large])
        }
        .sheet(item: active ? $sheet : .constant(nil), onDismiss: {
            if overviewAfterDismiss {
                overviewAfterDismiss = false
                overviewID += 1
            }
        }) { item in
            sheetContent(item).presentationCornerRadius(26).preferredColorScheme(.light)
        }
    }

    private func presentWaypoint(_ mode: HikingWaypointMode) {
        guard session.canResume else { return }
        switch mode {
        case .camera: cameraOpen = true
        case .conditions: sheet = .conditions
        }
    }

    private func close() {
        if live.hasUnsentPhoto { confirmClosePhoto = true }
        else { finishClose() }
    }

    private func finishClose() {
        live.disableInteraction()
        closing = true
        if drawerOpen { drawerOpen = false } else { onClose() }
    }

    private func updateMapMonitoring() {
        session.setMapVisible(scene != .background && !previewingRecovery)
    }

    private func updateScreen() {
        UIApplication.shared.isIdleTimerDisabled = screenOn && session.phase == .recording && scene == .active
    }

    private var distance: String { String(format: "%.2f", session.distanceMeters / 1000) }
    private var climb: String { session.canResume && session.elevationProfile.samples.isEmpty ? "—" : String(Int(session.ascentMeters.rounded())) }

    private func duration(_ seconds: Int) -> String {
        seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds/3600, seconds/60%60, seconds%60) :
                          String(format: "%d:%02d", seconds/60, seconds%60)
    }

    private var clock: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            Text(duration(session.seconds)).monospacedDigit()
        }
    }

    private var compactCard: some View {
        HStack(spacing: 8) {
            Button {
                drawerOpen = true
                withAnimation { detent = session.phase == .paused ? .large : Self.middle }
            } label: {
                HStack(spacing: 6) {
                    clock.font(.title3.bold())
                    Spacer(minLength: 0)
                    Divider().frame(height: 24)
                    Spacer(minLength: 0)
                    inlineStat(distance, "km", size: 20)
                    if inline && !dynamicType.isAccessibilitySize {
                        Spacer(minLength: 2)
                        Divider().frame(height: 22)
                        Spacer(minLength: 2)
                        inlineStat("↑ " + climb, "m", size: 18)
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.65)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("recording.drawer")
            switch session.phase {
            case .ready:
                pill("开始", color: lime, labelColor: ink, id: "recording.start", action: start)
                    .frame(width: 82)
            case .recording, .paused:
                HStack(spacing: 12) {
                    let paused = session.phase == .paused
                    Button {
                        if paused { session.resume() } else { session.pause() }
                    } label: {
                        Image(systemName: paused ? "play.fill" : "pause.fill")
                            .foregroundStyle(ink)
                            .frame(width: 52, height: 52)
                            .background(lime, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(paused ? "继续" : "暂停")
                    .accessibilityIdentifier(paused ? "recording.resume" : "recording.pause")
                    if !inline { finishButton(compact: true) }
                }
            }
        }.padding(.horizontal, 16).frame(minHeight: 48)
    }

    private func inlineStat(_ value: String, _ unit: String, size: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(value).font(.system(size: size, weight: .medium)).monospacedDigit()
            Text(unit).font(.caption.weight(.semibold))
        }
    }

    private func referenceCard(_ record: HikingSavedRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(record.startedAt.formatted(date: .abbreviated, time: .omitted)) · \(record.activity)")
                        .font(.headline).lineLimit(1)
                    Text("\(String(format: "%.2f", record.distanceMeters / 1000)) km   ↗ \(record.ascentText)   ↘ \(record.descentText)   ◷ \(duration(record.seconds))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    session.selectReference(nil)
                    detent = Self.middle
                } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44).background(.quaternary, in: Circle())
                }.accessibilityLabel("取消参考线路")
            }
            HStack {
                pill("本地线路详情", color: lime, labelColor: ink, id: "recording.referenceDetail") { sheet = .referenceDetail }
                pill("开始", color: Color(white: 0.93), labelColor: ink, id: "recording.start", action: start)
            }
        }.padding(.horizontal, 18)
    }

    private func expandedContent(expanded: Bool) -> some View {
        VStack(spacing: 16) {
            if session.canResume {
                if session.phase == .paused {
                    VStack(spacing: 6) {
                        Text(session.pauseReason?.title ?? "徒步已暂停").font(.headline)
                        if session.pauseReason == .storageError {
                            Text("请检查本机剩余空间，再点“结束”重试。").foregroundStyle(.secondary)
                        }
                        if session.restoredOnLaunch {
                            if let checkpoint = session.recoveredCheckpoint {
                                Toggle("按上次记录时间结束 · " + checkpoint.formatted(date: .abbreviated, time: .shortened),
                                       isOn: $endAtCheckpoint)
                            }
                            Text("继续将开启新轨迹段，暂停期间不计入运动时间。")
                            Button("查看轨迹") { withAnimation { detent = Self.low } }
                                .buttonStyle(.bordered)
                        }
                    }.font(.footnote).multilineTextAlignment(.center)
                }
                if expanded {
                    clock.font(.title2.weight(.semibold))
                    HStack {
                        stat(distance, "距离 · km", size: 44)
                        stat(climb, "爬升 · m", size: 44)
                    }
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(spacing: 4) {
                            clock.font(.title2.weight(.medium))
                            Text("时间").font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity)
                        stat(distance, "距离 · km", size: 34)
                        stat(climb, "爬升 · m")
                    }
                }
                HikingElevationChart(profile: session.elevationProfile)
                if let notice = session.capacityNotice {
                    Text(notice).font(.footnote).foregroundStyle(.orange)
                }
                if session.recordsDiagnostics {
                    Button("停止并清除本次定位诊断") { session.clearDiagnostics() }
                }
                if expanded {
                    let speed = session.speedMetersPerSecond
                    let pace = speed.flatMap { $0 >= 0.05 ? duration(Int(1000 / $0)) : nil }
                    let sunset = session.location.flatMap { HikingDaylight.sunset(near: $0.coordinate, on: Date()) }
                    Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                        GridRow {
                            metricTile(pace ?? "—", "配速 · /km")
                            metricTile(speed.map { String(format: "%.1f", $0 * 3.6) } ?? "—", "速度 · km/h")
                        }
                        GridRow {
                            metricTile(session.elevationProfile.samples.isEmpty ? "—" : "\(Int(session.descentMeters.rounded())) m", "累计下降")
                            metricTile(sunset?.formatted(date: .omitted, time: .shortened) ?? "—", "预计日落")
                        }
                    }
                }
            } else {
                HStack {
                    VStack(spacing: 4) {
                        clock.font(.title2)
                        Text("时间").font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity)
                    stat(distance, "距离 · km")
                    stat(climb, "爬升 · m")
                }
                VStack(spacing: 2) {
                    row("figure.hiking", "活动类型", session.activity) { sheet = .activity }
                    row("map", "参考线路", session.publishedReference?.title ?? previewRecord?.activity ?? "选择") { sheet = .routes }
                    if expanded {
                        row("clock.arrow.circlepath", "本地徒步记录", "\(session.records.count)") { sheet = .history }
                        Toggle("记录时保持亮屏", isOn: $screenOn).padding(.vertical, 6)
                        Toggle("本次定位诊断", isOn: $session.recordsDiagnostics)
                        if session.recordsDiagnostics {
                            Text("仅本机保留原始坐标与过滤结果，最长 24 小时、最多 20 MiB，可随时清除。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        row("chevron.down", "收起记录页面", "", action: close)
                    }
                }
            }
            if session.needsLocationSettings, let url = URL(string: UIApplication.openSettingsURLString) {
                Button("打开定位设置") { openURL(url) }
            }
            if let message = session.locationMessage {
                Text(message).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }.padding(.bottom, 8)
    }

    private func metricTile(_ value: String, _ title: String) -> some View {
        stat(value, title, size: 20)
            .frame(minHeight: 70)
            .background(Color(white: 0.955), in: RoundedRectangle(cornerRadius: 16))
    }

    private func stat(_ value: String, _ label: String, size: CGFloat = 24) -> some View {
        VStack(spacing: 4) {
            Text(value).monospacedDigit().font(.system(size: size, weight: .medium)).lineLimit(1).minimumScaleFactor(0.75)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity).accessibilityElement(children: .combine)
    }

    private func row(_ icon: String, _ title: String, _ detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 22)
                Text(title)
                Spacer()
                Text(detail).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption.bold())
            }.font(.subheadline.weight(.medium)).frame(minHeight: 46).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if !session.canResume {
                pill("开始", color: lime, labelColor: ink, id: "recording.start", action: start)
            } else {
                Menu {
                    if session.phase == .recording {
                        Button("我的队伍", systemImage: "person.2") {
                            openTeamAfterDrawer = true
                            drawerOpen = false
                        }
                    }
                    Button("拍摄沿途照片", systemImage: "camera") { presentWaypoint(.camera) }
                    Button("标记地点与路况", systemImage: "mappin.and.ellipse") { presentWaypoint(.conditions) }
                    if !session.waypoints.isEmpty {
                        Button("沿途标记（\(session.waypoints.count)）", systemImage: "list.bullet") { showingAllWaypoints = true }
                    }
                    Button("更改活动类型", systemImage: "figure.hiking") { sheet = .activity }
                    Button("选择参考线路", systemImage: "map") { sheet = .routes }
                    Button("GPS 详情", systemImage: "location") { sheet = .gps }
                    Button("本地徒步记录", systemImage: "clock.arrow.circlepath") { sheet = .history }
                    Toggle("记录时保持亮屏", isOn: $screenOn)
                    Button("收起记录页面", systemImage: "chevron.down", action: close)
                    if session.canDiscardUntrackedActivity {
                        Button("放弃本次记录", systemImage: "trash", role: .destructive) { confirmDiscard = true }
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 48, height: 48)
                        .background(Color(white: 0.91), in: Circle())
                }.accessibilityLabel("更多操作")
                if session.phase == .paused {
                    pill("继续", color: lime, labelColor: ink, id: "recording.resume", action: session.resume)
                } else {
                    pill("暂停", color: lime, labelColor: ink, id: "recording.pause", action: session.pause)
                }
                finishButton(compact: false)
            }
        }.padding(.horizontal, 18).padding(.vertical, 6)
    }

    private func start() {
        session.start()
    }

    private func pill(_ title: String, color: Color? = nil, labelColor: Color = .white, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(labelColor)
                .frame(maxWidth: .infinity).frame(height: 48).background(color ?? ink, in: Capsule())
        }.buttonStyle(.plain).accessibilityIdentifier(id)
    }

    @ViewBuilder private func sheetContent(_ item: RecordingSheet) -> some View {
        switch item {
        case .activity:
            TrailActivityPicker(selection: $session.activity).presentationDetents([.large])
        case .gps:
            VStack(spacing: 18) {
                Image(systemName: "location.circle").font(.largeTitle)
                Text("GPS 详情").font(.title2.bold())
                if let location = session.location {
                    Text(String(format: "%.5f°, %.5f°", location.coordinate.latitude, location.coordinate.longitude))
                        .font(.body.monospacedDigit())
                    Text("定位于 " + location.timestamp.formatted(date: .abbreviated, time: .standard)).font(.footnote)
                    Text("水平精度 ±\(Int(location.horizontalAccuracy.rounded())) 米").font(.subheadline)
                } else { Text(session.locationMessage ?? "尚未收到有效的定位点。").font(.subheadline) }
                pill("返回地图", id: "recording.gps.close") { sheet = nil }
            }.padding(24).presentationDetents([.height(280), .large])
        case .conditions:
            HikingWaypointComposer(session: session, mode: .conditions)
                .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        case .referenceDetail:
            if let record = previewRecord {
                NavigationStack {
                    HikingSavedActivityView(session: session, record: record, onOpenRecording: { sheet = nil }, onDeleted: { sheet = nil; detent = Self.middle })
                        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { sheet = nil } } }
                }.presentationDetents([.large])
            }
        case .history:
            NavigationStack {
                HikingHistoryView(session: session, onOpenRecording: { sheet = nil })
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { sheet = nil } } }
            }.presentationDetents([.large])
        case .routes:
            NavigationStack {
                VStack(spacing: 0) {
                    RecordingRoutePicker(session: session, api: destinationAPI, onClose: {
                        sheet = nil
                    }, onOverview: {
                        overviewAfterDismiss = true
                    }, onPreview: { lines in
                        previewLines = lines
                        previewID = lines.isEmpty ? nil : UUID()
                    })
                    if inline { RecordingLiveChatStatus(recording: session) }
                }
                .tint(.outingGreen)
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackground(Color(uiColor: .systemGroupedBackground))
            .onDisappear { previewLines = []; previewID = nil }
        }
    }

    private func finishButton(compact: Bool) -> some View {
        Button {
            guard savedRecord == nil, session.canResume else { return }
            savedRecord = session.finish(atLastCheckpoint: endAtCheckpoint)
            if savedRecord == nil, session.phase == .paused {
                detent = .large
                drawerOpen = true
            }
        } label: {
            Label("结束", systemImage: "stop.fill")
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(.white)
                .frame(minWidth: 86, maxWidth: compact ? 94 : .infinity, minHeight: 46)
                .background(Color.black, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityHint("结束记录并保存到本机")
        .accessibilityIdentifier("recording.finish")
    }

    private func completionDismissed() {
        if returnToRecording {
            returnToRecording = false
            detent = Self.middle
            drawerOpen = true
        } else {
            close()
        }
    }
}

private struct TrailActivityPicker: View {
    @Binding var selection: String
    @State private var draft: String
    @Environment(\.dismiss) private var dismiss

    init(selection: Binding<String>) {
        _selection = selection
        _draft = State(initialValue: selection.wrappedValue)
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text("选择活动类型").font(.title2.bold())
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 40, height: 40).background(.quaternary, in: Circle())
                }.accessibilityLabel("关闭")
            }
            ForEach(["徒步", "步行"], id: \.self) { kind in
                Button { draft = kind } label: {
                    HStack {
                        Image(systemName: kind == "徒步" ? "figure.hiking" : "figure.walk").frame(width: 32)
                        Text(kind)
                        Spacer()
                        Image(systemName: draft == kind ? "checkmark.circle.fill" : "circle")
                    }.frame(height: 48).contentShape(Rectangle())
                }
            }
            Spacer()
            Button {
                selection = draft
                dismiss()
            } label: {
                Text("保存").font(.headline).frame(maxWidth: .infinity).frame(height: 48)
                    .background(draft == selection ? Color(white: 0.94) : Color(red: 0.57, green: 1, blue: 0.43), in: Capsule())
            }.disabled(draft == selection)
        }.buttonStyle(.plain).padding(24).preferredColorScheme(.light)
    }
}
