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
    @State private var paths: [SupportRootTab: NavigationPath] = [:]

    private func navigationPath(for tab: SupportRootTab) -> Binding<NavigationPath> {
        Binding(get: { paths[tab] ?? NavigationPath() }, set: { paths[tab] = $0 })
    }

    private var activityOwner: HikingActivityOwner {
        HikingActivityOwner(accountID: session?.accountID, offlineOwner: localOfflineOwner)
    }

    private var canPresentRecovery: Bool {
        guard scenePhase == .active, hikingNetwork.hasEvaluatedPath, boundOwner == activityOwner,
              identityReady || (!hikingNetwork.isSatisfied && offlineIdentityChecked) else { return false }
        return !showsRecording && !showsAccountAccess && !showsDeviceAccountUpgradeSheet &&
            !pendingRecordingLink && !planRecordingError && !routeSelectionError &&
            routeToApply == nil && selectedTab == .healthHome && paths[.healthHome, default: NavigationPath()].isEmpty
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
        TabView(selection: $selectedTab) {
            tabStack(.healthHome) {
                HikingHomeView(
                    recording: recordingSession,
                    destinationAPI: destinationAPI,
                    selectPublishedRoute: chooseRoute,
                    openRecording: { showsRecording = true },
                    session: session,
                    offlineAccountID: localOfflineOwner,
                    onAccountEntryTap: handleAccountEntryTap
                )
            }
            .tabItem { Label(L10n.tr("home.title", fallback: "首页"), systemImage: "house") }
            .tag(SupportRootTab.healthHome)

            tabStack(.recording) {
                HikingRecordingEntry(session: recordingSession) { showsRecording = true }
                    .navigationTitle("徒步记录")
                    .navigationDestination(for: HikingGPXOpenRequest.self) { request in
                        HikingGPXLibraryView(session: recordingSession, onOpenRecording: { showsRecording = true }, initialURL: request.url)
                    }
            }
            .tabItem { Label("徒步记录", systemImage: "figure.hiking") }
            .tag(SupportRootTab.recording)

            tabStack(.messages) {
                HikingMessagesView(planning: planningActions, signIn: handleAccountEntryTap)
                    .id(session?.accountID)
            }
            .tabItem { Label("消息", systemImage: "bubble.left.and.bubble.right") }
            .badge(chatRuntime.badge)
            .tag(SupportRootTab.messages)

            if allowedToManage {
                tabStack(.management) {
                    HikingDestinationManagementView(api: destinationAPI, capabilities: adminCapabilities)
                }
                .tabItem { Label("地点管理", systemImage: "map") }
                .tag(SupportRootTab.management)
            }

            tabStack(.settings) {
                SettingsView(accountManagementViewModel: accountViewModel, session: session,
                             onAccountEntryTap: handleAccountEntryTap,
                             retryManagementPermissions: failedPermissionAccountID != nil && failedPermissionAccountID == session?.accountID
                                 ? { permissionRetry += 1 } : nil)
            }
            .tabItem { Label(L10n.tr("tab.settings", fallback: "设置"), systemImage: "gearshape.fill") }
            .tag(SupportRootTab.settings)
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
        .fullScreenCover(isPresented: $showsRecording, onDismiss: recordingSession.clearPreparedPlan) {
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
                paths[.management] = nil
                if selectedTab == .management { selectedTab = .settings }
                return
            }
            guard !Task.isCancelled else { return }
            failedPermissionAccountID = nil
            if allowedToManage && !allowed.contains("view") {
                paths[.management] = nil
                if selectedTab == .management { selectedTab = .healthHome }
            }
            adminAccountID = account
            adminCapabilities = allowed
        }
        .onChange(of: session?.accountID) { old, new in
            if old != new { HikingPublicationCoordinator.shared.stop() }
            if old != new && old != nil {
                if let old, let api = planningActions.api {
                    HikingPlanBriefingCache(server: api.baseURL, accountID: old).clear()
                    HikingHomePlanCache(server: api.baseURL, accountID: old).clear()
                }
                paths = [:]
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
            hikingCloud.bind(context, recording: recordingSession, offlineOwner: localOfflineOwner)
            boundOwner = activityOwner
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
        .onChange(of: hikingCloud.isWorking) { _, working in
            guard !working, let account = session?.accountID, hikingCloud.accountID == account else { return }
            Task {
                await HikingPublicationCoordinator.shared.resumeAfterTransfer(
                    api: destinationAPI, cloud: hikingCloud, session: recordingSession)
            }
        }
        .onOpenURL { url in
            if url.isFileURL, ["gpx", "kml", "kmz"].contains(url.pathExtension.lowercased()) {
                recordingSession.dismissLaunchRecovery()
                selectedTab = .recording
                paths[.recording] = NavigationPath()
                paths[.recording, default: NavigationPath()].append(HikingGPXOpenRequest(url: url))
                return
            }
            if let link = HikingPlanLink(url: url) {
                recordingSession.dismissLaunchRecovery()
                selectedTab = .healthHome
                paths[.healthHome] = nil
                paths[.healthHome, default: NavigationPath()].append(link)
                return
            }
            guard RecordingActivityLink.matches(url) else { return }
            selectedTab = .recording
            paths[.recording] = nil
            pendingRecordingLink = true
            if showsAccountAccess || showsDeviceAccountUpgradeSheet {
                showsAccountAccess = false
                showsDeviceAccountUpgradeSheet = false
            } else {
                openPendingRecording()
            }
        }
        .onChange(of: session?.isDeviceAccount) { isDeviceAccount in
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

    private func tabStack<Content: View>(_ tab: SupportRootTab, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack(path: navigationPath(for: tab)) {
            content()
                .navigationBarTitleDisplayMode(.inline)
                .navigationDestination(for: AccountRoute.self) { _ in
                    if let session {
                        AccountManagementView(viewModel: accountViewModel, session: session)
                            .toolbarVisibility(.visible, for: .navigationBar)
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
        paths[.healthHome] = NavigationPath()
        paths[.healthHome, default: NavigationPath()].append(link)
    }

    private func handleAccountEntryTap() {
        guard let session else {
            showsAccountAccess = true
            return
        }
        if session.isDeviceAccount {
            showsDeviceAccountUpgradeSheet = true
        } else {
            paths[selectedTab, default: NavigationPath()].append(AccountRoute.management)
        }
    }
}

private enum SupportRootTab: Hashable {
    case recording
    case healthHome
    case messages
    case management
    case settings
}

private enum AccountRoute: Hashable {
    case management
}
