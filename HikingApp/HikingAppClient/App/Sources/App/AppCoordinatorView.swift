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
        SupportMainCoordinatorView(session: preparedSession, offlineAccountID: lifecycle.offlineAccountID,
                                   identityReady: preparedSession != nil || lifecycle.sessionState == .signedOut,
                                   dependencies: dependencies)
    }

    private var preparedSession: UserSession? {
        guard case let .signedIn(session) = lifecycle.sessionState,
              lifecycle.preparedAccountID == session.accountID else { return nil }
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
            if lifecycle.preparedAccountID == session.accountID {
                ProgressView().task { dismiss() }
            } else {
                AppLaunchScreenView()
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
    let offlineAccountID: Int64?
    let identityReady: Bool
    let dependencies: AppCoordinatorDependencies

    @StateObject private var accountViewModel: AccountManagementViewModel
    @StateObject private var upgradeLoginViewModel: LoginViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var adminAccountID: Int64?
    @State private var adminCapabilities: [String] = []
    @State private var failedPermissionAccountID: Int64?
    @State private var chatRuntime: ChatRuntime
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
    private var allowedToManage: Bool { adminAccountID == session?.accountID && adminCapabilities.contains("view") }
    private var localOfflineOwner: Int64? { hikingNetwork.isSatisfied ? nil : offlineAccountID }

    @StateObject private var hikingCloud = HikingActivityCloudSync()
    @StateObject private var hikingNetwork = NetworkPathMonitor()
    @State private var showsDeviceAccountUpgradeSheet = false
    @State private var importInbox = HikingImportInbox()
    @State private var selectedTab: SupportRootTab = .healthHome
    @StateObject private var recordingSession = HikingRecordingSession(backgroundWrites: true)
    @State private var boundOwner: HikingActivityOwner?
    @State private var offlineIdentityChecked = false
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
        HikingActivityOwner(accountID: session?.accountID, offlineOwner: localOfflineOwner)
    }

    private var canPresentRecovery: Bool {
        guard scenePhase == .active, hikingNetwork.hasEvaluatedPath, boundOwner == activityOwner,
              identityReady || (!hikingNetwork.isSatisfied && offlineIdentityChecked) else { return false }
        return !showsRecording && !showsAccountAccess && !showsDeviceAccountUpgradeSheet &&
            !pendingRecordingLink && !planRecordingError && !routeSelectionError &&
            routeToApply == nil && selectedTab == .healthHome && path.isEmpty && !searchingHome
    }

    init(session: UserSession?, offlineAccountID: Int64? = nil, identityReady: Bool, dependencies: AppCoordinatorDependencies) {
        _chatRuntime = State(initialValue: ChatRuntime(api: dependencies.makeDestinationAPI(
            session?.isDeviceAccount == false ? session?.accountID : nil)))
        self.session = session
        self.offlineAccountID = offlineAccountID
        self.identityReady = identityReady
        self.dependencies = dependencies
        _accountViewModel = StateObject(wrappedValue: dependencies.makeAccountManagementViewModel())
        _upgradeLoginViewModel = StateObject(wrappedValue: dependencies.makeLoginViewModel())
    }

    var body: some View {
        // The tab bar belongs to the root screen and moves with it on every push.
        NavigationStack(path: $path) {
            tabContent
                .background { tabSearch }
                .onChange(of: selectedTab) { searchingHome = false }
                .toolbar { tabToolbar }
                .navigationTitle(selectedTab.title)
                .navigationBarTitleDisplayMode(selectedTab == .messages ? .large : .inline)
                .toolbarVisibility(selectedTab.title.isEmpty ? .hidden : .visible, for: .navigationBar)
                .navigationDestination(for: HomeRoute.self) { item in
                    homeDetail(item)
                        .toolbarVisibility(.visible, for: .navigationBar)
                        .navigationBarTitleDisplayMode(.inline)
                }
                .navigationDestination(for: ChatInboxDestination.self) { page in
                    switch page {
                    case .contacts: ChatContacts()
                    case .discovery: ChatRoomDiscovery()
                    case .requests: ChatMessageRequests()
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
                        SettingsView(accountManagementViewModel: accountViewModel, session: session,
                                     onAccountEntryTap: handleAccountEntryTap,
                                     retryManagementPermissions: failedPermissionAccountID != nil && failedPermissionAccountID == session?.accountID
                                         ? { permissionRetry += 1 } : nil)
                            .toolbarVisibility(.visible, for: .navigationBar)
                    case .management:
                        if let session {
                            AccountManagementView(viewModel: accountViewModel, session: session)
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
        .environment(\.hikingActivityCloudSync, hikingCloud)
        .environment(importInbox)
        .environment(\.destinationAPI, destinationAPI)
        .environment(chatRuntime)
        .environmentObject(recordingSession)
        .environment(\.placeOpenRecording, { showsRecording = true })
        .task(id: HikingSyncWake(active: scenePhase == .active, reachable: hikingNetwork.isSatisfied,
                                 accountID: planningActions.api?.accountID)) {
            let account = planningActions.api?.accountID
            if chatRuntime.destinationAPI.accountID != account {
                if let previous = chatRuntime.destinationAPI.accountID { AvatarTransfer.clearDraft(owner: previous) }
                AvatarImages.clear()
                chatRuntime.stop(logout: true)
                chatRuntime = ChatRuntime(api: dependencies.makeDestinationAPI(account))
            }
            if scenePhase == .active, account != nil {
                await chatRuntime.start()
            } else if scenePhase == .background {
                chatRuntime.stop()
            }
        }
        .environment(\.hikingPlanningActions, planningActions)
        .task(id: AdminAccessCheck(accountID: session?.accountID, active: scenePhase == .active, retry: permissionRetry)) {
            guard scenePhase == .active else { return }
            if adminAccountID != session?.accountID {
                adminAccountID = nil
                adminCapabilities = []
            }
            guard let account = session?.accountID else { return }
            let allowed: [String]
            do {
                allowed = try await destinationAPI.capabilities()
            } catch {
                guard !Task.isCancelled else { return }
                adminAccountID = account
                adminCapabilities = []
                failedPermissionAccountID = account
                if selectedTab == .management {
                    path = NavigationPath()
                    selectedTab = .settings
                }
                return
            }
            guard !Task.isCancelled else { return }
            failedPermissionAccountID = nil
            if selectedTab == .management, allowedToManage, !allowed.contains("view") {
                path = NavigationPath()
                selectedTab = .healthHome
            }
            adminAccountID = account
            adminCapabilities = allowed
        }
        .onChange(of: session?.accountID) { old, _ in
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
                if selectedTab == .management { selectedTab = .healthHome }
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
        .task(id: activityOwner) {
            guard !Task.isCancelled else { return }
            let context = session.flatMap { dependencies.makeHikingOSSContext($0.accountID) }
            hikingCloud.resumePublication = { [weak cloud = hikingCloud, weak recording = recordingSession, api = destinationAPI] in
                guard let cloud, let recording else { return }
                await HikingPublicationCoordinator.shared.resumeAfterTransfer(api: api, cloud: cloud, session: recording)
            }
            hikingCloud.bind(context, recording: recordingSession, offlineOwner: localOfflineOwner)
            boundOwner = activityOwner
            let files = HikingGPXFiles.library(owner: context?.accountID ?? localOfflineOwner)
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
        .task {
            hikingNetwork.start()
        }
        .task(id: hikingNetwork.hasEvaluatedPath ? hikingNetwork.isSatisfied : nil) {
            guard hikingNetwork.hasEvaluatedPath,
                  case .loading = dependencies.lifecycle.sessionState else { return }
            offlineIdentityChecked = false
            await dependencies.lifecycle.bootstrapLaunchAfterNetworkEvaluation(
                networkHasEvaluated: hikingNetwork.hasEvaluatedPath,
                networkSatisfied: hikingNetwork.isSatisfied
            )
            if !Task.isCancelled && !hikingNetwork.isSatisfied { offlineIdentityChecked = true }
        }
        .task(id: HikingSyncWake(active: scenePhase == .active, reachable: hikingNetwork.isSatisfied,
                                  accountID: session?.accountID)) {
            guard scenePhase == .active, hikingNetwork.isSatisfied, session?.accountID != nil else {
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

    private struct AdminAccessCheck: Equatable {
        let accountID: Int64?
        let active: Bool
        let retry: Int
    }

    private struct HikingSyncWake: Equatable {
        let active: Bool
        let reachable: Bool
        let accountID: Int64?
    }

    private struct HikingActivityOwner: Equatable {
        let accountID: Int64?
        let offlineOwner: Int64?
    }

    private var showsInbox: Bool {
        selectedTab == .messages && planningActions.api?.accountID != nil && !chatRuntime.disabled
    }

    // Attach search to a sibling so switching tabs preserves the TabView's identity.
    @ViewBuilder private var tabSearch: some View {
        if selectedTab == .recording && showsLibrary {
            Color.clear.searchable(text: $librarySearch, prompt: "搜索线路")
        } else if showsInbox {
            Color.clear.searchable(text: $inbox.search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索会话")
        } else if selectedTab == .management && allowedToManage {
            Color.clear.searchable(text: $management.query, prompt: "目的地或别名")
        }
    }

    @ToolbarContentBuilder private var tabToolbar: some ToolbarContent {
        if showsInbox {
            ToolbarItem(placement: .topBarTrailing) { ChatInboxMenu(controls: inbox) }
        } else if selectedTab == .management && allowedToManage {
            DestinationManagementToolbar(api: destinationAPI, capabilities: adminCapabilities, controls: management)
        }
    }

    private var tabContent: some View {
        TabView(selection: $selectedTab) {
            Tab(L10n.tr("home.title", fallback: "首页"), systemImage: "house", value: SupportRootTab.healthHome) {
                HikingHomeView(
                    recording: recordingSession,
                    destinationAPI: destinationAPI,
                    selectPublishedRoute: chooseRoute,
                    openRecording: { showsRecording = true },
                    session: session,
                    offlineAccountID: localOfflineOwner,
                    onAccountEntryTap: { selectedTab = .settings },
                    detailTransition: homeTransition,
                    searching: $searchingHome,
                    openDetail: { path.append(HomeRoute(item: $0, zoom: $1)) }
                )
            }

            Tab("徒步记录", systemImage: "figure.hiking", value: SupportRootTab.recording) {
                HikingRecordingEntry(session: recordingSession, onOpen: { showsRecording = true },
                                     library: $showsLibrary, librarySearch: librarySearch,
                                     openPreview: { path.append($0) })
            }

            Tab("消息", systemImage: "bubble.left.and.bubble.right", value: SupportRootTab.messages) {
                HikingMessagesView(controls: inbox, planning: planningActions, signIn: handleAccountEntryTap)
                    .id(session?.accountID)
            }
            .badge(chatRuntime.badge)

            if allowedToManage {
                Tab("地点管理", systemImage: "map", value: SupportRootTab.management) {
                    HikingDestinationManagementView(api: destinationAPI, capabilities: adminCapabilities, controls: management)
                }
            }

            Tab("我的", systemImage: "person.fill", value: SupportRootTab.settings) {
                HikingProfileHome(api: destinationAPI, formal: session?.isDeviceAccount == false,
                                  recordingSession: recordingSession, openRecording: { showsRecording = true },
                                  selectRoute: chooseRoute, signIn: handleAccountEntryTap)
                    .id(session?.accountID)
            }
        }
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
    case management
    case settings

    var title: String {
        switch self {
        case .healthHome, .settings: ""
        case .recording: "徒步记录"
        case .messages: "消息"
        case .management: "目的地管理"
        }
    }
}

enum AccountRoute: Hashable {
    case settings
    case management
}
