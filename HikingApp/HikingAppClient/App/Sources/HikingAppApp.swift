import SwiftUI

@main
struct HikingAppApp: App {
    @UIApplicationDelegateAdaptor(HikingTransferAppDelegate.self) private var transferDelegate
    @State private var container = AppContainer.live()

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
                    ContentView(dependencies: container.contentDependencies)
                        .onAppear { ChatPhotoTiming.mark("launch", UUID().uuidString) }
                }
            #else
                ContentView(dependencies: container.contentDependencies)
            #endif
        }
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
