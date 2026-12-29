import Foundation

nonisolated enum NotificationLevel: String, Codable, Sendable {
    case success
    case error
    case warning
    case info
}

nonisolated enum NotificationPresentation: String, Codable, Sendable {
    case toast
    case banner
    case alert
}

nonisolated enum NotificationDropReason: String, Codable, Sendable {
    case duplicate
    case queueOverflow
    case expired
    case superseded
    case background
    case cancelled
}

nonisolated struct NotificationIntent: Sendable {
    var title: String?
    var message: String
    var level: NotificationLevel
    var presentation: NotificationPresentation
    var dedupeKey: String?
    var source: String
    var autoDismissAfter: TimeInterval?
    /// Hard deadline for actions. A queued message may expire earlier if stale.
    var expiresAt: Date?
    var coalescingKey: String?
    var onPresent: (@MainActor @Sendable () -> Void)?
    /// Optional tap handler. When set, the banner becomes tappable and invokes this closure on tap.
    var onTap: (@MainActor @Sendable () -> Void)?

    init(
        title: String? = nil,
        message: String,
        level: NotificationLevel,
        presentation: NotificationPresentation = .toast,
        dedupeKey: String? = nil,
        source: String = "app",
        autoDismissAfter: TimeInterval? = nil,
        expiresAt: Date? = nil,
        coalescingKey: String? = nil,
        onPresent: (@MainActor @Sendable () -> Void)? = nil,
        onTap: (@MainActor @Sendable () -> Void)? = nil
    ) {
        self.title = title
        self.message = message
        self.level = level
        self.presentation = presentation
        self.dedupeKey = dedupeKey
        self.source = source
        self.autoDismissAfter = autoDismissAfter
        self.expiresAt = expiresAt
        self.coalescingKey = coalescingKey
        self.onPresent = onPresent
        self.onTap = onTap
    }
}

nonisolated struct NotificationMessage: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    let title: String?
    let message: String
    let level: NotificationLevel
    let presentation: NotificationPresentation
    let source: String
    let dedupeKey: String
    let enqueuedAt: Date
    let autoDismissAfter: TimeInterval?
    let expiresAt: Date?
    let coalescingKey: String?

    var isSignInSuccess: Bool { source == "auth.login" && level == .success }

    var priority: Int {
        if presentation == .alert { return 4 }
        switch level {
        case .error: return 3
        case .warning: return 2
        case .success, .info: return presentation == .banner ? 1 : 0
        }
    }

    var queueDeadline: Date {
        let lifetime: TimeInterval = switch presentation {
        case .toast: 8
        case .banner: 15
        case .alert: 60
        }
        return min(enqueuedAt.addingTimeInterval(lifetime), expiresAt ?? .distantFuture)
    }

    func matchesGroup(of other: Self) -> Bool {
        coalescingKey != nil && coalescingKey == other.coalescingKey && source == other.source
            && presentation == .banner && other.presentation == .banner
    }

    init(
        id: UUID = UUID(),
        title: String?,
        message: String,
        level: NotificationLevel,
        presentation: NotificationPresentation,
        source: String,
        dedupeKey: String,
        enqueuedAt: Date = Date(),
        autoDismissAfter: TimeInterval?,
        expiresAt: Date? = nil,
        coalescingKey: String? = nil
    ) {
        self.id = id
        self.title = title
        self.message = message
        self.level = level
        self.presentation = presentation
        self.source = source
        self.dedupeKey = dedupeKey
        self.enqueuedAt = enqueuedAt
        self.expiresAt = expiresAt
        self.coalescingKey = coalescingKey
        self.autoDismissAfter = autoDismissAfter
    }

    nonisolated static func from(intent: NotificationIntent, now: Date = .now) -> NotificationMessage {
        let normalizedKey = intent.dedupeKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let group = intent.coalescingKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackKey = [intent.level.rawValue, intent.presentation.rawValue, group ?? "",
                           intent.title ?? "", intent.message].joined(separator: "|")
        return NotificationMessage(
            title: intent.title,
            message: intent.message,
            level: intent.level,
            presentation: intent.presentation,
            source: intent.source,
            dedupeKey: normalizedKey.isEmpty ? fallbackKey : normalizedKey,
            enqueuedAt: now,
            autoDismissAfter: intent.autoDismissAfter,
            expiresAt: intent.expiresAt,
            coalescingKey: group?.isEmpty == false ? group : nil
        )
    }
}

nonisolated struct NotificationInboxItem: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    let title: String?
    let message: String
    let level: NotificationLevel
    let presentation: NotificationPresentation
    let source: String
    let createdAt: Date
    var presentedAt: Date?
    var dismissedAt: Date?
    var droppedReason: NotificationDropReason?
}

nonisolated struct NotificationMetricsSnapshot: Codable, Sendable, Equatable {
    var enqueuedCount: Int
    var displayedCount: Int
    var droppedDuplicateCount: Int
    var droppedOverflowCount: Int
    var droppedOtherCount: Int = 0
    var averageDisplayLatencyMs: Double

    static let zero = NotificationMetricsSnapshot(
        enqueuedCount: 0,
        displayedCount: 0,
        droppedDuplicateCount: 0,
        droppedOverflowCount: 0,
        averageDisplayLatencyMs: 0
    )
}
