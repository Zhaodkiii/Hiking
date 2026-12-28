import Foundation
import UserNotifications
import XCTest

@testable import HikingApp

/// Record the actual thread at the Objective-C completion boundary, before any
/// assertion or wait can hop to the main actor.
private nonisolated final class NoticeResponseProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var observed = [Bool]()
    var completions: [Bool] { lock.withLock { observed } }

    func invoke(_ card: NoticeCard?, identifier: String) {
        XCTAssertFalse(Thread.isMainThread)
        HikingTransferAppDelegate.finishResponse(card, identifier: identifier, input: nil) { [self] in
            lock.withLock { observed.append(Thread.isMainThread) }
        }
    }
}

nonisolated final class HK30NotificationCompletionTests: XCTestCase {
    @MainActor private func checkResponse(
        expired: Bool = false, identifier: String = UNNotificationDefaultActionIdentifier
    ) async throws {
        let event = UUID().uuidString.lowercased()
        let route = UUID().uuidString.lowercased()
        let binding = UUID().uuidString.lowercased()
        let card = NoticeCard(
            [
                "v": 1, "event_ref": event, "route_ref": route, "binding_rev": binding,
                "action_ref": UUID().uuidString.lowercased(),
                "expires_at": Date.now.timeIntervalSince1970 + (expired ? -60 : 600),
            ], category: "HK_CHAT", local: false)
        XCTAssertEqual(card == nil, expired)
        let hub = NoticeHub.shared
        let previous = hub.current
        let previousMessage = hub.message
        // Cold app: no account is allowed to flush a route or submit a receipt.
        hub.current = nil
        hub.message = nil
        defer {
            hub.current = previous
            hub.message = previousMessage
        }
        let probe = NoticeResponseProbe()
        await Task.detached { probe.invoke(card, identifier: identifier) }.value
        let deadline = Date().addingTimeInterval(5)
        while probe.completions.isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(probe.completions, [true])

        // A separate SQLite connection reads the encrypted mailbox as a new
        // process would. Remove only the fixture's own event, never other mail.
        let folder = URL.applicationSupportDirectory.appending(
            path: "NotificationMail/\(NoticeHub.environment)/install", directoryHint: .isDirectory)
        let reader = NoticeDatabase(folder: folder)
        let saved = try await reader.pending().filter { $0.body?["event"].text == event }
        for op in saved { try await reader.remove(op.id) }
        await reader.suspend()
        if expired {
            XCTAssertTrue(saved.isEmpty)
            XCTAssertEqual(hub.message, (L10n.usesChinese ? "通知已过期，请查看最新消息" : "Notification expired. Check recent messages"))
        } else if identifier == UNNotificationDismissActionIdentifier {
            XCTAssertTrue(saved.isEmpty)
            XCTAssertNil(hub.message)
        } else {
            XCTAssertNil(hub.message)
            XCTAssertEqual(saved.count, 1)
            let mail = try XCTUnwrap(saved.first)
            XCTAssertEqual(mail.path, "mail/inbox/")
            XCTAssertEqual(mail.body?["binding"].text, binding)
            XCTAssertEqual(mail.body?["request"], .null)
            XCTAssertEqual(mail.body?["route"], .null)
            XCTAssertNil(hub.link)
            hub.consumeInboxTap()
        }
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(probe.completions, [true], "Completion must be called exactly once, on the main thread")
    }

    @MainActor func testDetachedTapCompletesOnceOnMainAndPersistsOnlyInboxMetric() async throws {
        try await checkResponse()
    }

    @MainActor func testDetachedExpiredTapCompletesOnceOnMainWithoutMail() async throws {
        try await checkResponse(expired: true)
    }

    @MainActor func testDetachedDismissCompletesOnceOnMainWithoutMail() async throws {
        try await checkResponse(identifier: UNNotificationDismissActionIdentifier)
    }
}
