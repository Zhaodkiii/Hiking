import SwiftUI

struct ContentView: View {
    let dependencies: AppContentDependencies

    var body: some View {
        NotificationHostView(store: dependencies.notificationStore) {
            AppCoordinatorView(dependencies: dependencies.coordinator)
        }
        .fullScreenCover(isPresented: Bindable(CameraLaunch.shared).presented) {
            CustomCameraFullScreenView(
                onMediaBatchCaptured: { _ in CameraLaunch.shared.presented = false },
                onImageCaptured: { _ in CameraLaunch.shared.presented = false },
                onVideoCaptured: { _, _ in CameraLaunch.shared.presented = false },
                onDismiss: { CameraLaunch.shared.presented = false }
            ).ignoresSafeArea()
        }
        .environment(\.appFeedback, AppFeedback(client: dependencies.notificationClient))
        .task {
            dependencies.routeCoordinator.startSystemEventRouting()
            await dependencies.notificationDeliveryCoordinator.refreshDashboard()
        }
    }
}

#Preview {
    ContentView(dependencies: AppContainer.live(environment: .debug).contentDependencies)
}
