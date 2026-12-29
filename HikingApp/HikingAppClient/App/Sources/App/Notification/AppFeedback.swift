import SwiftUI

/// Shared by SwiftUI views and UIKit controllers created inside their environment.
/// A detached preview has no delivery target and cannot accidentally notify a live session.
struct AppFeedback: Sendable {
    private let send: @MainActor @Sendable (NotificationIntent) -> Void

    nonisolated init() { send = { _ in } }

    @MainActor init(client: any NotificationClient) {
        send = { intent in client.publish(intent) }
    }

    @MainActor func success(_ message: String, title: String? = nil, source: String = "app") {
        send(.init(title: title, message: message, level: .success, source: source))
    }

    @MainActor func info(_ message: String, title: String? = nil, source: String = "app") {
        send(.init(title: title, message: message, level: .info, source: source))
    }

    @MainActor func offline(source: String) {
        send(.init(message: L10n.text("network.offline_notice"), level: .info, source: source,
                   autoDismissAfter: 3, expiresAt: .now.addingTimeInterval(8)))
    }

    @MainActor func warning(_ message: String, title: String? = nil, source: String = "app") {
        send(.init(title: title, message: message, level: .warning, presentation: .banner, source: source))
    }

    @MainActor func error(_ message: String, title: String? = nil, source: String = "app") {
        send(.init(title: title, message: message, level: .error, presentation: .banner, source: source))
    }
}

extension EnvironmentValues {
    @Entry var appFeedback = AppFeedback()
}
