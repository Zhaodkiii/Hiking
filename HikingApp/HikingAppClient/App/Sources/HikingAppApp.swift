import SwiftUI

@main
struct HikingAppApp: App {
    @UIApplicationDelegateAdaptor(HikingTransferAppDelegate.self) private var transferDelegate
    @State private var container = AppContainer.live()

    var body: some Scene {
        WindowGroup {
            ContentView(dependencies: container.contentDependencies)
        }
    }
}
