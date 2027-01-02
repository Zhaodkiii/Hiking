import SwiftUI

struct AppRefreshLifecycle {
    private(set) var active = false

    mutating func update(_ phase: ScenePhase) {
        // Notification Center briefly interrupts interaction without leaving the foreground.
        switch phase {
        case .active: active = true
        case .background: active = false
        case .inactive: break
        @unknown default: break
        }
    }
}

/// Only successful requests advance the deadline. A clock rollback expires the result.
struct RefreshWindow {
    private let lifetime: TimeInterval
    private var refreshedAt: Date?

    init(seconds: TimeInterval) {
        lifetime = seconds
    }

    mutating func recordSuccess(at date: Date = .now) {
        refreshedAt = date
    }

    mutating func invalidate() {
        refreshedAt = nil
    }

    func remaining(at now: Date = .now, until deadline: Date? = nil) -> TimeInterval {
        guard let refreshedAt, refreshedAt <= now else { return 0 }
        let expiry = min(refreshedAt.addingTimeInterval(lifetime), deadline ?? .distantFuture)
        return max(0, expiry.timeIntervalSince(now))
    }
}
