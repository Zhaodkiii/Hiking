import Foundation

/// A small main-actor queue. An entry and its actions always leave the queue together.
@MainActor
final class NotificationQueue {
    struct Entry {
        let message: NotificationMessage
        var onPresent: (@MainActor @Sendable () -> Void)?
        let onTap: (@MainActor @Sendable () -> Void)?
    }

    private struct Key: Hashable {
        let source: String
        let dedupeKey: String

        init(_ message: NotificationMessage) {
            source = message.source
            dedupeKey = message.dedupeKey
        }
    }

    private let dedupeWindow: TimeInterval
    private let maxQueueDepth: Int
    private let metricsStore: NotificationMetricsStore
    private let inboxStore: NotificationInboxStore
    private let logger: Logger
    private var pending: [Entry] = []
    private var lastSeen: [Key: Date] = [:]

    init(
        dedupeWindow: TimeInterval = 2,
        maxQueueDepth: Int = 16,
        metricsStore: NotificationMetricsStore,
        inboxStore: NotificationInboxStore,
        logger: Logger = ConsoleLogger()
    ) {
        self.dedupeWindow = max(0, dedupeWindow)
        self.maxQueueDepth = max(1, maxQueueDepth)
        self.metricsStore = metricsStore
        self.inboxStore = inboxStore
        self.logger = logger
    }

    var first: NotificationMessage? { pending.first?.message }
    var nextDeadline: Date? { pending.map { $0.message.queueDeadline }.min() }

    func enqueue(_ intent: NotificationIntent, active: NotificationMessage?, now: Date) {
        let message = NotificationMessage.from(intent: intent, now: now)
        prune(at: now)
        guard message.queueDeadline > now else { return discard(message, reason: .expired, at: now) }
        let key = Key(message)
        if lastSeen[key] != nil || active.map(Key.init) == key || pending.contains(where: { Key($0.message) == key }) {
            return discard(message, reason: .duplicate, at: now)
        }

        let replacingActive = active?.matchesGroup(of: message) == true
        remove(where: { message.matchesGroup(of: $0) }, reason: .superseded, at: now)
        if pending.count >= maxQueueDepth, let last = pending.last {
            guard last.message.priority < message.priority
                || (replacingActive && last.message.priority == message.priority) else {
                return discard(message, reason: .queueOverflow, at: now)
            }
            discard(pending.removeLast().message, reason: .queueOverflow, at: now)
        }
        // A new event for the visible room updates that banner in-place, even
        // if another room is already waiting at the same priority.
        let index = pending.firstIndex {
            $0.message.priority < message.priority || (replacingActive && $0.message.priority == message.priority)
        } ?? pending.endIndex
        pending.insert(Entry(message: message, onPresent: intent.onPresent, onTap: intent.onTap), at: index)
        if lastSeen.count >= 128, let oldest = lastSeen.min(by: { $0.value < $1.value }) {
            lastSeen.removeValue(forKey: oldest.key)
        }
        lastSeen[key] = now
        metricsStore.recordEnqueued()
        inboxStore.appendQueued(message)
    }

    func prune(at now: Date) {
        lastSeen = lastSeen.filter { $0.value <= now && now.timeIntervalSince($0.value) < dedupeWindow }
        remove(where: { $0.queueDeadline <= now }, reason: .expired, at: now)
    }

    func dequeue() -> Entry? { pending.isEmpty ? nil : pending.removeFirst() }

    func remove(where matches: (NotificationMessage) -> Bool, reason: NotificationDropReason, at now: Date) {
        let removed = pending.filter { matches($0.message) }
        pending.removeAll { matches($0.message) }
        for entry in removed { discard(entry.message, reason: reason, at: now) }
    }

    func discard(_ message: NotificationMessage, reason: NotificationDropReason, at now: Date) {
        metricsStore.recordDropped(reason)
        inboxStore.markDropped(message, reason: reason, at: now)
        logger.debug("Notification dropped: \(reason.rawValue) id=\(message.id)", module: .notification)
    }

    func reset(preservingSignInSuccess: Bool) {
        pending.removeAll { !preservingSignInSuccess || !$0.message.isSignInSuccess }
        lastSeen.removeAll()
        for entry in pending {
            inboxStore.appendQueued(entry.message)
            metricsStore.recordEnqueued()
        }
    }
}
