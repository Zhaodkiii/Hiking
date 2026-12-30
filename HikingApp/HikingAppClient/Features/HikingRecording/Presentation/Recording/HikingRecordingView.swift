import SwiftUI
#if DEBUG
import UniformTypeIdentifiers
#endif
import CoreLocation
import MapKit

extension HikingRecordingSession {
    func startOrResumeFromButton() {
        guard phase != .recording else { return }
        // Read Core Location again on each tap, including after a Settings change.
        guard recordingPermissions.step == .ready || (phase == .paused && usingTestTrack) else {
            liveInteraction.present(.locationAccess(startRecording: true))
            return
        }
        if phase == .paused { resume() } else { start() }
    }
}

enum RecordingSheet: Identifiable {
    case activity, gps, permissions, history, routes, conditions, allWaypoints
    case locationAccess(startRecording: Bool)
    case referenceDetail(HikingSavedRecord)
    case waypoint(HikingWaypoint)
    case waypointGroup(HikingWaypointGroup)
    case completion(HikingSavedRecord)
    case place
    case team(TeamPanel)

    var id: String {
        switch self {
        case .activity: "activity"
        case .gps: "gps"
        case .permissions: "permissions"
        case .locationAccess: "locationAccess"
        case .history: "history"
        case .routes: "routes"
        case .conditions: "conditions"
        case .allWaypoints: "allWaypoints"
        case .referenceDetail(let record): "referenceDetail.\(record.id)"
        case .waypoint(let waypoint): "waypoint.\(waypoint.id)"
        case .waypointGroup(let group): "waypointGroup.\(group.id)"
        case .completion(let record): "completion.\(record.id)"
        case .place: "place"
        case .team(let panel): "team.\(panel.id)"
        }
    }

    var usesFullScreenCover: Bool {
        if case .locationAccess = self { return true }
        if case .completion = self { return true }
        return false
    }

    var usesRecordingAppearance: Bool {
        switch self {
        case .waypoint, .waypointGroup, .allWaypoints, .completion, .place, .locationAccess: false
        default: true
        }
    }
}

struct RecordingSheetPresentation {
    enum Host { case map, drawer }

    let sheet: RecordingSheet
    var host: Host?
    var isDismissing = false
}

private struct HikingMiniDetent: CustomPresentationDetent {
    static func height(in context: Context) -> CGFloat? {
        HikingDrawer.miniHeight(available: context.maxDetentValue, typeSize: context.dynamicTypeSize)
    }
}

enum HikingDrawer {
    static func miniHeight(available: CGFloat, typeSize: DynamicTypeSize) -> CGFloat {
        max(typeSize.isAccessibilitySize ? 104 : 72, available * 0.12)
    }

    static let mini = PresentationDetent.custom(HikingMiniDetent.self)
    static let standard = PresentationDetent.fraction(0.30)

    static func preferred(for phase: TrailPhase) -> PresentationDetent {
        switch phase {
        case .ready, .paused: standard
        case .recording: mini
        }
    }
}

// SwiftUI onAppear can run before the presenting full-screen cover has its final safe area.
private struct RecordingPresentationReady: UIViewControllerRepresentable {
    let ready: (CGFloat) -> Void
    let insetChanged: (CGFloat) -> Void

    final class Observer: UIViewController {
        var ready: ((CGFloat) -> Void)?
        var insetChanged: ((CGFloat) -> Void)?
        override func viewSafeAreaInsetsDidChange() {
            super.viewSafeAreaInsetsDidChange()
            if let window = view.window { insetChanged?(window.safeAreaInsets.bottom) }
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            ready?(view.window?.safeAreaInsets.bottom ?? view.safeAreaInsets.bottom)
        }
    }

    func makeUIViewController(context: Context) -> Observer { Observer() }
    func updateUIViewController(_ controller: Observer, context: Context) {
        controller.ready = ready
        controller.insetChanged = insetChanged
    }
}

/// Only the overlay follows every drag sample. Moving MapKit's tracking margins
/// while the sheet is moving also moves the camera and rechecks the entire track.
@MainActor @Observable
final class RecordingDrawerGeometry {
    private(set) var height: CGFloat = 0
    private(set) var mapHeight: CGFloat = 0
    @ObservationIgnored private var settle: Task<Void, Never>?

    // SwiftUI may count the home indicator inside the sheet's content height
    // while presenting. Normalize once for both the footer and map controls.
    static func contentHeight(_ height: CGFloat, windowBottom: CGFloat, sheetBottom: CGFloat) -> CGFloat {
        max(0, height - max(0, windowBottom - sheetBottom))
    }

    func measure(_ value: CGFloat) {
        guard value > 0, abs(value - height) >= 1 else { return }
        height = value
        settle?.cancel()
        if mapHeight == 0 {
            mapHeight = value
        } else if abs(value - mapHeight) >= 1 {
            settle = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                guard let self, self.height == value else { return }
                self.mapHeight = value
            }
        }
    }
}

extension View {
    // Keep both value-based and view-based navigation destinations mounted while recording.
    func recordingTab<Page: View>(active: Bool, @ViewBuilder page: () -> Page) -> some View {
        ZStack {
            self
                .environment(\.recordingMapPresented, active)
                .opacity(active ? 0 : 1)
                .allowsHitTesting(!active)
                .accessibilityHidden(active)
            if active {
                page()
                    .background(Color(uiColor: .systemBackground).ignoresSafeArea())
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
    }
}

struct HikingRecordingView: View {
    @ObservedObject var session: HikingRecordingSession
    let onClose: () -> Void

    private static let low = HikingDrawer.mini
    private static let middle = HikingDrawer.standard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawer = RecordingDrawerGeometry()
    @State private var windowBottomInset: CGFloat = 0
    @State private var requestedRecoveryLocation = false
    private var previewingRecovery: Bool {
        session.usingTestTrack || (session.restoredOnLaunch && session.phase == .paused && !requestedRecoveryLocation)
    }
    private let ink = Color(red: 0.087, green: 0.115, blue: 0.078)
    @State private var detent = middle
    @State private var drawerDismissing = false
    @State private var drawerOpen = false
    @State private var mapPhoto: ChatPreviewSelection?
    #if DEBUG
    @State private var pickingTestHike = false
    @Environment(\.appFeedback) private var feedback
    #endif
    @State private var closing = false
    @State private var startAfterPermissionsDismiss = false
    @State private var confirmClosePhoto = false
    @Environment(ChatRuntime.self) private var chatRuntime
    @Environment(\.destinationAPI) private var destinationAPI
    private var live: RecordingLiveSession { session.liveInteraction }
    @State private var prepared = false
    @State private var previewLines: [[CLLocationCoordinate2D]] = []
    @State private var previewID: UUID?
    @State private var overviewID = 0
    @State private var overviewAfterDismiss = false
    @State private var drawerDetentAfterSheet: PresentationDetent?
    private var recordingOnMap: Bool { !session.usingTestTrack && session.phase == .recording && (!drawerOpen || detent != .large) }
    private var editingLiveMessage: Bool { live.room != nil && (live.inputOpen || live.composing) }
    private var liveCoversDrawer: Bool {
        // Keep the presenting sheet (and its detent) alive for the entire chat transition.
        if live.chatTransitionActive { return !live.chatOverDrawer }
        if drawerOpen && !editingLiveMessage && (live.openingChat || (live.showingChat && live.chatOverDrawer)) { return false }
        return live.coversRecordingDrawer || editingLiveMessage
    }
    @Environment(\.hikingActivityCloudSync) private var photoCloud
    @State private var cameraOpen = false
    @State private var highlightedWaypointID: String?
    @State private var waypointSheetHeight: CGFloat = 0
    @State private var draftWaypoint: HikingWaypoint?
    @State private var returnToRecording = false
    @State private var confirmDiscard = false
    @State private var finishIssue: String?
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
            presentations(recordingMap, host: .map)
                .ignoresSafeArea(.keyboard, edges: editingLiveMessage ? [] : .bottom)
                .toolbar(.hidden, for: .navigationBar)
                .recordingLive(live)
        }
        .environmentObject(session)
        .background {
            RecordingPresentationReady { inset in
                windowBottomInset = inset
                guard !closing, !prepared else { return }
                prepared = true
                detent = HikingDrawer.preferred(for: session.phase)
                updateDrawerVisibility()
            } insetChanged: { inset in
                if windowBottomInset != inset { windowBottomInset = inset }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { containerHeight = $0 }
        .onAppear {
            updateMapMonitoring()
            updateScreen()
        }
        .sheet(isPresented: $drawerOpen, onDismiss: {
            // UIKit also dismisses the sheet when its whole host is removed.
            // Only a transition we initiated can have a pending action.
            guard drawerDismissing else { return }
            drawerDismissing = false
            if closing { onClose() }
            else { updateDrawerVisibility() }
        }) {
            presentations(recordingDrawer, host: .drawer)
        }
        .onChange(of: live.sheet?.id, initial: true) {
            live.attachSheet(to: drawerOpen ? .drawer : .map)
        }
        // Focus clears at the start of the keyboard animation. Pushing then can
        // detach the Metal-backed map while UIKit is still laying out the window.
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
            guard live.inputOpen, !live.showingChat,
                  note.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? Bool != false else { return }
            live.mapKeyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            live.mapKeyboardVisible = false
        }
        .task(id: canOpenChat) {
            guard canOpenChat, !Task.isCancelled else { return }
            live.finishOpeningChat(overDrawer: drawerOpen)
        }
        .onChange(of: liveCoversDrawer) {
            updateDrawerVisibility()
        }
        .onChange(of: screenOn) { updateScreen() }
        .onChange(of: session.phase) { _, new in
            updateScreen()
            updateMapMonitoring()
            endAtCheckpoint = true
            // Keep the current presenter alive while showing the saved detail.
            if new == .ready, case .completion? = live.sheet { return }
            let preferred = HikingDrawer.preferred(for: new)
            if let sheet = live.sheet {
                drawerDetentAfterSheet = preferred
                if new != .recording && !drawerOpen {
                    switch sheet {
                    case .activity, .gps, .history, .routes, .referenceDetail, .conditions:
                        live.dismissSheet()
                    default: break
                    }
                }
            }
            if live.sheet == nil {
                drawerDetentAfterSheet = nil
                updateDrawerVisibility()
                updateDrawerDetent(preferred)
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
        GeometryReader { [live] geo in
            let routesPresented = if case .routes? = live.sheet { true } else { false }
            // Chat temporarily covers the drawer. Keep MapKit's tracking margins stable on return.
            let keepDrawerSpace = drawerOpen || editingLiveMessage || live.openingChat || live.showingChat
            let drawerInset = keepDrawerSpace ? (drawer.mapHeight > 0 ? drawer.mapHeight : miniHeight) : 0
            // Sheets can reframe the map without moving the controls behind them.
            let viewportInset: CGFloat? = if previewID != nil {
                RecordingRoutePicker.previewHeight
            } else if draftWaypoint != nil {
                min(HikingWaypointComposer.markerHeight, geo.size.height * 0.72)
            } else if highlightedWaypointID != nil && waypointSheetHeight > 0 {
                min(waypointSheetHeight, geo.size.height * 0.72)
            } else if routesPresented || highlightedWaypointID != nil {
                geo.size.height * 0.52
            } else {
                nil
            }
            HikingMapSurface(isActive: session.canResume, isPaused: session.phase == .paused,
                             bottomInset: drawerInset, viewportInset: viewportInset, drawer: keepDrawerSpace ? drawer : nil,
                             previewingRecovery: previewingRecovery, location: session.location, segments: session.segments,
                             reference: previewLines.isEmpty ? session.referenceSegments : previewLines, referenceID: session.mapReferenceID,
                             waypoints: session.waypoints, deviationStatus: session.deviationStatus,
                             offRoutePoint: previewID == nil ? session.offRouteProjection : nil, routePanelOpen: routesPresented,
                             editingComment: editingLiveMessage,
                             deferMapUpdates: live.openingChat || live.showingChat,
                             onCapture: session.canResume && !session.usingTestTrack ? { presentWaypoint(.camera) } : nil,
                             onMark: session.canResume && !session.usingTestTrack ? { presentWaypoint(.conditions) } : nil,
                             onWaypointSelect: { waypoint in
                                 live.present(.waypoint(waypoint))
                             },
                             onWaypointCluster: { members in
                                 live.present(.waypointGroup(HikingWaypointGroup(members: members)))
                             },
                             waypointClusterPresented: waypointClusterPresented, highlightedWaypointID: highlightedWaypointID, draftWaypoint: draftWaypoint,
                             recordingTools: recordingOnMap
                                ? RecordingMapTools(session: session, live: live) : nil,
                             channelSession: recordingOnMap ? live : nil,
                             boundaryID: live.room?.destinationId,
                             routeGuidance: recordingOnMap ? AnyView(RecordingChannelNotice(live: live, session: session) {
                                 if session.recordingRouteOffCourse(at: .now) { overviewID += 1 }
                                 else { live.present(.routes) }
                             }) : nil,
                             focusTarget: live.focusedMember,
                             livePeople: recordingOnMap && previewID == nil ? live.people : [], peopleLayer: live.selection, overviewID: overviewID,
                             nextMarker: previewID == nil ? session.recordingRouteMarker(at: .now) : nil,
                             previewID: previewID,
                             authorization: session.mapAuthorization, heading: session.heading,
                             onHeadingFollow: session.setHeadingFollow,
                             onRequestLocation: {
                                 requestedRecoveryLocation = true
                                 session.setMapVisible(scene != .background)
                                 session.requestMapLocation()
                             }, onClose: close)
            #if DEBUG
            .environment(\.debugHikePicker, $pickingTestHike)
            .id(session.debugRecord?.id)
            #endif
            .environment(\.recordingPhotoPreview, $mapPhoto)
            .task(id: recordingOnMap && live.canPreviewInvite) {
                guard recordingOnMap, live.canPreviewInvite else { return }
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled, live.canPreviewInvite, let code = live.pendingInvite else { return }
                live.pendingInvite = nil
                live.previewInvite = code
                live.select(.join, runtime: chatRuntime)
            }
        }
    }

    private var waypointClusterPresented: Bool {
        if case .waypointGroup? = live.sheet { return true }
        return false
    }

    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var containerHeight: CGFloat = 0
    private var miniHeight: CGFloat { HikingDrawer.miniHeight(available: containerHeight, typeSize: dynamicType) }

    private func publishedCard(_ reference: HikingPublishedReference) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Label(L10n.ui("参考线路 · 第 {1} 版", "\(reference.versionNo)"), systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(reference.title).font(.headline).lineLimit(2)
                }
                Spacer(minLength: 8)
                Button { session.selectReference(nil) } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }.accessibilityLabel(L10n.ui("取消参考线路"))
            }
            pill(L10n.ui("开始记录"), color: .trailPrimary, labelColor: .white, id: "recording.start", action: start)
        }.padding(.horizontal, 20)
    }

    private var recordingDrawer: some View {
        GeometryReader { proxy in
            let expanded = detent == .large
            let contentHeight = RecordingDrawerGeometry.contentHeight(
                proxy.size.height, windowBottom: windowBottomInset, sheetBottom: proxy.safeAreaInsets.bottom)
            // The selected detent can lag a drag. Switch to compact controls
            // before the footer would overlap the metrics during the transition.
            let compact = detent == Self.low || contentHeight < min(152, miniHeight + 64)
            Group {
                if compact {
                    compactCard.offset(y: 3.5).transition(.identity)
                } else if !expanded, let record = previewRecord {
                    referenceCard(record)
                } else if !expanded, !session.canResume, let reference = session.publishedReference {
                    publishedCard(reference)
                } else {
                    VStack(spacing: 0) {
                        ScrollView {
                            expandedContent(expanded: expanded).padding(.horizontal, 22).padding(.top, 4)
                        }
                        footer.fixedSize(horizontal: false, vertical: true)
                    }
                    .transition(.identity)
                }
            }
            .padding(.top, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .frame(height: contentHeight, alignment: .top)
            .onChange(of: contentHeight, initial: true) {
                if drawerOpen { drawer.measure(contentHeight) }
            }
        }
        .presentationDetents([Self.low, Self.middle, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.resizes)
        .presentationBackgroundInteraction(.enabled(upThrough: Self.middle))
        .interactiveDismissDisabled()
        .preferredColorScheme(.light)
        .foregroundStyle(ink)
        .tint(ink)
    }

    private func presentations<Content: View>(_ content: Content, host: RecordingSheetPresentation.Host) -> some View {
        let active = drawerOpen == (host == .drawer)
        return content
        #if DEBUG
        // The interactive map is behind the drawer, so present from the current topmost host.
        .fileImporter(isPresented: active ? $pickingTestHike : .constant(false),
                      allowedContentTypes: ["gpx", "kml", "kmz"].compactMap { UTType(filenameExtension: $0) }) { result in
            Task {
                do {
                    try await HikingDebugImport.shared.replace(with: result.get(), recording: session)
                    updateDrawerDetent(Self.low)
                } catch CocoaError.userCancelled { }
                catch { feedback.error(error.localizedDescription, title: L10n.ui("测试行程导入失败"), source: "recording.debug") }
            }
        }
        #endif
        .fullScreenCover(item: sheetBinding(for: host, fullScreen: true), onDismiss: { sheetDismissed(from: host) }) { item in
            sheetContent(item)
        }
        .sheet(item: sheetBinding(for: host, fullScreen: false), onDismiss: { sheetDismissed(from: host) }) { item in
            sheetContent(item)
                .presentationCornerRadius(item.usesRecordingAppearance ? 26 : nil)
                .preferredColorScheme(item.usesRecordingAppearance ? .light : nil)
        }
        .confirmationDialog(L10n.ui("放弃未发送图片并收起记录页面？"),
                            isPresented: active ? $confirmClosePhoto : .constant(false), titleVisibility: .visible) {
            Button(L10n.ui("放弃并收起"), role: .destructive) {
                live.discardPhoto()
                finishClose()
            }
            Button(L10n.ui("取消"), role: .cancel) {}
        }
        .confirmationDialog(L10n.ui("放弃本次记录及其沿途标记和照片？"),
                            isPresented: active ? $confirmDiscard : .constant(false), titleVisibility: .visible) {
            Button(L10n.ui("放弃记录"), role: .destructive) {
                if session.discardUntrackedActivity() { detent = Self.middle }
            }
            Button(L10n.ui("取消"), role: .cancel) {}
        }
        .background {
            FullScreenZoomPresenter(item: chatBinding(for: host), sourceView: { [source = live.chatZoomSource] _ in
                source.view
            }, onDismiss: {
                live.chatTransitionActive = false
                updateDrawerVisibility()
            }, onPresent: {
                live.chatTransitionActive = true
            }) { target in
                recordingChat(roomID: target.id)
                    .environment(chatRuntime)
                    .environment(\.destinationAPI, destinationAPI)
            }.allowsHitTesting(false)
        }
        .imagePreviewPresentation(item: active && !drawerDismissing ? $mapPhoto : .constant(nil),
                                  sourceView: { $0.zoomSource }, onDismiss: {
            live.session.viewingImage = false
            updateDrawerVisibility()
        }) { selection in
            ChatPhotoPreview(selection: selection)
                .environment(chatRuntime)
                .environment(\.chatImageRecording, session)
                .environment(\.chatImageSharing, live.sharing)
        }
        .fullScreenCover(isPresented: active ? $cameraOpen : .constant(false)) {
            HikingWaypointComposer(session: session, mode: .camera)
        }
    }

    private func sheetBinding(for host: RecordingSheetPresentation.Host, fullScreen: Bool) -> Binding<RecordingSheet?> {
        Binding {
            guard let presentation = live.sheetPresentation,
                  presentation.host == host, presentation.sheet.usesFullScreenCover == fullScreen, !presentation.isDismissing else { return nil }
            return presentation.sheet
        } set: { item in
            if item == nil, live.sheetPresentation?.host == host,
               live.sheetPresentation?.sheet.usesFullScreenCover == fullScreen { live.dismissSheet() }
        }
    }

    private func sheetDismissed(from host: RecordingSheetPresentation.Host) {
        guard let item = live.sheetDidDismiss(from: host) else { return }
        let deferredDetent = drawerDetentAfterSheet
        drawerDetentAfterSheet = nil
        switch item {
        case .permissions:
            if startAfterPermissionsDismiss {
                startAfterPermissionsDismiss = false
                startOrResume()
            }
        case .conditions:
            draftWaypoint = nil
        case .waypoint, .waypointGroup, .allWaypoints:
            highlightedWaypointID = nil
            waypointSheetHeight = 0
        case .completion:
            completionDismissed()
            return
        case .routes:
            previewLines = []
            previewID = nil
            if overviewAfterDismiss {
                overviewAfterDismiss = false
                overviewID += 1
            }
        default: break
        }
        updateDrawerVisibility()
        if let deferredDetent { updateDrawerDetent(deferredDetent) }
    }

    private struct ChatTarget: Identifiable { let id: String }

    private func chatBinding(for host: RecordingSheetPresentation.Host) -> Binding<ChatTarget?> {
        Binding {
            guard live.showingChat, live.chatOverDrawer == (host == .drawer) else { return nil }
            return live.roomID.map { ChatTarget(id: $0) }
        } set: { value in
            if value == nil, live.chatOverDrawer == (host == .drawer) { live.showingChat = false }
        }
    }

    private func recordingChat(roomID: String) -> some View {
        @Bindable var live = live
        return NavigationStack {
            ConversationPage(roomID: roomID, session: live.session, map: false, pushed: true,
                             destination: nil, routes: [], selectRoute: nil,
                             showingOtherPage: $live.showingChat, recording: session)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(L10n.ui("返回"), systemImage: "chevron.backward") { live.showingChat = false }
                    }
                }
        }
        .environmentObject(session)
    }

    private var canOpenChat: Bool {
        live.openingChat && !live.composing && !live.mapKeyboardVisible && !(drawerOpen && editingLiveMessage) && !drawerDismissing &&
            prepared && !closing && live.sheet == nil && mapPhoto == nil
    }

    private func updateDrawerVisibility() {
        guard prepared, !closing, !drawerDismissing, live.sheet == nil, mapPhoto == nil else { return }
        if drawerOpen && liveCoversDrawer {
            drawerDismissing = true
            drawerOpen = false
        } else if !drawerOpen && !liveCoversDrawer {
            drawerOpen = true
        }
    }

    private func updateDrawerDetent(_ preferred: PresentationDetent) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) {
            detent = preferred
        }
    }

    private func presentWaypoint(_ mode: HikingWaypointMode) {
        guard session.canResume else { return }
        switch mode {
        case .camera: cameraOpen = true
        case .conditions: live.present(.conditions)
        }
    }

    private func close() {
        if live.hasUnsentPhoto { confirmClosePhoto = true }
        else { finishClose() }
    }

    private func finishClose() {
        guard !closing else { return }
        closing = true
        live.closeMapInteraction()
        // Wait only for a drawer transition already in progress.
        if !drawerDismissing { onClose() }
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
                updateDrawerDetent(Self.middle)
            } label: {
                HStack(alignment: .center, spacing: 4) {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        let seconds = session.seconds
                        compactMetric(seconds < 600 ? "0" + duration(seconds) : duration(seconds), label: L10n.ui("耗时"))
                    }
                    let meters = session.distanceMeters
                    compactMetric(meters < 1000 ? String(Int(meters.rounded())) : distance,
                                  unit: meters < 1000 ? L10n.ui("米") : L10n.ui("公里"), label: L10n.ui("里程"))
                    compactMetric(climb, unit: climb == "—" ? "" : L10n.ui("米"), label: L10n.ui("爬升"))
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(L10n.ui("展开记录面板"))
            .accessibilityIdentifier("recording.drawer")
            if session.phase == .ready {
                pill(L10n.ui("开始"), color: .trailPrimary, labelColor: .white, id: "recording.start", action: start)
                    .frame(width: 82)
            }
        }
        .padding(.horizontal, 16)
        .frame(maxHeight: .infinity)
    }

    private func compactMetric(_ value: String, unit: String = "", label: String) -> some View {
        VStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(.system(size: 24, weight: .bold)).monospacedDigit()
                if !unit.isEmpty { Text(unit).font(.subheadline.bold()) }
            }
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .lineLimit(1).minimumScaleFactor(0.55)
        .frame(maxWidth: .infinity)
    }

    private func referenceCard(_ record: HikingSavedRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(record.startedAt.formatted(date: .abbreviated, time: .omitted)) · \(L10n.ui(record.activity))")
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
                }.accessibilityLabel(L10n.ui("取消参考线路"))
            }
            HStack {
                pill(L10n.ui("本地线路详情"), color: .trailPrimary, labelColor: .white, id: "recording.referenceDetail") { live.present(.referenceDetail(record)) }
                pill(L10n.ui("开始"), color: Color(white: 0.93), labelColor: ink, id: "recording.start", action: start)
            }
        }.padding(.horizontal, 18)
    }

    private func expandedContent(expanded: Bool) -> some View {
        let paused = session.phase == .paused
        return VStack(spacing: expanded ? 16 : 8) {
            if session.canResume {
                if paused && (expanded || session.pauseReason != .user) {
                    Text(session.pauseReason?.title ?? L10n.ui("徒步已暂停"))
                        .font(.headline)
                        .multilineTextAlignment(.center)
                }
                if expanded {
                    clock.font(.title2.weight(.semibold))
                    HStack {
                        stat(distance, L10n.ui("距离 · km"), size: 44)
                        stat(climb, L10n.ui("爬升 · m"), size: 44)
                    }
                } else {
                    HStack(alignment: .bottom, spacing: 8) {
                        VStack(spacing: 4) {
                            clock.font(.title2.bold())
                                .lineLimit(1).minimumScaleFactor(0.75)
                            Text(L10n.ui("耗时")).font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity).accessibilityElement(children: .combine)
                        stat(distance, L10n.ui("里程 · km"), size: 26)
                        stat(climb, L10n.ui("爬升 · m"), size: 26)
                    }
                }
                if (paused || expanded), !session.usingTestTrack,
                   let owner = photoCloud?.publicationOwner, owner == destinationAPI?.accountID {
                    RecordingLiveShareToggle(live: live, placeDetails: false)
                        .environmentObject(session)
                        .font(.footnote).padding(.horizontal, 12)
                }
                if paused {
                    if session.restoredOnLaunch, let checkpoint = session.recoveredCheckpoint {
                        Toggle(isOn: $endAtCheckpoint) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.ui("按上次记录时间结束")).font(.footnote)
                                Text(checkpoint.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .frame(minHeight: 44)
                    }
                    if session.pauseReason == .storageError {
                        Text(L10n.ui("请检查本机剩余空间，再长按红色停止按钮重试。"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if expanded && session.restoredOnLaunch {
                        Text(L10n.ui("继续将开启新轨迹段，暂停期间不计入运动时间。"))
                            .font(.footnote).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button(L10n.ui("查看轨迹")) { updateDrawerDetent(Self.low) }
                            .buttonStyle(.bordered)
                    }
                }
                if expanded || !paused || session.pauseReason == .user {
                    if (paused || !expanded) && session.elevationProfile.samples.isEmpty {
                        Text(L10n.ui("暂无海拔数据")).font(.caption).foregroundStyle(.secondary)
                    } else {
                        HikingElevationChart(profile: session.elevationProfile, compact: !expanded)
                    }
                }
                if expanded {
                    routeControls
                }
                if let notice = session.capacityNotice {
                    Text(notice).font(.footnote).foregroundStyle(.orange)
                }
                if session.recordsDiagnostics && (expanded || !paused) {
                    Button(L10n.ui("停止并清除本次定位诊断")) { session.clearDiagnostics() }
                }
                if expanded {
                    let speed = session.speedMetersPerSecond
                    let pace = speed.flatMap { $0 >= 0.05 ? duration(Int(1000 / $0)) : nil }
                    let sunset = session.location.flatMap { HikingDaylight.sunset(near: $0.coordinate, on: Date()) }
                    Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                        GridRow {
                            metricTile(pace ?? "—", L10n.ui("配速 · /km"))
                            metricTile(speed.map { String(format: "%.1f", $0 * 3.6) } ?? "—", L10n.ui("速度 · km/h"))
                        }
                        GridRow {
                            metricTile(session.elevationProfile.samples.isEmpty ? "—" : "\(Int(session.descentMeters.rounded())) m", L10n.ui("累计下降"))
                            metricTile(sunset?.formatted(date: .omitted, time: .shortened) ?? "—", L10n.ui("预计日落"))
                        }
                    }
                }
            } else {
                HStack {
                    VStack(spacing: 4) {
                        clock.font(.title2)
                        Text(L10n.ui("耗时")).font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity)
                    stat(distance, L10n.ui("距离 · km"))
                    stat(climb, L10n.ui("爬升 · m"), size: 26)
                }
                VStack(spacing: 2) {
                    row("figure.hiking", L10n.ui("活动类型"), L10n.ui(session.activity)) { live.present(.activity) }
                    row("map", L10n.ui("参考线路"), session.publishedReference?.title ?? previewRecord.map { L10n.ui($0.activity) } ?? L10n.ui("选择")) { live.present(.routes) }
                    if expanded {
                        row("location.shield", L10n.ui("记录权限"), "") {
                            live.present(session.recordingPermissions.canStart ? .permissions : .locationAccess(startRecording: false))
                        }
                        row("clock.arrow.circlepath", L10n.ui("本地徒步记录"), "\(session.records.count)") { live.present(.history) }
                        Toggle(L10n.ui("记录时保持亮屏"), isOn: $screenOn).padding(.vertical, 6)
                        Toggle(L10n.ui("本次定位诊断"), isOn: $session.recordsDiagnostics)
                        if session.recordsDiagnostics {
                            Text(L10n.ui("仅本机保留原始定位、过滤结果及可用的步数和相对高度，最长 24 小时、最多 20 MiB，可随时清除。"))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        row("chevron.down", L10n.ui("收起记录页面"), "", action: close)
                    }
                }
            }
            if session.needsLocationSettings, let url = URL(string: UIApplication.openSettingsURLString) {
                Button(L10n.ui("打开定位设置")) { openURL(url) }
            }
            if let message = session.locationMessage {
                Text(message).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }.padding(.bottom, 8)
    }

    private var routeControls: some View {
        VStack(spacing: 10) {
            HStack {
                Label(L10n.ui("海拔 · m"), systemImage: "mountain.2")
                Text(session.elevationProfile.samples.last.map { String(format: "%.0f", $0.altitude) } ?? L10n.ui("数据不足"))
                    .monospacedDigit().bold()
                Spacer()
                Text(L10n.ui("近期坡度 · %"))
                Text(session.elevationProfile.recentGrade.map { String(format: "%+.1f", $0) } ?? L10n.ui("数据不足"))
                    .monospacedDigit().bold()
            }.font(.footnote)
            Divider()
            row("point.topleft.down.to.point.bottomright.curvepath",
                session.mapReferenceID == nil ? L10n.ui("选择参考线路") : L10n.ui("管理跟线"),
                session.mapReferenceID == nil ? L10n.ui("选线路") : session.recordingRouteName) {
                    live.present(.routes)
                }
                .accessibilityIdentifier("recording.drawer.route")
            if session.mapReferenceID != nil {
                HStack {
                    Text(session.referenceReversed ? L10n.ui("反向跟线") : L10n.ui("按原方向跟线"))
                        .font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.ui("查看全线")) {
                        updateDrawerDetent(Self.low)
                        overviewID += 1
                    }.buttonStyle(.bordered)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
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

    @ViewBuilder private var footer: some View {
        if !session.canResume {
            pill(L10n.ui("开始"), color: .trailPrimary, labelColor: .white, id: "recording.start", action: start)
                .padding(.horizontal, 18).padding(.vertical, 6)
        } else {
            HStack(spacing: 8) {
                Menu {
                    if session.phase == .recording && !session.usingTestTrack {
                        Button(L10n.ui("选择同行计划"), systemImage: "person.2") {
                            live.present(.team(live.activeTeam ? .details : .join))
                        }
                    }
                    if !session.usingTestTrack {
                        Button(L10n.ui("拍摄沿途照片"), systemImage: "camera") { presentWaypoint(.camera) }
                        Button(L10n.ui("标记地点与路况"), systemImage: "mappin.and.ellipse") { presentWaypoint(.conditions) }
                    }
                    if !session.waypoints.isEmpty {
                        Button(L10n.ui("沿途标记（{1}）", "\(session.waypoints.count)"), systemImage: "list.bullet") { live.present(.allWaypoints) }
                    }
                    Button(L10n.ui("更改活动类型"), systemImage: "figure.hiking") { live.present(.activity) }
                    Button(session.mapReferenceID == nil ? L10n.ui("选择参考线路") : L10n.ui("管理跟线"), systemImage: "map") { live.present(.routes) }
                    Button(L10n.ui("GPS 详情"), systemImage: "location") { live.present(.gps) }
                    Button(L10n.ui("本地徒步记录"), systemImage: "clock.arrow.circlepath") { live.present(.history) }
                    Toggle(L10n.ui("记录时保持亮屏"), isOn: $screenOn)
                    Button(L10n.ui("收起记录页面"), systemImage: "chevron.down", action: close)
                    if session.canDiscardUntrackedActivity {
                        Button(L10n.ui("放弃本次记录"), systemImage: "trash", role: .destructive) { confirmDiscard = true }
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44)
                        .background(Color(white: 0.91), in: Circle())
                }.accessibilityLabel(L10n.ui("更多操作"))
                HStack(spacing: 32) {
                    if session.phase == .paused {
                        Button(action: startOrResume) {
                            RecordingCircle(symbol: "play.fill", color: Color.trailPrimary)
                        }
                        .accessibilityLabel(L10n.ui("继续记录"))
                        .accessibilityIdentifier("recording.resume")
                        finishButton()
                    } else {
                        Button(action: session.pause) {
                            RecordingCircle(symbol: "pause.fill", color: .orange)
                        }
                        .accessibilityLabel(L10n.ui("暂停记录"))
                        .accessibilityIdentifier("recording.pause")
                    }
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                // Balance the menu so the primary actions stay centered.
                Color.clear.frame(width: 44, height: 1).allowsHitTesting(false)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
    }

    private func start() {
        guard session.phase == .ready else { return }
        startOrResume()
    }

    private func startOrResume() {
        guard scene == .active, !closing else { return }
        session.startOrResumeFromButton()
    }

    private func pill(_ title: String, color: Color? = nil, labelColor: Color = .white, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(labelColor)
                .frame(maxWidth: .infinity).frame(height: 48).background(color ?? ink, in: Capsule())
        }.buttonStyle(.plain).accessibilityIdentifier(id)
    }

    @ViewBuilder private func sheetContent(_ item: RecordingSheet) -> some View {
        switch item {
        case .completion(let record):
            HikingCompletionFlow(session: session, record: record, onOpenRecording: {
                returnToRecording = true
                live.dismissSheet()
            }, onDone: live.dismissSheet, finishIssue: finishIssue)
        case .waypoint(let waypoint):
            HikingRecordingWaypointBrowser(session: session,
                points: WaypointSummary.nearby(waypoint, in: session.waypoints),
                start: waypoint.id, highlighted: $highlightedWaypointID, sheetHeight: $waypointSheetHeight)
        case .waypointGroup(let group):
            if let first = group.members.min(by: { $0.createdAt < $1.createdAt }) {
                HikingRecordingWaypointBrowser(session: session, points: group.members,
                    start: first.id, highlighted: $highlightedWaypointID, sheetHeight: $waypointSheetHeight)
            }
        case .allWaypoints:
            HikingWaypointClusterList(waypoints: session.waypoints, title: L10n.ui("沿途标记")).presentationDetents([.medium, .large])
        case .activity:
            TrailActivityPicker(selection: $session.activity).presentationDetents([.large])
        case .locationAccess(let startRecording):
            RecordingLocationAccessSheet(session: session, ink: ink, close: live.dismissSheet) {
                guard !closing, live.sheetPresentation?.isDismissing == false,
                      session.recordingPermissions.canStart else { return }
                if startRecording { startOrResume() }
                live.dismissSheet()
            }
        case .permissions:
            RecordingPermissionSheet(session: session, ink: ink, close: live.dismissSheet) {
                if session.recordingPermissions.canStart {
                    startOrResume()
                    if session.phase == .recording { live.dismissSheet() }
                } else {
                    startAfterPermissionsDismiss = true
                    live.dismissSheet()
                }
            }
        case .gps:
            VStack(spacing: 18) {
                Image(systemName: "location.circle").font(.largeTitle)
                Text(L10n.ui("GPS 详情")).font(.title2.bold())
                if let location = session.location {
                    Text(String(format: "%.5f°, %.5f°", location.coordinate.latitude, location.coordinate.longitude))
                        .font(.body.monospacedDigit())
                    Text(L10n.ui("定位于 ") + location.timestamp.formatted(date: .abbreviated, time: .standard)).font(.footnote)
                    Text(L10n.ui("水平精度 ±{1} 米", "\(Int(location.horizontalAccuracy.rounded()))")).font(.subheadline)
                } else { Text(session.locationMessage ?? L10n.ui("尚未收到有效的定位点。")).font(.subheadline) }
                pill(L10n.ui("返回地图"), id: "recording.gps.close", action: live.dismissSheet)
            }.padding(24).presentationDetents([.height(280), .large])
        case .conditions:
            HikingWaypointComposer(session: session, mode: .conditions) { fix in
                draftWaypoint = HikingWaypoint(id: UUID().uuidString, coordinate: fix.coordinate, title: "标记位置",
                                               note: "", createdAt: fix.timestamp, photoURL: nil, symbol: "flag.fill")
            }
        case .referenceDetail(let record):
            NavigationStack {
                HikingSavedActivityView(session: session, record: record, onOpenRecording: live.dismissSheet, onDeleted: {
                    drawerDetentAfterSheet = Self.middle
                    live.dismissSheet()
                })
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(L10n.ui("完成"), action: live.dismissSheet) } }
            }.presentationDetents([.large])
        case .history:
            NavigationStack {
                HikingHistoryView(session: session, onOpenRecording: live.dismissSheet)
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(L10n.ui("完成"), action: live.dismissSheet) } }
            }.presentationDetents([.large])
        case .routes:
            RecordingRoutePicker(session: session, api: destinationAPI, onClose: live.dismissSheet, onOverview: {
                overviewAfterDismiss = true
            }, onPreview: { lines in
                previewLines = lines
                previewID = lines.isEmpty ? nil : UUID()
            })
        case .place:
            RecordingPlaceSheet(live: live)
                .environmentObject(session)
        case .team(let panel):
            TeamPanelView(panel: panel, team: live.team, enter: { id in
                try await live.enterTeam(id, runtime: chatRuntime)
            }, focus: { live.focus($0) }, follow: { id in
                try await live.followTeamRoute(id, recording: session, api: chatRuntime.destinationAPI)
            }, prefilledCode: live.previewInvite, live: live)
                .environmentObject(session)
        }
    }

    private func finishButton() -> some View {
        RecordingFinishControl {
            saveHike(publish: session.broadcast.isPublic)
        }
    }

    private func saveHike(publish: Bool) {
        guard live.sheet == nil, session.canResume, session.phase == .paused else { return }
        let shouldPublish = publish && !session.usingTestTrack
        if let record = session.finish(atLastCheckpoint: endAtCheckpoint) {
            finishIssue = nil
            if shouldPublish, record.pointCount > 1, let api = destinationAPI, let account = api.accountID,
               let cloud = photoCloud, account == cloud.publicationOwner {
                do {
                    let place = try session.store?.destination(for: record.id)
                    try HikingQuickPublication.publish(record: record, session: session, cloud: cloud, api: api,
                                                       destination: place, automatic: true)
                } catch {
                    finishIssue = L10n.ui("已保存，未能自动公开。{1}", "\(error.localizedDescription)")
                }
            }
            live.present(.completion(record))
        } else if session.phase == .paused {
            updateDrawerDetent(HikingDrawer.preferred(for: session.phase))
            drawerOpen = true
        }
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
                Text(L10n.ui("选择活动类型")).font(.title2.bold())
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 40, height: 40).background(.quaternary, in: Circle())
                }.accessibilityLabel(L10n.ui("关闭"))
            }
            ForEach(["徒步", "步行"], id: \.self) { kind in
                Button { draft = kind } label: {
                    HStack {
                        Image(systemName: kind == "徒步" ? "figure.hiking" : "figure.walk").frame(width: 32)
                        Text(L10n.ui(kind))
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
                Text(L10n.ui("保存")).font(.headline).frame(maxWidth: .infinity).frame(height: 48)
                    .foregroundStyle(draft == selection ? Color.secondary : Color.white)
                    .background(draft == selection ? Color(white: 0.94) : Color.trailPrimary, in: Capsule())
            }.disabled(draft == selection)
        }.buttonStyle(.plain).padding(24).preferredColorScheme(.light)
    }
}

private struct RecordingCircle: View {
    static let diameter: CGFloat = 64
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 23, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: Self.diameter, height: Self.diameter)
            .background(color, in: Circle())
            .contentShape(Circle())
    }
}

private struct RecordingFinishControl: View {
    private static let holdDuration = 1.2
    let finish: () -> Void
    @Environment(\.scenePhase) private var scene
    @GestureState private var touching = false
    @State private var holding = false
    @State private var cancelled = false
    @State private var confirming = false
    @State private var hint = false

    var body: some View {
        RecordingCircle(symbol: "stop.fill", color: .red)
            .overlay {
                ZStack {
                    Circle().stroke(Color.secondary.opacity(0.2), lineWidth: 4)
                    Circle().trim(from: 0, to: holding ? 1 : 0)
                        .stroke(.red, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(holding ? .linear(duration: Self.holdDuration) : nil, value: holding)
                }
                .padding(-6).opacity(holding ? 1 : 0).allowsHitTesting(false)
            }
            .gesture(hold)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.ui("结束并保存记录"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { confirming = true }
            .accessibilityIdentifier("recording.finish")
            .overlay(alignment: .top) {
                if hint {
                    Text(L10n.ui("长按结束记录")).font(.caption.bold()).fixedSize()
                        .padding(8).background(.regularMaterial, in: Capsule())
                        .offset(y: -36).allowsHitTesting(false)
                }
            }
            .task(id: hint) {
                guard hint else { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                hint = false
            }
            .task(id: holding) {
                guard holding else { return }
                do { try await Task.sleep(for: .seconds(Self.holdDuration)) } catch { return }
                guard holding, touching, !cancelled, scene == .active else { return }
                cancelled = true
                holding = false
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                finish()
            }
            .onChange(of: touching) {
                if !touching { holding = false; cancelled = false }
            }
            .onChange(of: scene) {
                if scene != .active { cancelled = touching; holding = false; hint = false }
            }
            .alert(L10n.ui("结束本次记录？"), isPresented: $confirming) {
                Button(L10n.ui("保持暂停"), role: .cancel) {}
                Button(L10n.ui("结束并保存"), action: finish)
            } message: { Text(L10n.ui("保存后将无法继续本次记录。")) }
    }

    private var hold: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($touching) { _, active, _ in active = true }
            .onChanged { value in
                guard !cancelled, !confirming, scene == .active else { return }
                hint = false
                let diameter = RecordingCircle.diameter
                if Circle().path(in: CGRect(x: 0, y: 0, width: diameter, height: diameter)).contains(value.location) {
                    holding = true
                } else {
                    cancelled = true
                    holding = false
                }
            }
            .onEnded { _ in
                if holding && !cancelled && !confirming { hint = true }
                holding = false
                cancelled = false
            }
    }
}
