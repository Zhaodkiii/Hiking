import Combine
import SwiftUI

@main
struct HikingAppApp: App {
    @UIApplicationDelegateAdaptor(HikingTransferAppDelegate.self) private var transferDelegate
    @StateObject private var launch = HikingLaunchAccess()

    var body: some Scene {
        WindowGroup {
            #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-home-panel-test") {
                    HomePanelTestScreen()
                } else if ProcessInfo.processInfo.arguments.contains("-plaza-test") {
                    PlazaDemo()
                } else if ProcessInfo.processInfo.arguments.contains("-chat-photo-ui-test") {
                    ChatPhotoTestScreen()
                } else if NSClassFromString("XCTestCase") != nil || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
                    // Unit tests mount isolated views and stores. Avoid launching background sync.
                    Color.clear
                } else {
                    applicationContent
                        .onAppear { ChatPhotoTiming.mark("launch", UUID().uuidString) }
                }
            #else
                applicationContent
            #endif
        }
    }

    @ViewBuilder
    private var applicationContent: some View {
        if launch.canEnter {
            ContentView(dependencies: launch.container.contentDependencies)
        } else {
            FirstConnectionView { launch.completeFirstConnection() }
        }
    }
}

/// Installation-local, independent of login. Earlier releases created the track store
/// on entry, including on devices that now need to recover an unfinished hike.
@MainActor
final class HikingLaunchAccess: ObservableObject {
    private static let key = "hiking.firstConnection.completed.v1"
    private let defaults: UserDefaults
    @Published private(set) var canEnter: Bool
    private(set) lazy var container: AppContainer = {
        let app = AppContainer.live()
        // Only the actual app launch owns the interval before a scene is mounted.
        app.contentDependencies.notificationStore.setSceneActive(false)
        return app
    }()

    init(defaults: UserDefaults = .standard, files: URL = HikingFiles.root) {
        self.defaults = defaults
        let existing = defaults.bool(forKey: Self.key)
        canEnter = existing || FileManager.default.fileExists(atPath: files.appending(path: "Tracks/tracks.sqlite").path)
        if canEnter && !existing { defaults.set(true, forKey: Self.key) }
    }

    func completeFirstConnection() {
        guard !canEnter else { return }
        defaults.set(true, forKey: Self.key)
        canEnter = true
    }
}

private struct FirstConnectionView: View {
    let onConnected: () -> Void
    @StateObject private var monitor = NetworkPathMonitor()
    @Environment(\.scenePhase) private var phase
    @State private var attempted = false
    @State private var retryPending = false

    var body: some View {
        ZStack {
            if !monitor.hasReachedServer && (attempted || (monitor.hasEvaluatedPath && !monitor.isSatisfied)) {
                NetworkGateView(monitor: monitor)
            } else {
                AppLaunchScreenView()
            }
        }
        .task {
            monitor.start()
            await monitor.check(automatic: true)
            attempted = true
        }
        .onChange(of: monitor.hasReachedServer) { _, reached in
            if reached { onConnected() }
        }
        .onChange(of: monitor.isSatisfied) { _, connected in
            if connected && !monitor.hasReachedServer { retry() }
        }
        .onChange(of: monitor.isChecking) { _, checking in
            if !checking && retryPending && !monitor.hasReachedServer {
                retryPending = false
                retry()
            }
        }
        .onChange(of: phase) { _, phase in
            if phase == .active { retry() }
        }
    }

    private func retry() {
        // The permission alert can close before the first denied request finishes.
        if monitor.isChecking {
            retryPending = true
            return
        }
        Task { await monitor.check(automatic: true) }
    }
}

#if DEBUG
/// A deterministic, offline scroll surface for gesture tests.
private struct HomePanelTestScreen: View {
    @State private var stop = HomePanelStop.list

    var body: some View {
        HikingHomePanel(stop: $stop) { _ in
            Color.teal.opacity(0.2)
        } header: {
            Text(L10n.ui("搜索地点或线路"))
                .accessibilityIdentifier("panel.header")
                .frame(maxWidth: .infinity, minHeight: 48)
        } results: {
            HikingHomeResultList {
                ForEach(0..<40, id: \.self) { index in
                    Text(L10n.ui("线路 {1}", "\(index + 1)"))
                        .accessibilityIdentifier("panel.row.\(index)")
                        .frame(maxWidth: .infinity, minHeight: 68)
                        .background(.green.opacity(0.12), in: .rect(cornerRadius: 12))
                }
            }
        }
    }
}
#endif
