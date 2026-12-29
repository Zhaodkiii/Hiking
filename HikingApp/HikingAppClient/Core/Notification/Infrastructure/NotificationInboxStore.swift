import Foundation

/// Transient UI feedback is not the user's notification center. Keep only a
/// bounded in-memory diagnostic history, never message content or tap handlers.
@MainActor
final class NotificationInboxStore {
    private let maxItems: Int
    private var items: [NotificationInboxItem] = []

    init(maxItems: Int = 64) {
        self.maxItems = max(1, maxItems)
    }

    func appendQueued(_ message: NotificationMessage) {
        let item = NotificationInboxItem(
            id: message.id, title: nil, message: "", level: message.level, presentation: message.presentation,
            source: message.source, createdAt: message.enqueuedAt)
        items.insert(item, at: 0)
        if items.count > maxItems { items.removeLast() }
    }

    func markDropped(_ message: NotificationMessage, reason: NotificationDropReason, at date: Date = Date()) {
        if !items.contains(where: { $0.id == message.id }) { appendQueued(message) }
        guard let index = items.firstIndex(where: { $0.id == message.id }) else { return }
        items[index].droppedReason = reason
        items[index].dismissedAt = date
    }

    func markPresented(id: UUID, at date: Date) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].presentedAt = date
    }

    func markDismissed(id: UUID, at date: Date) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].dismissedAt = date
    }

    func allItems() -> [NotificationInboxItem] { items }
    func reset() { items.removeAll() }
}
