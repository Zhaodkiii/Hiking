import Combine
import Foundation

@MainActor
final class NotificationStore: ObservableObject {
    @Published private(set) var currentMessage: NotificationMessage?
    @Published private(set) var inboxItems: [NotificationInboxItem] = []
    @Published private(set) var metricsSnapshot: NotificationMetricsSnapshot = .zero

    weak var coordinator: NotificationDeliveryCoordinator?

    var currentToast: NotificationMessage? { currentMessage?.presentation == .toast ? currentMessage : nil }
    var currentBanner: NotificationMessage? { currentMessage?.presentation == .banner ? currentMessage : nil }
    var currentAlert: NotificationMessage? { currentMessage?.presentation == .alert ? currentMessage : nil }

    func render(_ message: NotificationMessage?) {
        if currentMessage?.id != message?.id { currentMessage = message }
    }

    func hasAction(id: UUID) -> Bool { currentMessage?.id == id && coordinator?.hasAction(id: id) == true }

    func activate(id: UUID) {
        guard currentMessage?.id == id else { return }
        coordinator?.dismiss(id: id, activating: true)
    }

    func dismissToast(id: UUID?) { dismiss(currentToast, id: id) }
    func dismissBanner(id: UUID?) { dismiss(currentBanner, id: id) }
    func dismissAlert(id: UUID?) { dismiss(currentAlert, id: id) }

    private func dismiss(_ message: NotificationMessage?, id: UUID?) {
        guard let message, id == nil || message.id == id else { return }
        coordinator?.dismiss(id: message.id, activating: false)
    }

    func dismiss(source: String) { coordinator?.cancel { $0.source == source } }
    func dismiss(source: String, dedupeKey: String) {
        let key = dedupeKey.trimmingCharacters(in: .whitespacesAndNewlines)
        coordinator?.cancel { $0.source == source && $0.dedupeKey == key }
    }

    func dismiss(coalescingKey: String) { coordinator?.cancel { $0.coalescingKey == coalescingKey } }
    func setInteractionPaused(_ paused: Bool, id: UUID) { coordinator?.setInteractionPaused(paused, id: id) }
    func setVoiceOverEnabled(_ enabled: Bool) { coordinator?.setVoiceOverEnabled(enabled) }
    /// Use a weak host capture. The check runs before any presentation callback.
    func setPresentationBlockCheck(_ check: (@MainActor () -> Bool)?) {
        coordinator?.setPresentationBlockCheck(check)
    }

    func setPresentationBlocked(_ blocked: Bool) { coordinator?.setPresentationBlocked(blocked) }
    func setSceneActive(_ active: Bool) { coordinator?.setSceneActive(active) }
    func enterBackground() { coordinator?.enterBackground() }
    func resetForAccountChange(preservingSignInSuccess: Bool = false) {
        coordinator?.resetForAccountChange(preservingSignInSuccess: preservingSignInSuccess)
    }

    func updateDashboard(items: [NotificationInboxItem], metrics: NotificationMetricsSnapshot) {
        if inboxItems != items { inboxItems = items }
        if metricsSnapshot != metrics { metricsSnapshot = metrics }
    }
}
