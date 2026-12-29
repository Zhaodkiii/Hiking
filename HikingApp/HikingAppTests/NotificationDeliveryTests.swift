import XCTest

@testable import HikingApp

@MainActor
private final class DeliveryClock {
    var date = Date(timeIntervalSince1970: 1_800_000_000)
}

@MainActor
private final class DeliveryFixture {
    let clock = DeliveryClock()
    let store = NotificationStore()
    let delivery: NotificationDeliveryCoordinator
    let client: any NotificationClient
    var presented: [String] = []
    var tapped: [String] = []
    var nativeAlertShown = false

    init(depth: Int = 16, realTime: Bool = false) {
        let metrics = NotificationMetricsStore()
        let inbox = NotificationInboxStore()
        let queue = NotificationQueue(maxQueueDepth: depth, metricsStore: metrics, inboxStore: inbox)
        delivery = NotificationDeliveryCoordinator(
            queue: queue, store: store, inboxStore: inbox, metricsStore: metrics, now: { [clock] in realTime ? Date.now : clock.date })
        client = DefaultNotificationClient(publishUseCase: PublishNotificationUseCase(deliveryCoordinator: delivery))
    }

    func banner(_ text: String, room: String? = nil, source: String = "push.chat", deadline: Double? = nil) {
        client.publish(NotificationIntent(
            message: text, level: .info, presentation: .banner, dedupeKey: text, source: source,
            autoDismissAfter: 4, expiresAt: deadline.map { clock.date.addingTimeInterval($0) }, coalescingKey: room,
            onPresent: { [weak self] in self?.presented.append(text) },
            onTap: { [weak self] in self?.tapped.append(text) }))
    }

    func advance(_ seconds: Double) {
        clock.date.addTimeInterval(seconds)
        delivery.startIfNeeded()
    }
}

nonisolated final class NotificationDeliveryTests: XCTestCase {
    @MainActor func testManualDismissAdvancesImmediatelyAndOldDismissCannotClearSuccessor() throws {
        let f = DeliveryFixture()
        f.banner("first")
        f.banner("next")
        let first = try XCTUnwrap(f.store.currentBanner?.id)
        XCTAssertEqual(f.presented, ["first"])
        f.store.dismissBanner(id: first)
        let next = try XCTUnwrap(f.store.currentBanner?.id)
        XCTAssertTrue(f.store.hasAction(id: next))
        XCTAssertFalse(f.store.hasAction(id: first))
        f.store.dismissBanner(id: first)
        f.store.activate(id: first)
        XCTAssertEqual(f.store.currentBanner?.id, next)
        f.store.activate(id: next)
        f.store.activate(id: next)
        XCTAssertEqual(f.tapped, ["next"])
        XCTAssertNil(f.store.currentMessage)
        f.banner("restarted")
        XCTAssertEqual(f.presented, ["first", "next", "restarted"])
    }

    @MainActor func testDuplicateSuppressionIncludesActivePendingAndRecentPerSource() {
        let f = DeliveryFixture()
        f.banner("one")
        f.banner("two")
        f.advance(2.5)
        f.banner("one")
        f.banner("two")
        f.banner("two", source: "push.service")
        XCTAssertEqual(f.store.metricsSnapshot.droppedDuplicateCount, 2)
        f.store.dismissBanner(id: nil)
        f.store.dismissBanner(id: nil)
        XCTAssertEqual(f.store.currentBanner?.source, "push.service")
        f.store.dismissBanner(id: nil)
        f.banner("two", source: "push.service")
        XCTAssertNil(f.store.currentMessage)
        f.advance(2.1)
        f.banner("two", source: "push.service")
        XCTAssertNotNil(f.store.currentBanner)
    }

    @MainActor func testCoalesceActiveAndQueuedRoomWithoutLeakingActions() throws {
        let f = DeliveryFixture()
        f.banner("a1", room: "a")
        let old = try XCTUnwrap(f.store.currentBanner?.id)
        f.banner("b1", room: "b")
        f.banner("a2", room: "a")
        f.banner("b2", room: "b")
        f.store.activate(id: old)
        XCTAssertTrue(f.tapped.isEmpty)
        XCTAssertEqual(f.store.currentBanner?.message, "a2")
        f.store.dismiss(coalescingKey: "a")
        XCTAssertEqual(f.store.currentBanner?.message, "b2")
        XCTAssertEqual(f.presented, ["a1", "a2", "b2"])
        f.banner("c", room: "c")
        f.store.dismiss(source: "push.chat")
        XCTAssertNil(f.store.currentMessage)
        XCTAssertEqual(f.presented.count, 3)
    }

    @MainActor func testWithdrawalIsScopedToExactSourceAndEventForActiveAndPending() throws {
        let f = DeliveryFixture()
        f.banner("first")
        let first = try XCTUnwrap(f.store.currentBanner?.id)
        f.banner("queued")
        f.banner("queued", source: "push.service")
        f.banner("last")
        f.store.dismiss(source: "push.service", dedupeKey: "first")
        f.store.dismiss(source: "push.chat", dedupeKey: "queued")
        XCTAssertEqual(f.store.currentBanner?.id, first)
        f.store.dismiss(source: "push.chat", dedupeKey: "first")
        f.store.activate(id: first)
        XCTAssertTrue(f.tapped.isEmpty)
        XCTAssertEqual(f.store.currentBanner?.source, "push.service")
        f.store.dismissBanner(id: nil)
        XCTAssertEqual(f.store.currentBanner?.message, "last")
        XCTAssertEqual(f.presented, ["first", "queued", "last"])
    }

    @MainActor func testPriorityPreemptionAndBoundedStableFIFO() {
        let f = DeliveryFixture(depth: 2)
        f.client.success("save")
        f.banner("chat")
        XCTAssertNil(f.store.currentToast)
        f.client.error("failed")
        XCTAssertEqual(f.store.currentBanner?.message, "failed")
        f.client.publish(NotificationIntent(message: "confirm", level: .info, presentation: .alert))
        f.client.info("discarded")
        f.banner("first")
        f.banner("second")
        f.banner("third")
        XCTAssertEqual(f.store.metricsSnapshot.droppedOverflowCount, 2)
        XCTAssertEqual(f.store.currentAlert?.message, "confirm")
        f.store.dismissAlert(id: nil)
        XCTAssertEqual(f.store.currentBanner?.message, "first")
        f.advance(4)
        XCTAssertEqual(f.store.currentBanner?.message, "second")
        f.advance(4)
        XCTAssertNil(f.store.currentMessage)
    }

    @MainActor func testQueuedAndExplicitExpirationNeverFireActionsEvenBeforeWakeUp() throws {
        let f = DeliveryFixture()
        f.store.setPresentationBlocked(true)
        f.banner("default")
        f.banner("short", deadline: 2)
        f.banner("already-expired", deadline: -1)
        f.advance(16)
        f.store.setPresentationBlocked(false)
        XCTAssertTrue(f.presented.isEmpty)
        f.banner("brief", deadline: 1)
        let id = try XCTUnwrap(f.store.currentBanner?.id)
        f.store.setVoiceOverEnabled(true)
        f.clock.date.addTimeInterval(2)
        XCTAssertFalse(f.store.hasAction(id: id))
        f.store.activate(id: id)
        XCTAssertNil(f.store.currentMessage)
        XCTAssertTrue(f.tapped.isEmpty)
        XCTAssertEqual(f.store.metricsSnapshot.droppedOtherCount, 3)
    }

    @MainActor func testInactiveBlockedAndVoiceOverPausesAreIndependent() throws {
        let f = DeliveryFixture()
        f.store.setSceneActive(false)
        f.store.setPresentationBlocked(true)
        f.banner("wait")
        f.store.setSceneActive(true)
        XCTAssertTrue(f.presented.isEmpty)
        f.store.setPresentationBlocked(false)
        let id = try XCTUnwrap(f.store.currentBanner?.id)
        f.advance(2)
        f.store.setInteractionPaused(true, id: id)
        f.store.setPresentationBlocked(true)
        f.advance(1)
        f.store.setPresentationBlocked(false)
        f.advance(10)
        f.store.setVoiceOverEnabled(true)
        f.store.setInteractionPaused(false, id: id)
        f.advance(10)
        f.store.setSceneActive(false)
        f.store.setVoiceOverEnabled(false)
        f.advance(1)
        f.store.setSceneActive(true)
        f.store.setPresentationBlocked(true)
        f.advance(1)
        XCTAssertNil(f.store.currentMessage)
        f.store.setPresentationBlocked(false)
        f.advance(1.5)
        XCTAssertEqual(f.store.currentBanner?.id, id)
        f.advance(0.5)
        XCTAssertNil(f.store.currentMessage)
        XCTAssertEqual(f.presented, ["wait"])
        XCTAssertEqual(f.store.metricsSnapshot.displayedCount, 1)
    }

    @MainActor func testBackgroundAndAccountChangeClearActionsHistoryAndDeduplication() throws {
        let f = DeliveryFixture()
        f.banner("private")
        f.banner("queued")
        let id = try XCTUnwrap(f.store.currentBanner?.id)
        f.store.enterBackground()
        f.banner("background")
        f.store.setSceneActive(true)
        XCTAssertNil(f.store.currentMessage)
        XCTAssertTrue(f.store.inboxItems.isEmpty)
        f.banner("private")
        f.store.activate(id: id)
        XCTAssertTrue(f.tapped.isEmpty)
        XCTAssertEqual(f.presented, ["private", "private"])
        XCTAssertEqual(f.store.inboxItems.first?.message, "")
        f.store.resetForAccountChange()
        XCTAssertNil(f.store.currentMessage)
        XCTAssertEqual(f.store.metricsSnapshot, .zero)
        f.banner("private")
        XCTAssertEqual(f.store.currentBanner?.message, "private")
    }

    @MainActor func testSignInPreservesOnlyLoginSuccessAcrossInitialAccountBinding() {
        let f = DeliveryFixture()
        f.banner("private")
        f.client.success("login", source: "auth.login")
        f.client.error("expired", source: "auth.login")
        f.store.resetForAccountChange(preservingSignInSuccess: true)
        XCTAssertEqual(f.store.currentToast?.message, "login")
        f.store.resetForAccountChange(preservingSignInSuccess: true)
        XCTAssertEqual(f.store.currentToast?.message, "login")
        f.advance(2)
        XCTAssertNil(f.store.currentMessage)
    }

    @MainActor func testReentrantActionCanPublishWithoutReactivatingDismissedEntry() throws {
        let f = DeliveryFixture()
        f.client.publish(NotificationIntent(message: "check", level: .warning, presentation: .alert, onTap: {
            [weak f] in f?.client.success("done")
        }))
        f.store.activate(id: try XCTUnwrap(f.store.currentAlert?.id))
        XCTAssertEqual(f.store.currentToast?.message, "done")
        f.advance(2)
        XCTAssertNil(f.store.currentMessage)
    }

    @MainActor func testNativeAlertCheckDefersCallbacksAndRetriesWithoutNewPublication() async {
        let f = DeliveryFixture(realTime: true)
        f.store.setPresentationBlockCheck { [weak f] in f?.nativeAlertShown == true }
        f.nativeAlertShown = true
        f.banner("wait")
        XCTAssertTrue(f.presented.isEmpty)
        XCTAssertNil(f.store.currentMessage)
        XCTAssertEqual(f.store.metricsSnapshot.displayedCount, 0)
        f.nativeAlertShown = false
        let deadline = Date.now.addingTimeInterval(4)
        while f.presented.isEmpty && Date.now < deadline {
            try? await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(f.presented, ["wait"])
        XCTAssertEqual(f.store.currentBanner?.message, "wait")
        f.nativeAlertShown = true
        f.banner("later")
        XCTAssertNil(f.store.currentMessage)
        f.store.setPresentationBlocked(true)
        f.store.setPresentationBlockCheck(nil)
        XCTAssertNil(f.store.currentMessage)
        f.store.setPresentationBlocked(false)
        XCTAssertEqual(f.store.currentBanner?.message, "wait")
        f.store.dismissBanner(id: nil)
        XCTAssertEqual(f.presented, ["wait", "later"])
    }

    @MainActor func testRealTimerDropsOnlyItsOwnPresentation() async throws {
        let f = DeliveryFixture(realTime: true)
        f.client.publish(NotificationIntent(message: "first", level: .info, autoDismissAfter: 0.4))
        f.store.dismissToast(id: nil)
        f.client.publish(NotificationIntent(message: "next", level: .info, autoDismissAfter: 0.8))
        let started = try XCTUnwrap(f.store.currentToast?.enqueuedAt)
        let deadline = started.addingTimeInterval(4)
        while f.store.currentToast != nil && Date.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        let dismissedAt = try XCTUnwrap(f.store.inboxItems.first?.dismissedAt)
        XCTAssertGreaterThanOrEqual(dismissedAt.timeIntervalSince(started), 0.79)
        XCTAssertNil(f.store.currentMessage)
    }
}
