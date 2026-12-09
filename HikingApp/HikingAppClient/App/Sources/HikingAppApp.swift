import SwiftUI

@main
struct HikingAppApp: App {
    @State private var container = AppContainer.live()

    var body: some Scene {
        WindowGroup {
            ContentView(dependencies: container.contentDependencies)
        }
    }
}
