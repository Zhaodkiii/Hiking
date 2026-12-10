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
        SupportMainCoordinatorView(session: preparedSession, dependencies: dependencies)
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
                .task(id: "\(networkMonitor.hasEvaluatedPath)-\(networkMonitor.isSatisfied)") {
                    await lifecycle.bootstrapLaunchAfterNetworkEvaluation(
                        networkHasEvaluated: networkMonitor.hasEvaluatedPath,
                        networkSatisfied: networkMonitor.isSatisfied
                    )
                }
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
    let dependencies: AppCoordinatorDependencies

    @StateObject private var accountViewModel: AccountManagementViewModel
    @StateObject private var upgradeLoginViewModel: LoginViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var adminAccountID: Int64?
    @State private var adminCapabilities: [String] = []
    private var destinationAPI: DestinationAPI { dependencies.makeDestinationAPI(session?.accountID) }
    private var allowedToManage: Bool { adminAccountID == session?.accountID && adminCapabilities.contains("view") }

    @StateObject private var hikingCloud = HikingActivityCloudSync()
    @StateObject private var hikingNetwork = NetworkPathMonitor()
    @State private var showsDeviceAccountUpgradeSheet = false
    @State private var selectedTab: SupportRootTab = .healthHome
    @StateObject private var recordingSession = HikingRecordingSession()
    @State private var pendingRecordingLink = false
    @State private var showsRecording = false
    @State private var showsAccountAccess = false
    @State private var path = NavigationPath()

    init(session: UserSession?, dependencies: AppCoordinatorDependencies) {
        self.session = session
        self.dependencies = dependencies
        _accountViewModel = StateObject(wrappedValue: dependencies.makeAccountManagementViewModel())
        _upgradeLoginViewModel = StateObject(wrappedValue: dependencies.makeLoginViewModel())
    }

    var body: some View {
        NavigationStack(path: $path) {
            TabView(selection: $selectedTab) {
                HikingHomeView(
                    recording: recordingSession,
                    destinationAPI: destinationAPI,
                    selectPublishedRoute: { route in
                        if recordingSession.selectPublishedReference(route) { showsRecording = true }
                    },
                    adminCapabilities: allowedToManage ? adminCapabilities : [],
                    openRecording: { showsRecording = true },
                    session: session,
                    onAccountEntryTap: handleAccountEntryTap
                )
                .tabItem {
                    Label(L10n.tr("home.title", fallback: "首页"), systemImage: "house")
                }
                .tag(SupportRootTab.healthHome)
                // 隐藏
//                PhotoEditorHomeView()
//                    .tabItem {
//                        Label("照片编辑", systemImage: "photo.badge.pencil")
//                    }
//                    .tag(SupportRootTab.photoEditor)
//
//                SecondCameraHomeView()
//                    .tabItem {
//                        Label(SecondCameraEditorL10n.Home.tabTitle, systemImage: "camera.fill")
//                    }
//                    .tag(SupportRootTab.secondCamera)

                HikingRecordingEntry(session: recordingSession) { showsRecording = true }
                    .tabItem { Label("徒步记录", systemImage: "figure.hiking") }
                    .tag(SupportRootTab.recording)

                SettingsView(
                    accountManagementViewModel: accountViewModel,
                    session: session,
                    onAccountEntryTap: handleAccountEntryTap,
                    destinationAPI: allowedToManage ? destinationAPI : nil,
                    adminCapabilities: adminCapabilities
                )
                .tabItem {
                    Label(L10n.tr("tab.settings", fallback: "设置"), systemImage: "gearshape.fill")
                }
                .tag(SupportRootTab.settings)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { tabToolbar }
            .navigationDestination(for: AccountRoute.self) { _ in
                if let session {
                    AccountManagementView(viewModel: accountViewModel, session: session)
                        .toolbarVisibility(.visible, for: .navigationBar)
                }
            }
        }
        .fullScreenCover(isPresented: $showsRecording) {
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
        .sheet(isPresented: $showsAccountAccess, onDismiss: openPendingRecording) {
            NavigationStack {
                AccountAccessView(dependencies: dependencies)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { showsAccountAccess = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $showsDeviceAccountUpgradeSheet, onDismiss: openPendingRecording) {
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
        .task(id: AdminAccessCheck(accountID: session?.accountID, active: scenePhase == .active)) {
            guard scenePhase == .active else { return }
            if adminAccountID != session?.accountID {
                adminAccountID = nil
                adminCapabilities = []
            }
            guard let account = session?.accountID else { return }
            let allowed = (try? await destinationAPI.capabilities()) ?? []
            guard !Task.isCancelled else { return }
            if allowedToManage && !allowed.contains("view") { path = NavigationPath() }
            adminAccountID = account
            adminCapabilities = allowed
        }
        .onChange(of: session?.accountID) { old, new in
            if old != new && old != nil {
                path = NavigationPath()
                showsRecording = false
            }
        }
        .task(id: session?.accountID) {
            let context = session.flatMap { dependencies.makeHikingOSSContext($0.accountID) }
            hikingCloud.bind(context, recording: recordingSession)
        }
        .task {
            hikingNetwork.start()
        }
        .task(id: HikingSyncWake(active: scenePhase == .active, reachable: hikingNetwork.isSatisfied,
                                  accountID: session?.accountID)) {
            guard scenePhase == .active, hikingNetwork.isSatisfied, session?.accountID != nil else { return }
            hikingCloud.retry()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                hikingCloud.wake()
            }
        }
        .onOpenURL { url in
            guard RecordingActivityLink.matches(url) else { return }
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
        .onChange(of: session?.isDeviceAccount) { isDeviceAccount in
            if isDeviceAccount == false {
                showsDeviceAccountUpgradeSheet = false
            }
        }
    }

    private struct AdminAccessCheck: Equatable {
        let accountID: Int64?
        let active: Bool
    }

    private struct HikingSyncWake: Equatable {
        let active: Bool
        let reachable: Bool
        let accountID: Int64?
    }

    @ToolbarContentBuilder
    private var tabToolbar: some ToolbarContent {
        switch selectedTab {
        case .recording:
            ToolbarItem(placement: .principal) { tabTitle("徒步记录") }
        case .healthHome:
            ToolbarItem(placement: .automatic) { EmptyView() }
        case .photoEditor:
            ToolbarItem(placement: .principal) {
                tabTitle("照片编辑")
            }
        case .secondCamera:
            // The camera deliberately presents an immersive, navigation-bar-free surface.
            ToolbarItem(placement: .automatic) {
                EmptyView()
            }
        case .settings:
            ToolbarItem(placement: .principal) {
                tabTitle(L10n.text("settings.title", fallback: "设置"))
            }
        }
    }

    private func openPendingRecording() {
        guard pendingRecordingLink else { return }
        pendingRecordingLink = false
        showsRecording = true
    }

    private func tabTitle(_ title: String) -> some View {
        Text(title)
            .font(.headline.weight(.semibold))
            .foregroundStyle(.primary)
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
    case photoEditor
    case secondCamera
    case settings
}

private enum AccountRoute: Hashable {
    case management
}
