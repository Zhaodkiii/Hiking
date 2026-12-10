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
    @State private var hikingOSS: HikingOSSContext?
    @State private var showsDeviceAccountUpgradeSheet = false
    @State private var selectedTab: SupportRootTab = .recording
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
                HomeDashboardView(
                    recording: recordingSession,
                    openRecording: { showsRecording = true },
                    session: session,
                    authRepository: dependencies.authRepository,
                    onAccountEntryTap: handleAccountEntryTap
                )
                .tabItem {
                    Label(L10n.tr("home.title", fallback: "首页"), systemImage: "house")
                }
                .tag(SupportRootTab.healthHome)

                PhotoEditorHomeView()
                    .tabItem {
                        Label("照片编辑", systemImage: "photo.badge.pencil")
                    }
                    .tag(SupportRootTab.photoEditor)

                SecondCameraHomeView()
                    .tabItem {
                        Label(SecondCameraEditorL10n.Home.tabTitle, systemImage: "camera.fill")
                    }
                    .tag(SupportRootTab.secondCamera)

                HikingRecordingEntry(session: recordingSession) { showsRecording = true }
                    .tabItem { Label("徒步记录", systemImage: "figure.hiking") }
                    .tag(SupportRootTab.recording)

                SettingsView(
                    accountManagementViewModel: accountViewModel,
                    session: session,
                    onAccountEntryTap: handleAccountEntryTap
                )
                .tabItem {
                    Label(L10n.tr("tab.settings", fallback: "设置"), systemImage: "gearshape.fill")
                }
                .tag(SupportRootTab.settings)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { tabToolbar }
            .navigationDestination(for: AccountRoute.self) { _ in
                if let session { AccountManagementView(viewModel: accountViewModel, session: session) }
            }
        }
        .fullScreenCover(isPresented: $showsRecording) {
            HikingRecordingView(session: recordingSession, onClose: { showsRecording = false })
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
        .environment(\.hikingOSSContext, hikingOSS)
        .task(id: session?.accountID) {
            if let accountID = session?.accountID, let files = dependencies.makeHikingOSSFiles(accountID) {
                hikingOSS = HikingOSSContext(accountID: accountID, files: files)
            } else {
                hikingOSS = nil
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

    @ToolbarContentBuilder
    private var tabToolbar: some ToolbarContent {
        switch selectedTab {
        case .recording:
            ToolbarItem(placement: .principal) { tabTitle("徒步记录") }
        case .healthHome:
            ToolbarItem(placement: .principal) {
                tabTitle(L10n.tr("home.title", fallback: "首页"))
            }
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

private struct HomeDashboardView: View {
    @ObservedObject var recording: HikingRecordingSession
    let openRecording: () -> Void
    let session: UserSession?
    let authRepository: AuthRepository
    let onAccountEntryTap: () -> Void

    var body: some View {
        Form {
            Section("本地徒步") {
                Button(action: openRecording) {
                    Label(recording.canResume ? "返回当前活动" : "进入记录地图", systemImage: "figure.hiking")
                }
                if let latest = recording.records.first {
                    NavigationLink {
                        HikingSavedActivityView(session: recording, record: latest, onOpenRecording: openRecording)
                    } label: {
                        LabeledContent("最近活动", value: latest.startedAt.formatted(date: .abbreviated, time: .shortened))
                    }
                }
            }
            if let session {
                Section(L10n.tr("home.account", fallback: "账户")) {
                    LabeledContent(L10n.tr("home.account_id", fallback: "账号 ID"), value: "\(session.accountID)")
                    LabeledContent(
                        L10n.tr("home.sign_in_method", fallback: "登录方式"),
                        value: session.signInMethod.rawValue
                    )
                    if session.isDeviceAccount {
                        Text(L10n.text("settings.account.device_not_linked", fallback: "未登录"))
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    Button(role: .destructive) {
                        Task {
                            try? await authRepository.signOut()
                        }
                    } label: {
                        Text(L10n.tr("home.logout", fallback: "退出登录"))
                    }
                }
            } else {
                Section(L10n.tr("home.account", fallback: "账户")) {
                    Button("进入账户", action: onAccountEntryTap)
                }
            }
        }
    }
}
