import Foundation

/// A single synchronous owner for delivery, dismissal and action lifetime.
/// The only asynchronous work is a cancellable wake-up for the nearest deadline.
@MainActor
final class NotificationDeliveryCoordinator {
    private let queue: NotificationQueue
    private let store: NotificationStore
    private let inboxStore: NotificationInboxStore
    private let metricsStore: NotificationMetricsStore
    private let now: () -> Date

    private var active: NotificationQueue.Entry?
    private var remaining: TimeInterval?
    private var countingSince: Date?
    private var wakeUp: Task<Void, Never>?
    private var sceneActive = true
    private var inBackground = false
    private var presentationBlocked = false
    private var presentationBlockCheck: (@MainActor () -> Bool)?
    private var interactionPaused = false
    private var voiceOverEnabled = false

    init(
        queue: NotificationQueue,
        store: NotificationStore,
        inboxStore: NotificationInboxStore,
        metricsStore: NotificationMetricsStore,
        now: @escaping () -> Date = { .now }
    ) {
        self.queue = queue
        self.store = store
        self.inboxStore = inboxStore
        self.metricsStore = metricsStore
        self.now = now
        store.coordinator = self
    }

    func startIfNeeded() { reconcile(at: now()) }
    func refreshDashboard() async { updateDashboard() }

    private func updateDashboard() {
        store.updateDashboard(items: inboxStore.allItems(), metrics: metricsStore.snapshot())
    }

    func publish(_ intent: NotificationIntent) {
        guard !inBackground else { return }
        let date = now()
        accountForElapsedTime(at: date)
        queue.enqueue(intent, active: active?.message, now: date)
        reconcile(at: date)
    }

    func hasAction(id: UUID) -> Bool {
        guard let active, active.message.id == id, active.onTap != nil else { return false }
        return active.message.expiresAt.map { $0 > now() } ?? true
    }

    func dismiss(id: UUID, activating: Bool) {
        guard active?.message.id == id, store.currentMessage?.id == id else { return }
        let date = now()
        accountForElapsedTime(at: date)
        let action = activating ? active?.onTap : nil
        finish(at: date)
        store.render(nil)
        action?()
        reconcile(at: now())
    }

    func cancel(where matches: (NotificationMessage) -> Bool) {
        let date = now()
        queue.remove(where: matches, reason: .cancelled, at: date)
        if let active, matches(active.message) { finish(at: date) }
        reconcile(at: date)
    }

    func setInteractionPaused(_ paused: Bool, id: UUID) {
        guard active?.message.id == id, interactionPaused != paused else { return }
        interactionPaused = paused
        startIfNeeded()
    }

    func setVoiceOverEnabled(_ enabled: Bool) {
        guard voiceOverEnabled != enabled else { return }
        voiceOverEnabled = enabled
        startIfNeeded()
    }

    func setPresentationBlockCheck(_ check: (@MainActor () -> Bool)?) {
        presentationBlockCheck = check
        startIfNeeded()
    }

    func setPresentationBlocked(_ blocked: Bool) {
        guard presentationBlocked != blocked else { return }
        presentationBlocked = blocked
        startIfNeeded()
    }

    func setSceneActive(_ active: Bool) {
        guard sceneActive != active else { return }
        sceneActive = active
        if active { inBackground = false }
        startIfNeeded()
    }

    func enterBackground() {
        sceneActive = false
        inBackground = true
        resetForAccountChange(preservingSignInSuccess: false)
    }

    func resetForAccountChange(preservingSignInSuccess: Bool) {
        let date = now()
        if !preservingSignInSuccess || active?.message.isSignInSuccess != true { finish(at: date) }
        inboxStore.reset()
        metricsStore.reset()
        queue.reset(preservingSignInSuccess: preservingSignInSuccess)
        if let message = active?.message {
            inboxStore.appendQueued(message)
            inboxStore.markPresented(id: message.id, at: date)
            metricsStore.recordEnqueued()
            metricsStore.recordDisplayed(latencyMs: 0)
        }
        reconcile(at: date)
    }

    private func finish(at date: Date) {
        if let active { inboxStore.markDismissed(id: active.message.id, at: date) }
        active = nil
        remaining = nil
        countingSince = nil
        interactionPaused = false
    }

    private func accountForElapsedTime(at date: Date) {
        if let start = countingSince, let remaining {
            self.remaining = remaining - max(0, date.timeIntervalSince(start))
        }
        countingSince = nil
        if let message = active?.message,
           (message.expiresAt ?? .distantFuture) <= date || (remaining ?? .infinity) <= 0 {
            finish(at: date)
        }
    }

    private func reconcile(at date: Date) {
        wakeUp?.cancel()
        wakeUp = nil
        accountForElapsedTime(at: date)
        queue.prune(at: date)

        if let message = active?.message, let next = queue.first,
           message.matchesGroup(of: next) || (next.priority > message.priority && (!interactionPaused || next.presentation == .alert)) {
            finish(at: date)
        }

        // An unrelated UIKit alert can be presented between two SwiftUI updates.
        // Check the actual host before dequeueing, including delivery after a tap.
        let canShow = sceneActive && !presentationBlocked
        let blockedByHost = canShow && (active != nil || queue.first != nil) && presentationBlockCheck?() == true
        let visible = canShow && !blockedByHost
        var onPresent: (@MainActor @Sendable () -> Void)?
        if visible, active == nil, let entry = queue.dequeue() {
            active = entry
            let message = entry.message
            onPresent = entry.onPresent
            active?.onPresent = nil
            if message.presentation != .alert {
                let fallback: TimeInterval = message.presentation == .toast ? 2 : 3.5
                let duration = message.autoDismissAfter ?? fallback
                remaining = duration.isFinite ? min(30, max(0.4, duration)) : fallback
            }
            inboxStore.markPresented(id: message.id, at: date)
            metricsStore.recordDisplayed(latencyMs: date.timeIntervalSince(message.enqueuedAt) * 1000)
        }

        var deadlines = [queue.nextDeadline, active?.message.expiresAt].compactMap { $0 }
        if blockedByHost { deadlines.append(date.addingTimeInterval(0.25)) }
        if visible, !interactionPaused, !voiceOverEnabled, let remaining {
            countingSince = date
            deadlines.append(date.addingTimeInterval(remaining))
        }
        if let deadline = deadlines.min() {
            let delay = max(0.01, min(3600, deadline.timeIntervalSince(date)))
            wakeUp = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard !Task.isCancelled else { return }
                self?.startIfNeeded()
            }
        }

        store.render(visible ? active?.message : nil)
        updateDashboard()
        onPresent?()
    }
}
