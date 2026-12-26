import SwiftUI

enum RecordingActivityLink {
    static func matches(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "hiking" && url.host?.lowercased() == "recording"
    }
}

struct AppCoordinatorView: View {
    let dependencies: AppCoordinatorDependencies
    @ObservedObject private var lifecycle: AppLifecycleCoordinator

    init(dependencies: AppCoordinatorDependencies) {
        self.dependencies = dependencies
        _lifecycle = ObservedObject(wrappedValue: dependencies.lifecycle)
    }

    var body: some View {
        SupportMainCoordinatorView(session: localSession, identityReady: lifecycle.sessionState != .loading,
                                   cloudReady: lifecycle.canUseCloud, dependencies: dependencies)
    }

    private var localSession: UserSession? {
        guard case let .signedIn(session) = lifecycle.sessionState else { return nil }
        return session
    }
}

private struct AccountAccessView: View {
    let dependencies: AppCoordinatorDependencies
    @Environment(\.dismiss) private var dismiss
    @StateObject private var networkMonitor = NetworkPathMonitor()
    @StateObject private var lifecycle: AppLifecycleCoordinator

    init(dependencies: AppCoordinatorDependencies) {
        self.dependencies = dependencies
        _lifecycle = StateObject(wrappedValue: dependencies.lifecycle)
    }

    var body: some View {
        ZStack {
            sessionContent
            if networkMonitor.hasEvaluatedPath, !networkMonitor.isSatisfied {
                NetworkGateView(monitor: networkMonitor)
            }
        }
        .task {
            networkMonitor.start()
        }
    }

    @ViewBuilder
    private var sessionContent: some View {
        switch lifecycle.sessionState {
        case .loading:
            AppLaunchScreenView()
        case .signedOut:
            SignedOutAuthCoordinatorView(dependencies: dependencies)
        case .signedIn(let session):
            if !session.isDeviceAccount {
                ProgressView().task { dismiss() }
            } else {
                SignedOutAuthCoordinatorView(dependencies: dependencies)
            }
        }
    }
}

private struct SignedOutAuthCoordinatorView: View {
    let dependencies: AppCoordinatorDependencies
    @StateObject private var viewModel: LoginViewModel

    init(dependencies: AppCoordinatorDependencies) {
        self.dependencies = dependencies
        _viewModel = StateObject(wrappedValue: dependencies.makeLoginViewModel())
    }

    var body: some View {
        LoginView(viewModel: viewModel)
            .task {
                await dependencies.lifecycle.handleSignedOutTask()
            }
    }
}

struct AppLaunchScreenView: View {
    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(L10n.tr("app.launching", fallback: "启动中…"))
                .foregroundStyle(.secondary)
        }
    }
}

struct SupportMainCoordinatorView: View {
    let session: UserSession?
    let cloudReady: Bool
    let identityReady: Bool
    let dependencies: AppCoordinatorDependencies

    @StateObject private var upgradeLoginViewModel: LoginViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var adminAccountID: Int64?
    @State private var adminCapabilities: [String] = []
    @State private var failedPermissionAccountID: Int64?
    @State private var notices = NoticeHub.shared
    @State private var chatRuntime: ChatRuntime
    @State private var testRuntime: ChatRuntime?
    @State private var permissionRetry = 0
    private var destinationAPI: DestinationAPI { dependencies.makeDestinationAPI(session?.accountID) }
    private var planningActions: HikingPlanningActions {
        HikingPlanningActions(
            api: dependencies.makeDestinationAPI(session?.isDeviceAccount == false ? session?.accountID : nil),
            start: openPlanRecording,
            signIn: signInForPlanning,
            signInForPlan: { id in
                signInForPlanning(from: UUID(uuidString: id).map(HikingPlanLink.plan))
            },
            signInForDraft: { signInForPlanning(from: .savedGuestDraft) }
        )
    }
    private var allowedToManage: Bool { cloudReady && adminAccountID == session?.accountID && adminCapabilities.contains("view") }
    private var isOffline: Bool { hikingNetwork.hasEvaluatedPath && !hikingNetwork.isSatisfied }
    private var formalOwner: Int64? { session?.isDeviceAccount == false ? session?.accountID : nil }
    private var cloudOwner: Int64? { cloudReady ? formalOwner : nil }
    private var localOfflineOwner: Int64? { cloudOwner == nil ? formalOwner : nil }

    @StateObject private var hikingCloud = HikingActivityCloudSync()
    @StateObject private var hikingNetwork = NetworkPathMonitor()
    @State private var showsDeviceAccountUpgradeSheet = false
    @State private var importInbox = HikingImportInbox()
    @State private var navigationRoot = UUID()
    @State private var homeMounted = false
    @State private var selectedTab: SupportRootTab = .healthHome
    @StateObject private var recordingSession = HikingRecordingSession(backgroundWrites: true)
    @State private var boundOwner: HikingActivityOwner?
    @State private var pendingRecordingLink = false
    @State private var showsRecording = false
    @State private var routeToApply: HikingPublishedRoute?
    @State private var routeSelectionError = false
    @State private var planRecordingError = false
    @State private var planningSignInLink: HikingPlanLink?
    @State private var showsAccountAccess = false
    @State private var path = NavigationPath()
    @State private var searchingHome = false
    @Namespace private var homeTransition
    @State private var showsLibrary = false
    @State private var librarySearch = ""
    @State private var inbox = ChatInboxControls()
    @State private var management = DestinationManagementControls()

    private var activityOwner: HikingActivityOwner {
        HikingActivityOwner(accountID: cloudOwner, offlineOwner: localOfflineOwner, ready: identityReady)
    }

    private var canPresentRecovery: Bool {
        guard notices.inboxTap == nil, scenePhase == .active, boundOwner == activityOwner, identityReady else { return false }
        return !showsRecording && !showsAccountAccess && !showsDeviceAccountUpgradeSheet &&
            !pendingRecordingLink && !planRecordingError && !routeSelectionError &&
            routeToApply == nil && selectedTab == .healthHome && path.isEmpty && !searchingHome
    }

    init(session: UserSession?, identityReady: Bool, cloudReady: Bool, dependencies: AppCoordinatorDependencies) {
        _chatRuntime = State(initialValue: ChatRuntime(api: dependencies.makeDestinationAPI(
            session?.isDeviceAccount == false ? session?.accountID : nil)))
        self.session = session
        self.cloudReady = cloudReady
        self.identityReady = identityReady
        self.dependencies = dependencies
        _upgradeLoginViewModel = StateObject(wrappedValue: dependencies.makeLoginViewModel())
    }

    var body: some View {
        sessionRoot
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                Task { await HikingCache.shared.memoryWarning() }
            }
    }

    private var primaryStack: some View {
        // The tab bar belongs to the root screen and moves with it on every push.
        NavigationStack(path: $path) {
            Group {
                if identityReady, chatRuntime.destinationAPI.accountID == formalOwner,
                   selectedTab == .messages || (boundOwner?.ready == true &&
                   (boundOwner?.accountID ?? boundOwner?.offlineOwner) == formalOwner) {
                    tabContent
                } else {
                    AppLaunchScreenView()
                }
            }
                .background { tabSearch }
                .onChange(of: selectedTab) { searchingHome = false; inbox.searching = false }
                .onChange(of: inbox.searching) { if !inbox.searching { inbox.search = "" } }
                .toolbar { tabToolbar }
                .navigationTitle(selectedTab.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarVisibility(selectedTab.title.isEmpty ? .hidden : .visible, for: .navigationBar)
                .navigationDestination(for: HomeRoute.self) { item in
                    homeDetail(item)
                        .toolbarVisibility(.visible, for: .navigationBar)
                        .navigationBarTitleDisplayMode(.inline)
                }
                .navigationDestination(for: NoticeLink.self) { link in
                    NoticeDestinationView(link:link,api:destinationAPI,planning:planningActions,
                                          signIn:handleAccountEntryTap,chooseRoute:chooseRoute)
                        // A replacement at the same depth must not inherit the previous room’s session.
                        .id(link.id)
                }
                .navigationDestination(for: ChatInboxDestination.self) { page in
                    switch page {
                    case .center: NoticeCenterView()
                    case .contacts: ChatContacts()
                    case .discovery: ChatRoomDiscovery()
                    case .requests: ChatMessageRequests()
                    case .notices:
                        HikingPlanNoticesView(api: destinationAPI, onStart: planningActions.start, onSignIn: handleAccountEntryTap)
                    case .outings: OutingInboxView(api: destinationAPI)
                    }
                }
                .navigationDestination(for: HikingLibraryPreview.self) { preview in
                    HikingGPXPreview(session: recordingSession, source: preview.source, files: preview.files,
                                     existing: preview.source.entry, onOpenRecording: { showsRecording = true })
                }
                .navigationDestination(for: HikingGPXOpenRequest.self) { request in
                    HikingGPXLibraryView(session: recordingSession, onOpenRecording: { showsRecording = true },
                                         initialURL: request.url)
                }
                .navigationDestination(for: AccountRoute.self) { route in
                    switch route {
                    case .settings:
                        SettingsView(session: session, api: destinationAPI, pendingCount: hikingCloud.pendingCount,
                                     onAccountEntryTap: handleAccountEntryTap,
                                     retryManagementPermissions: failedPermissionAccountID != nil && failedPermissionAccountID == session?.accountID
                                         ? { permissionRetry += 1 } : nil)
                            .toolbarVisibility(.visible, for: .navigationBar)
                    case .destinations:
                        if allowedToManage {
                            HikingDestinationManagementView(api: destinationAPI, capabilities: adminCapabilities, controls: management)
                                .navigationTitle("目的地管理")
                                .toolbarVisibility(.visible, for: .navigationBar)
                                .searchable(text: $management.query, prompt: "目的地或别名")
                                .toolbar {
                                    DestinationManagementToolbar(api: destinationAPI, capabilities: adminCapabilities, controls: management)
                                }
                        } else {
                            ContentUnavailableView("暂时无法管理地点", systemImage: "lock")
                                .toolbarVisibility(.visible, for: .navigationBar)
                        }
                    case .management:
                        if let session {
                            AccountManagementView(viewModel: dependencies.makeAccountManagementViewModel(), session: session,
                                                  cloudReady: cloudReady, offline: isOffline, pendingCount: hikingCloud.pendingCount,
                                                  hasActivity: recordingSession.canResume && recordingSession.canShowActiveActivity)
                                .id(session.accountID)
                                .toolbarVisibility(.visible, for: .navigationBar)
                        }
                    }
                }
                .navigationDestination(for: HikingPlanLink.self) { link in
                    if let api = planningActions.api {
                        switch link {
                        case .plan(let id):
                            HikingPlanDetailView(api: api, planID: id.uuidString.lowercased(),
                                                 onStart: openPlanRecording,
                                                 onSignIn: { signInForPlanning(from: link) })
                        case .invite(let token):
                            HikingPlanInviteView(token: token, actions: HikingPlanningActions(
                                api: api, start: openPlanRecording, signIn: { signInForPlanning(from: link) }
                            ))
                        case .savedGuestDraft:
                            HikingPlanEditorView(api: api, importGuestDraft: true)
                        }
                    }
                }
        }
        .id(navigationRoot)
        .alert("需要重新登录", isPresented: Binding(
            get: { dependencies.lifecycle.invalidationMessage != nil && !showsRecording && !showsAccountAccess && !showsDeviceAccountUpgradeSheet },
            set: { if !$0 { dependencies.lifecycle.dismissInvalidationMessage() } }
        )) {
            Button("重新登录") { showsAccountAccess = true }
            Button("稍后", role: .cancel) {}
        } message: {
            Text((dependencies.lifecycle.invalidationMessage ?? "") + " 未同步的记录保留在本机，登录原账号后可继续。")
        }
        .alert("暂时无法从计划开始记录", isPresented: $planRecordingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请先结束当前活动，或检查本机记录库是否可用。")
        }
        .alert("将线路用于当前徒步？", isPresented: Binding(
            get: { routeToApply != nil }, set: { if !$0 { routeToApply = nil } }
        ), presenting: routeToApply) { route in
            Button("使用这条线路") { applyRoute(route) }
            Button("取消", role: .cancel) {}
        } message: { route in
            Text("当前徒步将参考「\(route.title)」。已经记录的轨迹会保留。")
        }
        .alert("无法使用这条线路", isPresented: $routeSelectionError) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请重新打开线路详情后重试。")
        }
        .fullScreenCover(isPresented: $showsRecording, onDismiss: {
            recordingSession.liveInteraction.resetSheetPresentation()
            recordingSession.clearPreparedPlan()
        }) {
            if recordingSession.canShowActiveActivity {
                HikingRecordingView(session: recordingSession, onClose: { showsRecording = false })
                    .environment(\.recordingCloudRetry, { await dependencies.lifecycle.retryCloudValidation() })
            } else {
                NavigationStack {
                    ContentUnavailableView("当前活动已绑定原账号", systemImage: "lock",
                                           description: Text("请登录开始这次徒步时的账号，继续或结束记录。"))
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("关闭") { showsRecording = false }
                            }
                        }
                }
            }
        }
        .sheet(isPresented: $showsAccountAccess, onDismiss: finishAccountAccess) {
            NavigationStack {
                AccountAccessView(dependencies: dependencies)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { showsAccountAccess = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $showsDeviceAccountUpgradeSheet, onDismiss: finishAccountAccess) {
            NavigationStack {
                LoginView(viewModel: upgradeLoginViewModel)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(L10n.text("common.close", fallback: "关闭")) {
                                showsDeviceAccountUpgradeSheet = false
                            }
                        }
                    }
            }
        }
        .overlay(alignment:.top) { if scenePhase == .active { NoticeOverlay() } }
        .task(id:NoticeWake(owner:formalOwner,login:session?.signedInAt,ready:identityReady,
                            phase:scenePhase,online:cloudReady,reachable:!isOffline)) {
            guard identityReady else { return }
            await notices.bind(api:destinationAPI, session:session,online:cloudReady && !isOffline,active:scenePhase == .active)
        }
        .onChange(of: showsRecording,initial:true) { _, active in notices.recording = active }
        .onChange(of: notices.inboxTap, initial: true) { _, _ in openInboxIfPossible() }
        .onChange(of: canShowInbox) { _, ready in if ready { openInboxIfPossible() } }
        .task(id: shouldMountHome) {
            guard shouldMountHome else { return }
            // Let the launch notification claim the first tab before constructing MKMapView.
            await Task.yield()
            guard !Task.isCancelled, shouldMountHome else { return }
            homeMounted = true
        }
        .onChange(of: notices.link,initial:true) { _, _ in openNotificationIfPossible() }
        .onChange(of: canOpenNotification) { _, ready in if ready { openNotificationIfPossible() } }
        .onChange(of: chatRuntime.badge) { _, _ in notices.current?.changeHint() }
        .environment(\.hikingActivityCloudSync, hikingCloud)
        .environment(importInbox)
        .environment(\.destinationAPI, destinationAPI)
        .environment(testRuntime ?? chatRuntime)
        .environmentObject(recordingSession)
        .environment(\.placeOpenRecording, { showsRecording = true })
        .task(id: HikingSyncWake(active: scenePhase == .active, reachable: cloudReady,
                                 accountID: planningActions.api?.accountID)) {
            let account = planningActions.api?.accountID
            if chatRuntime.destinationAPI.accountID != account {
                if let previous = chatRuntime.destinationAPI.accountID {
                    AvatarTransfer.clearDraft(server: chatRuntime.destinationAPI.baseURL, owner: previous)
                }
                AvatarImages.clear()
                chatRuntime.stop(logout: true)
                chatRuntime = ChatRuntime(api: dependencies.makeDestinationAPI(account))
            }
            if scenePhase == .active, account != nil {
                if notices.inboxTap != nil { chatRuntime.prepareForInbox() }
                // A restored formal account may read unexpired local data while launch validation is offline.
                await chatRuntime.start(localOnly: !cloudReady)
            } else if scenePhase == .background {
                chatRuntime.stop()
            }
        }
        .environment(\.hikingPlanningActions, planningActions)
        .task(id: AdminAccessCheck(accountID: cloudOwner, active: scenePhase == .active, retry: permissionRetry)) {
            guard scenePhase == .active else { return }
            if adminAccountID != cloudOwner {
                adminAccountID = nil
                adminCapabilities = []
            }
            guard let account = cloudOwner else { return }
            let allowed: [String]
            do {
                allowed = try await destinationAPI.capabilities()
            } catch {
                guard !Task.isCancelled else { return }
                adminAccountID = account
                adminCapabilities = []
                failedPermissionAccountID = account
                return
            }
            guard !Task.isCancelled else { return }
            failedPermissionAccountID = nil
            adminAccountID = account
            adminCapabilities = allowed
        }
        .onChange(of: session?.accountID) { old, _ in
            HikingDiscoveryReader.shared.reset()
            HikingStorageManager.shared.stop()
            NotificationCenter.default.post(name: .hikingCacheDidClear, object: nil)
            failedPermissionAccountID = nil
            adminAccountID = nil
            adminCapabilities = []
            inbox = ChatInboxControls()
            management = DestinationManagementControls()
            librarySearch = ""
            HikingPublicationCoordinator.shared.stop()
            if let old {
                if let api = planningActions.api {
                    HikingPlanBriefingCache(server: api.baseURL, accountID: old).clear()
                    HikingHomePlanCache(server: api.baseURL, accountID: old).clear()
                }
                path = NavigationPath()
                showsRecording = false
                routeToApply = nil
                recordingSession.clearPreparedPlan()
            }
            openPlanAfterSigningIn()
        }
        .onChange(of: showsRecording) { _, opened in
            if opened { recordingSession.dismissLaunchRecovery() }
        }
        .task(id: canPresentRecovery) {
            guard canPresentRecovery else { return }
            // Allow an incoming file or launch URL to claim navigation first.
            await Task.yield()
            guard !Task.isCancelled, canPresentRecovery, recordingSession.consumeLaunchRecovery() else { return }
            showsRecording = true
        }
    }

    private var sessionRoot: some View {
        primaryStack
        .onChange(of: isOffline) { wasOffline, offline in
            guard wasOffline, !offline, scenePhase == .active else { return }
            NotificationCenter.default.post(name: .hikingPreviewNetworkRestored, object: nil)
        }
        .onChange(of: recordingSession.phase) { _, phase in
            if phase != .ready { HikingImagePipeline.shared.stopPrefetch() }
        }
        .task(id: activityOwner) {
            await bindRecordingOwner()
        }
        .task {
            hikingNetwork.start()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            Task { await dependencies.sessionStore.restoreIfNeeded() }
        }
        .task(id: LaunchWake(phase: scenePhase, reachable: hikingNetwork.hasEvaluatedPath ? hikingNetwork.isSatisfied : nil)) {
            guard scenePhase == .active, hikingNetwork.hasEvaluatedPath, hikingNetwork.isSatisfied else { return }
            var resumed = true
            repeat {
                await HikingCatalogSync.shared.refresh(api: destinationAPI)
                await HikingCatalogSync.shared.syncLocalCatalog(server: destinationAPI.baseURL, force: resumed)
                resumed = false
                do { try await Task.sleep(for: .seconds(Int.random(in: 90...150))) } catch { return }
            } while !Task.isCancelled
        }
        .task(id: LaunchWake(phase: scenePhase, reachable: hikingNetwork.hasEvaluatedPath ? hikingNetwork.isSatisfied : nil)) {
            if scenePhase == .background {
                dependencies.lifecycle.suspendValidation()
                return
            }
            await dependencies.lifecycle.bootstrapLaunchAfterNetworkEvaluation(
                networkHasEvaluated: hikingNetwork.hasEvaluatedPath,
                networkSatisfied: hikingNetwork.isSatisfied
            )
        }
        .task(id: HikingSyncWake(active: scenePhase == .active, reachable: cloudReady,
                                  accountID: boundOwner?.accountID)) {
            guard scenePhase == .active, cloudOwner != nil, boundOwner == activityOwner else {
                HikingPublicationCoordinator.shared.stop()
                return
            }
            hikingCloud.retry()
            HikingPublicationCoordinator.shared.wake(api: destinationAPI, cloud: hikingCloud, session: recordingSession)
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                hikingCloud.wake()
                HikingPublicationCoordinator.shared.wake(api: destinationAPI, cloud: hikingCloud, session: recordingSession)
            }
        }
        .onOpenURL { url in
            if url.isFileURL, ["gpx", "kml", "kmz"].contains(url.pathExtension.lowercased()) {
                recordingSession.dismissLaunchRecovery()
                if importInbox.active {
                    importInbox.pending.append(url)
                    return
                }
                selectedTab = .settings
                path = NavigationPath([HikingGPXOpenRequest(url: url)])
                return
            }
            if let link = HikingPlanLink(url: url) {
                recordingSession.dismissLaunchRecovery()
                selectedTab = .healthHome
                path = NavigationPath([link])
                return
            }
            if let code = TeamInviteLink.code(from: url) {
                guard recordingSession.canShowActiveActivity else { return }
                recordingSession.liveInteraction.pendingInvite = code
                if showsRecording { return }
            } else if !RecordingActivityLink.matches(url) { return }
            selectedTab = .recording
            path = NavigationPath()
            pendingRecordingLink = true
            if showsAccountAccess || showsDeviceAccountUpgradeSheet {
                showsAccountAccess = false
                showsDeviceAccountUpgradeSheet = false
            } else {
                openPendingRecording()
            }
        }
        .onChange(of: session?.isDeviceAccount) { _, isDeviceAccount in
            if isDeviceAccount == false {
                showsDeviceAccountUpgradeSheet = false
                openPlanAfterSigningIn()
            }
        }
    }

    private func bindRecordingOwner() async {
        HikingImagePipeline.shared.isRecording = { [weak recordingSession] in recordingSession?.phase != .ready }
        guard identityReady, !Task.isCancelled else { return }
        let context = cloudOwner.flatMap(dependencies.makeHikingOSSContext)
        hikingCloud.resumePublication = { [weak cloud = hikingCloud, weak recording = recordingSession, api = destinationAPI] in
            guard let cloud, let recording else { return }
            await HikingPublicationCoordinator.shared.resumeAfterTransfer(api: api, cloud: cloud, session: recording)
        }
        hikingCloud.bind(context, recording: recordingSession, offlineOwner: context == nil ? formalOwner : nil)
        boundOwner = activityOwner
        let files = HikingGPXFiles.library(owner: formalOwner)
        recordingSession.historyImportIssues = []
        do {
            let entries = try await files.historyCandidates()
            try Task.checkCancellation()
            if let pending = try recordingSession.store?.remainingImports(entries), !pending.isEmpty {
                let issues = await recordingSession.addHistory(pending, files: files)
                if !Task.isCancelled { recordingSession.historyImportIssues = issues }
            }
        } catch {
            if !Task.isCancelled { recordingSession.historyImportIssues = [error.localizedDescription] }
        }
    }

    private struct AdminAccessCheck: Equatable {
        let accountID: Int64?
        let active: Bool
        let retry: Int
    }

    private struct LaunchWake: Equatable {
        let phase: ScenePhase
        let reachable: Bool?
    }

    private struct HikingSyncWake: Equatable {
        let active: Bool
        let reachable: Bool
        let accountID: Int64?
    }

    private struct HikingActivityOwner: Equatable {
        let accountID: Int64?
        let offlineOwner: Int64?
        let ready: Bool
    }

    private var showsInbox: Bool {
        selectedTab == .messages && planningActions.api?.accountID != nil && !chatRuntime.disabled
    }

    // Attach search to a sibling so switching tabs preserves the TabView's identity.
    @ViewBuilder private var tabSearch: some View {
        if selectedTab == .recording && showsLibrary {
            Color.clear.searchable(text: $librarySearch, prompt: "搜索线路")
        } else if showsInbox && inbox.searching {
            Color.clear.searchable(text: $inbox.search, isPresented: $inbox.searching, prompt: "搜索会话")
                .onChange(of: inbox.searching) { if !inbox.searching { inbox.search = "" } }
        }
    }

    @ToolbarContentBuilder private var tabToolbar: some ToolbarContent {
        if showsInbox && !inbox.searching {
            ChatInboxToolbar(inbox: inbox)
        }
    }

    private var tabContent: some View {
        TabView(selection: $selectedTab) {
            Tab(L10n.tr("home.title", fallback: "首页"), systemImage: "house", value: SupportRootTab.healthHome) {
                if homeMounted {
                    HikingHomeView(
                        recording: recordingSession,
                        destinationAPI: destinationAPI,
                        selectPublishedRoute: chooseRoute,
                        openRecording: { showsRecording = true },
                        session: session,
                        cloudReady: cloudReady,
                        onAccountEntryTap: { selectedTab = .settings },
                        detailTransition: homeTransition,
                        searching: $searchingHome,
                        openDetail: { path.append(HomeRoute(item: $0, zoom: $1)) }
                    )
                }
            }

            Tab("徒步记录", systemImage: "figure.hiking", value: SupportRootTab.recording) {
                HikingRecordingEntry(session: recordingSession, onOpen: { showsRecording = true },
                                     library: $showsLibrary, librarySearch: librarySearch,
                                     openPreview: { path.append($0) })
            }

            Tab("队伍", systemImage: "person.2.fill", value: SupportRootTab.teams) {
                #if DEBUG && targetEnvironment(simulator)
                TeamRunHost(runtime: $testRuntime, original: destinationAPI, actions: planningActions, open: { showsRecording = true })
                #else
                HikingTeamsView(api: planningActions.api ?? destinationAPI, openRecording: { showsRecording = true })
                    .id(formalOwner)
                #endif
            }

            Tab("消息", systemImage: "bubble.left.and.bubble.right", value: SupportRootTab.messages) {
                HikingMessagesView(controls: inbox, planning: planningActions, signIn: handleAccountEntryTap,
                                   validating: !isOffline && [.pending, .checking].contains(dependencies.lifecycle.authorization))
                    .toolbarVisibility(inbox.searching ? .hidden : .visible, for: .tabBar)
                    .id(session?.accountID)
            }
            .badge(messageBadge > 0 ? Text(messageBadge > 99 ? "99+" : String(messageBadge)) : nil)

            Tab(SecondCameraEditorL10n.Home.tabTitle, systemImage: "camera.fill", value: SupportRootTab.secondCamera) {
                SecondCameraHomeView()
            }

            Tab("我的", systemImage: "person.fill", value: SupportRootTab.settings) {
                HikingProfileHome(api: destinationAPI, formal: formalOwner != nil,
                                  localName: session?.accountLabel, cloudReady: cloudReady,
                                  offline: isOffline,
                                  cloudStatus: hikingCloud,
                                  recordingSession: recordingSession, openRecording: { showsRecording = true },
                                  selectRoute: chooseRoute, signIn: handleAccountEntryTap, canManage: allowedToManage)
                    .id(session?.accountID)
            }
        }
    }

    private var messageBadge: Int {
        // Prioritize the complete HK-18K local projection after a confirmed read.
        // A partial page cannot be used as the total for the whole account.
        guard (chatRuntime.hasMoreThreads || chatRuntime.inboxNeedsRepair),
              let service = notices.current, service.account == formalOwner, service.online,
              !service.counters["counter_rev"].text.isEmpty else { return chatRuntime.badge }
        return service.counters["chat_main"].integer
    }

    private var shouldMountHome: Bool {
        !homeMounted && identityReady && scenePhase == .active &&
            selectedTab == .healthHome && notices.inboxTap == nil
    }

    private var canShowInbox: Bool {
        identityReady && chatRuntime.destinationAPI.accountID == formalOwner &&
            !showsRecording && !showsAccountAccess && !showsDeviceAccountUpgradeSheet &&
            !pendingRecordingLink && !importInbox.active
    }

    private func openInboxIfPossible() {
        guard canShowInbox, let tap = notices.inboxTap else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            chatRuntime.prepareForInbox()
            inbox = ChatInboxControls()
            selectedTab = .messages
            path = NavigationPath()
            // Plain NavigationLink destinations are not represented in path.
            // Reset those as well, retaining the account-scoped ChatRuntime above.
            navigationRoot = tap
            notices.consumeInboxTap()
        }
    }

    private var canOpenNotification: Bool {
        scenePhase == .active && formalOwner != nil && boundOwner == activityOwner &&
            !showsRecording && !showsAccountAccess && !showsDeviceAccountUpgradeSheet && identityReady &&
            !importInbox.active && chatRuntime.destinationAPI.accountID == formalOwner
    }

    private func openNotificationIfPossible() {
        guard canOpenNotification, let link = notices.link, notices.current?.account == formalOwner else { return }
        notices.link = nil
        if link.kind == "chat", !link.anchor.isEmpty {
            notices.focus = link
            if notices.visibleRoom == link.target { return }
        } else { notices.focus = nil }
        inbox.searching = false
        inbox.category = "all"
        selectedTab = .messages
        path = NavigationPath([link])
    }

    private struct HomeRoute: Hashable {
        let item: HikingHomeDestination
        let zoom: Bool
    }

    @ViewBuilder
    private func homeDetail(_ destination: HomeRoute) -> some View {
        switch destination.item {
        case .place(let place):
            HikingDestinationDetailView(api: destinationAPI, initial: place, selectRoute: chooseRoute)
        case .nearby(let place):
            HikingDestinationRouteList(api: destinationAPI, destination: place, selectRoute: chooseRoute,
                                       filters: HikingDiscoveryRouteFilters(), nearby: true)
        case .route(let route):
            let page = HikingPublishedRouteView(api: destinationAPI, initial: route, selectRoute: chooseRoute)
            if destination.zoom {
                page.navigationTransition(.zoom(sourceID: destination.item.id, in: homeTransition))
            } else {
                page
            }
        case .favorites:
            HikingSavedRoutesView(api: destinationAPI, selectRoute: chooseRoute, showFavorites: true)
        }
    }

    private func chooseRoute(_ route: HikingPublishedRoute) {
        guard recordingSession.canShowActiveActivity else {
            showsRecording = true
            return
        }
        if recordingSession.canResume && recordingSession.publishedReference?.versionId != route.versionId {
            routeToApply = route
        } else {
            applyRoute(route)
        }
    }

    private func applyRoute(_ route: HikingPublishedRoute) {
        if recordingSession.selectPublishedReference(route) { showsRecording = true }
        else { routeSelectionError = true }
    }

    private func openPendingRecording() {
        guard pendingRecordingLink else { return }
        pendingRecordingLink = false
        showsRecording = true
    }

    private func finishAccountAccess() {
        if session?.isDeviceAccount != false { planningSignInLink = nil }
        openPendingRecording()
    }

    private func openPlanRecording(planID: String, versionID: String?, route: HikingPublishedRoute?) {
        guard let id = UUID(uuidString: planID) else { return }
        let version = versionID.flatMap(UUID.init(uuidString:))
        guard versionID == nil || version != nil,
              recordingSession.prepareForPlan(.init(planID: id, versionID: version), route: route) else {
            planRecordingError = true
            return
        }
        showsRecording = true
    }

    private func signInForPlanning() {
        signInForPlanning(from: nil)
    }

    private func signInForPlanning(from link: HikingPlanLink?) {
        planningSignInLink = link
        handleAccountEntryTap()
    }

    private func openPlanAfterSigningIn() {
        guard session?.isDeviceAccount == false, let link = planningSignInLink else { return }
        planningSignInLink = nil
        selectedTab = .healthHome
        path = NavigationPath([link])
    }

    private func handleAccountEntryTap() {
        guard let session else {
            showsAccountAccess = true
            return
        }
        if session.isDeviceAccount {
            showsDeviceAccountUpgradeSheet = true
        } else {
            path.append(AccountRoute.management)
        }
    }
}

private enum SupportRootTab: Hashable {
    case recording
    case healthHome
    case messages
    case teams
    case secondCamera
    case settings

    var title: String {
        switch self {
        case .healthHome, .secondCamera, .settings: ""
        case .recording: "徒步记录"
        case .messages: "消息"
        case .teams: ""
        }
    }
}

enum AccountRoute: Hashable {
    case destinations
    case settings
    case management
}

#if DEBUG && targetEnvironment(simulator)
private struct TeamRunHost: View {
    @Binding var runtime: ChatRuntime?
    let original: DestinationAPI
    var actions: HikingPlanningActions
    let open: () -> Void
    var body: some View {
        Group {
            if let runtime {
                HikingTeamsView(api: runtime.destinationAPI, openRecording: open)
                    .environment(runtime)
                    .environment(\.hikingPlanningActions, HikingPlanningActions(api:runtime.destinationAPI,start:actions.start))
                    .id(ObjectIdentifier(runtime))
            } else { ProgressView() }
        }.task {
            var current = ""
            while !Task.isCancelled {
                let next = (try? String(contentsOfFile:"/private/tmp/hkteam1317/actor", encoding:.utf8)) ?? "1"
                if current != next {
                    current = next
                    let api = DestinationAPI(baseURL:URL(string:"https://teams-run.invalid")!, accountID:next.hasPrefix("2") ? 2 : 1,tokens:original.tokens)
                    runtime = ChatRuntime(api:api)
                }
                try? await Task.sleep(for:.milliseconds(400))
            }
        }
    }
}
#endif
