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
            .onChange(of: FeedbackIdentity(localSession)) { previous, next in
                dependencies.notificationStore.resetForAccountChange(
                    preservingSignInSuccess: previous == nil && next != nil)
            }
    }

    private struct FeedbackIdentity: Equatable {
        let account: Int64
        let signedInAt: Date
        init?(_ session: UserSession?) {
            guard let session else { return nil }
            account = session.accountID
            signedInAt = session.signedInAt
        }
    }

    private var localSession: UserSession? {
        guard case let .signedIn(session) = lifecycle.sessionState else { return nil }
        return session
    }
}

/// Delay login's initial consent sheet until online. Keep an open form mounted across outages.
private struct AccountNetworkGate<Content: View>: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var monitor: NetworkPathMonitor
    @ViewBuilder let content: () -> Content
    @State private var hasOpened = false

    var body: some View {
        ZStack {
            if hasOpened || monitor.isSatisfied {
                content()
                    .onAppear { hasOpened = true }
                    .accessibilityHidden(!monitor.isSatisfied)
            }
            if !monitor.hasEvaluatedPath {
                ProgressView()
            } else if !monitor.isSatisfied {
                NetworkGateView(monitor: monitor)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && !monitor.isSatisfied {
                Task { await monitor.check(automatic: true) }
            }
        }
    }
}

private struct AccountAccessView: View {
    let dependencies: AppCoordinatorDependencies
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var lifecycle: AppLifecycleCoordinator

    init(dependencies: AppCoordinatorDependencies) {
        self.dependencies = dependencies
        _lifecycle = ObservedObject(wrappedValue: dependencies.lifecycle)
    }

    var body: some View {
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

    @Environment(\.appFeedback) private var feedback
    @StateObject private var upgradeLoginViewModel: LoginViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var refreshLifecycle = AppRefreshLifecycle()
    @State private var permissionWindow = RefreshWindow(seconds: 1800)
    @State private var teamWindow = RefreshWindow(seconds: 300)
    @State private var adminAccountID: Int64?
    @State private var adminCapabilities: [String] = []
    @State private var failedPermissionAccountID: Int64?
    @State private var notices = NoticeHub.shared
    @State private var chatRuntime: ChatRuntime
    @State private var retainedChatConnection = false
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
    @State private var checkedLaunchRecovery = false
    @State private var selectedTab: SupportRootTab = .healthHome
    @State private var teamOwner: Int64?
    @State private var createdTeams = [HikingPlan]()
    @State private var teamRefresh = UUID()
    private var showsTeamTab: Bool {
        formalOwner != nil && teamOwner == formalOwner && !createdTeams.isEmpty
    }
    @State private var previousTab: SupportRootTab = .healthHome
    // Give every visit fresh drawer state, including rapid re-entry during a transition.
    @State private var recordingVisit = UUID()
    private var sourceTab: SupportRootTab {
        let source = recordingVisible ? previousTab : selectedTab
        return source == .teams && !showsTeamTab ? .healthHome : source
    }
    private var recordingVisible: Bool { selectedTab == .recording }
    @StateObject private var recordingSession = HikingRecordingSession.shared
    @State private var boundOwner: HikingActivityOwner?
    @State private var pendingRecordingLink = false
    @State private var routeToApply: HikingPublishedRoute?
    @State private var planningSignInLink: HikingPlanLink?
    @State private var showsAccountAccess = false
    @State private var path = NavigationPath()
    @State private var searchingHome = false
    @Namespace private var homeTransition
    @State private var inbox = ChatInboxControls()
    @State private var profileControls = HikingProfileControls()
    @State private var management = DestinationManagementControls()

    private var activityOwner: HikingActivityOwner {
        HikingActivityOwner(accountID: cloudOwner, offlineOwner: localOfflineOwner, ready: identityReady)
    }

    private var canPresentRecovery: Bool {
        guard notices.inboxTap == nil, scenePhase == .active, boundOwner == activityOwner, identityReady else { return false }
        return !recordingVisible && !showsAccountAccess && !showsDeviceAccountUpgradeSheet &&
            !pendingRecordingLink &&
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
            .onChange(of: scenePhase, initial: true) { _, phase in
                // Banners follow actual interaction, even when network tasks stay alive.
                notices.active = phase == .active
                if phase == .background {
                    retainedChatConnection = false
                    chatRuntime.enterBackground()
                } else if phase == .active && !refreshLifecycle.active {
                    retainedChatConnection = chatRuntime.resumeConnections()
                }
                refreshLifecycle.update(phase)
            }
            .modifier(OfflineStatusInset(offline: isOffline && !showsAccountAccess && !showsDeviceAccountUpgradeSheet,
                                         recording: recordingVisible))
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                Task { await HikingCache.shared.memoryWarning() }
            }
    }

    private var sourceStack: some View {
        // The tab bar belongs to the root screen and moves with it on every push.
        NavigationStack(path: $path) {
            Group {
                if identityReady, chatRuntime.destinationAPI.accountID == formalOwner,
                   sourceTab == .messages || (boundOwner?.ready == true &&
                   (boundOwner?.accountID ?? boundOwner?.offlineOwner) == formalOwner) {
                    tabContent
                } else {
                    AppLaunchScreenView()
                }
            }
                .background { tabSearch }
                .onChange(of: sourceTab) { searchingHome = false; inbox.searching = false }
                .onChange(of: inbox.searching) { if !inbox.searching { inbox.search = "" } }
                .toolbar { tabToolbar }
                .toolbarBackground(sourceTab == .settings ? .hidden : .automatic, for: .navigationBar)
                .navigationTitle(sourceTab.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarVisibility(sourceTab == .settings || !sourceTab.title.isEmpty ? .visible : .hidden, for: .navigationBar)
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
                                     existing: preview.source.entry, onOpenRecording: openHiking)
                }
                .navigationDestination(for: HikingGPXOpenRequest.self) { request in
                    HikingGPXLibraryView(session: recordingSession, onOpenRecording: openHiking,
                                         initialURL: request.url)
                }
                .navigationDestination(for: AccountRoute.self) { route in
                    switch route {
                    case .settings:
                        SettingsView(session: session, api: destinationAPI, pendingCount: hikingCloud.pendingCount,
                                     onAccountEntryTap: handleAccountEntryTap,
                                     retryManagementPermissions: failedPermissionAccountID != nil && failedPermissionAccountID == session?.accountID
                                         ? { retryPermissions() } : nil)
                            .toolbarVisibility(.visible, for: .navigationBar)
                    case .destinations:
                        if allowedToManage {
                            HikingDestinationManagementView(api: destinationAPI, capabilities: adminCapabilities, controls: management)
                                .onAppear { retryPermissions() }
                                .navigationTitle(L10n.ui("目的地管理"))
                                .toolbarVisibility(.visible, for: .navigationBar)
                                .searchable(text: $management.query, prompt: L10n.ui("目的地或别名"))
                                .toolbar {
                                    DestinationManagementToolbar(api: destinationAPI, capabilities: adminCapabilities, controls: management)
                                }
                        } else {
                            ContentUnavailableView(L10n.ui("暂时无法管理地点"), systemImage: "lock")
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
    }

    private var primaryStack: some View {
        sourceStack
            .recordingTab(active: recordingVisible) {
                recordingPage(onClose: closeHiking)
                    .id(recordingVisit)
            }
            .onChange(of: recordingVisible) { _, active in
                if !active { resetRecordingPresentation() }
            }
        .id(navigationRoot)
        .alert(L10n.ui("需要重新登录"), isPresented: Binding(
            get: { dependencies.lifecycle.invalidationMessage != nil && !recordingVisible && !showsAccountAccess && !showsDeviceAccountUpgradeSheet },
            set: { if !$0 { dependencies.lifecycle.dismissInvalidationMessage() } }
        )) {
            Button(L10n.ui("重新登录")) { showsAccountAccess = true }
            Button(L10n.ui("稍后"), role: .cancel) {}
        } message: {
            Text((dependencies.lifecycle.invalidationMessage ?? "") + L10n.ui(" 未同步的记录保留在本机，登录原账号后可继续。"))
        }
        .alert(L10n.ui("将线路用于当前徒步？"), isPresented: Binding(
            get: { routeToApply != nil }, set: { if !$0 { routeToApply = nil } }
        ), presenting: routeToApply) { route in
            Button(L10n.ui("使用这条线路")) { applyRoute(route) }
            Button(L10n.ui("取消"), role: .cancel) {}
        } message: { route in
            Text(L10n.ui("当前徒步将参考「{1}」。已经记录的轨迹会保留。", "\(route.title)"))
        }
        .sheet(isPresented: $showsAccountAccess, onDismiss: finishAccountAccess) {
            NavigationStack {
                AccountNetworkGate(monitor: hikingNetwork) {
                    AccountAccessView(dependencies: dependencies)
                }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(L10n.ui("关闭"), systemImage: "xmark") { showsAccountAccess = false }.labelStyle(.iconOnly)
                        }
                    }
            }
        }
        .sheet(isPresented: $showsDeviceAccountUpgradeSheet, onDismiss: finishAccountAccess) {
            NavigationStack {
                AccountNetworkGate(monitor: hikingNetwork) {
                    LoginView(viewModel: upgradeLoginViewModel)
                }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(L10n.text("common.close", fallback: "关闭"), systemImage: "xmark") {
                                showsDeviceAccountUpgradeSheet = false
                            }.labelStyle(.iconOnly)
                        }
                    }
            }
        }
        .task(id: NoticeWake(owner: formalOwner, login: session?.signedInAt, ready: identityReady,
                             foreground: refreshLifecycle.active, online: cloudReady, reachable: !isOffline)) {
            guard identityReady, !Task.isCancelled else { return }
            let retained = retainedChatConnection && chatRuntime.connected &&
                chatRuntime.destinationAPI.accountID == formalOwner
            retainedChatConnection = false
            await notices.bind(api: destinationAPI, session: session, online: cloudReady && !isOffline,
                               foreground: refreshLifecycle.active, retainedConnection: retained)
        }
        .onChange(of: recordingVisible,initial:true) { _, active in notices.recording = active }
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
        .environment(chatRuntime)
        .environmentObject(recordingSession)
        .environment(\.placeOpenRecording, openHiking)
        .task(id: HikingSyncWake(active: refreshLifecycle.active, reachable: cloudReady,
                                 accountID: planningActions.api?.accountID)) {
            guard !Task.isCancelled else { return }
            let account = planningActions.api?.accountID
            if chatRuntime.destinationAPI.accountID != account {
                if let previous = chatRuntime.destinationAPI.accountID {
                    AvatarTransfer.clearDraft(server: chatRuntime.destinationAPI.baseURL, owner: previous)
                }
                AvatarImages.clear()
                chatRuntime.stop(logout: true)
                chatRuntime = ChatRuntime(api: dependencies.makeDestinationAPI(account))
            }
            if refreshLifecycle.active, account != nil {
                if notices.inboxTap != nil { chatRuntime.prepareForInbox() }
                // A restored formal account may read unexpired local data while launch validation is offline.
                await chatRuntime.start(localOnly: !cloudReady)
            } else if !refreshLifecycle.active {
                chatRuntime.enterBackground()
            }
        }
        .task(id: TeamWake(owner: chatRuntime.destinationAPI.accountID, active: refreshLifecycle.active,
                           online: cloudReady && !isOffline && !chatRuntime.offline, refresh: ChatDiagnostics.shared.wake)) {
            guard refreshLifecycle.active, cloudReady, !isOffline, !chatRuntime.offline,
                  let owner = formalOwner, owner == chatRuntime.destinationAPI.accountID else { return }
            await ChatDiagnostics.shared.deliver(chatRuntime.api)
        }
        .environment(\.hikingPlanningActions, planningActions)
        .onReceive(NotificationCenter.default.publisher(for: .createdTeamsChanged)) { _ in
            PlazaCalendar.shared.invalidate()
            teamWindow.invalidate()
            teamRefresh = UUID()
        }
        .task(id: TeamWake(owner: formalOwner, active: refreshLifecycle.active,
                           online: cloudReady && !isOffline, refresh: teamRefresh)) {
            await refreshCreatedTeams(revision: teamRefresh)
        }
        .onChange(of: showsTeamTab) { _, visible in
            guard !visible else { return }
            if selectedTab == .teams || (recordingVisible && previousTab == .teams) {
                path = NavigationPath()
                if selectedTab == .teams { selectedTab = .healthHome }
                previousTab = .healthHome
            }
        }
        .task(id: AdminAccessCheck(accountID: cloudOwner, active: refreshLifecycle.active, retry: permissionRetry)) {
            guard !Task.isCancelled else { return }
            if adminAccountID != cloudOwner {
                permissionWindow.invalidate()
                adminAccountID = nil
                adminCapabilities = []
            }
            guard refreshLifecycle.active, let account = cloudOwner,
                  permissionWindow.remaining() == 0 else { return }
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
            permissionWindow.recordSuccess()
        }
        .onChange(of: session?.signedInAt) { _, _ in
            PlazaCalendar.shared.invalidate()
            teamWindow.invalidate()
            teamRefresh = UUID()
            retryPermissions()
        }
        .onChange(of: session?.accountID) { old, _ in
            HikingDiscoveryReader.shared.reset()
            HikingStorageManager.shared.stop()
            NotificationCenter.default.post(name: .hikingCacheDidClear, object: nil)
            failedPermissionAccountID = nil
            adminAccountID = nil
            adminCapabilities = []
            inbox = ChatInboxControls()
            profileControls = HikingProfileControls()
            management = DestinationManagementControls()
            HikingPublicationCoordinator.shared.stop()
            if let old {
                if let api = planningActions.api {
                    HikingPlanBriefingCache(server: api.baseURL, accountID: old).clear()
                    HikingHomePlanCache(server: api.baseURL, accountID: old).clear()
                }
                path = NavigationPath()
                if selectedTab == .recording { selectedTab = previousTab }
                routeToApply = nil
                recordingSession.clearPreparedPlan()
            }
            openPlanAfterSigningIn()
        }
        .onChange(of: recordingVisible) { _, opened in
            if opened { recordingSession.dismissLaunchRecovery() }
        }
        .task(id: canPresentRecovery) {
            guard canPresentRecovery else { return }
            // Allow an incoming file or launch URL to claim navigation first.
            await Task.yield()
            guard !Task.isCancelled, canPresentRecovery else { return }
            if recordingSession.consumeLaunchRecovery() { openHiking() }
            checkedLaunchRecovery = true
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
        .task(id: launchWake) {
            guard refreshLifecycle.active, hikingNetwork.hasEvaluatedPath, hikingNetwork.isSatisfied else { return }
            repeat {
                await HikingCatalogSync.shared.refresh(api: destinationAPI)
                do { try await Task.sleep(for: .seconds(Int.random(in: 90...150))) } catch { return }
            } while !Task.isCancelled
        }
        .task(id: launchWake) {
            guard !Task.isCancelled else { return }
            if !refreshLifecycle.active {
                dependencies.lifecycle.suspendValidation()
                return
            }
            await dependencies.lifecycle.bootstrapLaunchAfterNetworkEvaluation(
                networkHasEvaluated: hikingNetwork.hasEvaluatedPath,
                networkSatisfied: hikingNetwork.isSatisfied
            )
        }
        .task(id: HikingSyncWake(active: refreshLifecycle.active, reachable: cloudReady,
                                  accountID: boundOwner?.accountID)) {
            guard refreshLifecycle.active, cloudOwner != nil, boundOwner == activityOwner else {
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
            if GoogleLogin.handle(url) { return }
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
            } else if !RecordingActivityLink.matches(url) { return }
            guard !recordingVisible else { return }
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

    private func retryPermissions() {
        permissionWindow.invalidate()
        permissionRetry += 1
    }

    private struct AdminAccessCheck: Equatable {
        let accountID: Int64?
        let active: Bool
        let retry: Int
    }

    private struct TeamWake: Equatable {
        let owner: Int64?
        let active: Bool
        let online: Bool
        let refresh: UUID
    }

    private var nextTeamDeadline: Date? {
        createdTeams.compactMap { $0.lifecycle == "scheduled" ? $0.meetAt : $0.endsEta }.min()
    }

    private func refreshCreatedTeams(revision: UUID) async {
        guard !Task.isCancelled else { return }
        if teamOwner != formalOwner {
            teamWindow.invalidate()
            createdTeams = []
            teamOwner = nil
        }
        let online = cloudReady && !isOffline
        if !online { teamWindow.invalidate() }
        guard let owner = formalOwner, let api = planningActions.api,
              refreshLifecycle.active else { return }
        while !Task.isCancelled {
            // Check the old deadline before filtering out a team that may now be confirmed.
            let due = teamWindow.remaining(until: nextTeamDeadline) == 0
            let fetched = online && due ? try? await api.createdTeams() : nil
            guard !Task.isCancelled, revision == teamRefresh, formalOwner == owner else { return }
            let now = Date()
            if fetched != nil {
                teamWindow.recordSuccess(at: now)
            } else if due {
                teamWindow.invalidate()
            }
            createdTeams = TeamSchedule.activeCreatedTeams(fetched ?? createdTeams, now: now)
            teamOwner = owner
            let remaining = teamWindow.remaining(at: now, until: nextTeamDeadline)
            let retry = min(nextTeamDeadline?.timeIntervalSince(now) ?? 60, 60)
            let interval = remaining > 0 ? remaining : retry
            do { try await Task.sleep(for: .seconds(max(1, interval))) }
            catch { return }
        }
    }

    private var launchWake: LaunchWake {
        LaunchWake(active: refreshLifecycle.active,
                   reachable: hikingNetwork.hasEvaluatedPath ? hikingNetwork.isSatisfied : nil)
    }

    private struct LaunchWake: Equatable {
        let active: Bool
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
        sourceTab == .messages && planningActions.api?.accountID != nil && !chatRuntime.disabled
    }

    // Attach search to a sibling so switching tabs preserves the TabView's identity.
    @ViewBuilder private var tabSearch: some View {
        if showsInbox && inbox.searching {
            Color.clear.searchable(text: $inbox.search, isPresented: $inbox.searching, prompt: L10n.ui("搜索会话"))
                .onChange(of: inbox.searching) { if !inbox.searching { inbox.search = "" } }
        }
    }

    @ToolbarContentBuilder private var tabToolbar: some ToolbarContent {
        if showsInbox && !inbox.searching {
            ChatInboxToolbar(inbox: inbox)
        } else if sourceTab == .settings {
            HikingProfileToolbar(controls: profileControls, api: destinationAPI, selectRoute: chooseRoute)
        }
    }

    private var tabSelection: Binding<SupportRootTab> {
        Binding(get: { sourceTab }, set: { tab in
            guard !recordingVisible else { return }
            if tab == .recording {
                openHiking()
            } else {
                selectedTab = tab
            }
        })
    }

    private func openHiking() {
        guard !recordingVisible else { return }
        previousTab = selectedTab
        recordingVisit = UUID()
        withAnimation { selectedTab = .recording }
    }

    private func closeHiking() {
        guard selectedTab == .recording else { return }
        withAnimation { selectedTab = sourceTab }
    }

    private func resetRecordingPresentation() {
        recordingSession.liveInteraction.mapEntry = nil
        recordingSession.liveInteraction.resetSheetPresentation()
        recordingSession.clearPreparedPlan()
    }

    @ViewBuilder private func recordingPage(onClose: @escaping () -> Void) -> some View {
        if recordingSession.canShowActiveActivity {
            HikingRecordingView(session: recordingSession, onClose: onClose)
                .environment(\.recordingCloudRetry, { await dependencies.lifecycle.retryCloudValidation() })
        } else {
            ContentUnavailableView {
                Label(L10n.ui("当前活动已绑定原账号"), systemImage: "lock")
            } description: {
                Text(L10n.ui("请登录开始这次徒步时的账号，继续或结束记录。"))
            } actions: {
                Button(L10n.ui("关闭"), action: onClose)
            }
        }
    }

    private var tabContent: some View {
        TabView(selection: tabSelection) {
            Tab(L10n.tr("home.title", fallback: "首页"), systemImage: "house", value: SupportRootTab.healthHome) {
                if homeMounted {
                    HikingHomeView(
                        recording: recordingSession,
                        destinationAPI: destinationAPI,
                        selectPublishedRoute: chooseRoute,
                        openRecording: openHiking,
                        onAccountEntryTap: { selectedTab = .settings },
                        detailTransition: homeTransition,
                        searching: $searchingHome,
                        openDetail: { path.append(HomeRoute(item: $0, zoom: $1)) }
                    )
                }
            }

            Tab(L10n.ui("徒步记录"), systemImage: "figure.hiking", value: SupportRootTab.recording) {
                // The recording tab spans the entire navigation stack, including pushed pages.
                Color.clear
            }

            if showsTeamTab, let api = planningActions.api {
                Tab(L10n.ui("队伍"), systemImage: "person.2.fill", value: SupportRootTab.teams) {
                    HikingTeamsView(api: api, openRecording: openHiking, createdPlans: createdTeams)
                        .id(formalOwner)
                }
            }

            Tab(L10n.ui("消息"), systemImage: "bubble.left.and.bubble.right", value: SupportRootTab.messages) {
                HikingMessagesView(controls: inbox, planning: planningActions, signIn: handleAccountEntryTap,
                                   validating: !isOffline && [.pending, .checking].contains(dependencies.lifecycle.authorization))
                    .toolbarVisibility(inbox.searching ? .hidden : .visible, for: .tabBar)
                    .id(session?.accountID)
            }
            .badge(messageBadge > 0 ? Text(messageBadge > 99 ? "99+" : String(messageBadge)) : nil)

//            Tab(SecondCameraEditorL10n.Home.tabTitle, systemImage: "camera.fill", value: SupportRootTab.secondCamera) {
//                SecondCameraHomeView()
//            }

            Tab(L10n.ui("我的"), systemImage: "person.fill", value: SupportRootTab.settings) {
                HikingProfileHome(controls: profileControls, api: destinationAPI, formal: formalOwner != nil,
                                  localName: session?.accountLabel, cloudReady: cloudReady,
                                  offline: isOffline,
                                  cloudStatus: hikingCloud,
                                  recordingSession: recordingSession, openRecording: openHiking,
                                  selectRoute: chooseRoute, signIn: handleAccountEntryTap, canManage: allowedToManage)
                    .id(session?.accountID)
            }
        }
        .tint(.hikingPine)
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
            (!recordingSession.restoredOnLaunch || checkedLaunchRecovery) &&
            selectedTab == .healthHome && notices.inboxTap == nil
    }

    private var canShowInbox: Bool {
        identityReady && chatRuntime.destinationAPI.accountID == formalOwner &&
            !recordingVisible && !showsAccountAccess && !showsDeviceAccountUpgradeSheet &&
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
            !recordingVisible && !showsAccountAccess && !showsDeviceAccountUpgradeSheet && identityReady &&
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
        case .place(let place, let gallery):
            let page = HikingDestinationDetailView(api: destinationAPI, initial: place, selectRoute: chooseRoute, homeGallery: gallery)
            if destination.zoom {
                page.navigationTransition(.zoom(sourceID: destination.item.id, in: homeTransition))
            } else {
                page
            }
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
            openHiking()
            return
        }
        if recordingSession.canResume && recordingSession.publishedReference?.versionId != route.versionId {
            routeToApply = route
        } else {
            applyRoute(route)
        }
    }

    private func applyRoute(_ route: HikingPublishedRoute) {
        if recordingSession.selectPublishedReference(route) { openHiking() }
        else {
            feedback.error(L10n.ui("请重新打开线路详情后重试。"),
                           title: L10n.ui("无法使用这条线路"), source: "routes.selection")
        }
    }

    private func openPendingRecording() {
        guard pendingRecordingLink else { return }
        pendingRecordingLink = false
        openHiking()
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
            feedback.error(L10n.ui("请先结束当前活动，或检查本机记录库是否可用。"),
                           title: L10n.ui("暂时无法从计划开始记录"), source: "planning.recording")
            return
        }
        openHiking()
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
        case .recording: ""
        case .messages: L10n.ui("消息")
        case .teams: ""
        }
    }
}

enum AccountRoute: Hashable {
    case destinations
    case settings
    case management
}
