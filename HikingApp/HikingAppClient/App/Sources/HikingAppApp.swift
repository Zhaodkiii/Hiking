import SwiftUI

@main
struct HikingAppApp: App {
    @UIApplicationDelegateAdaptor(HikingTransferAppDelegate.self) private var transferDelegate
    @State private var container = AppContainer.live()

    var body: some Scene {
        WindowGroup {
            #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-plaza-test") {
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
