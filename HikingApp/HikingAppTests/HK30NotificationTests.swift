import Foundation
import UserNotifications
import XCTest

@testable import HikingApp

nonisolated final class HK30NotificationTests: XCTestCase {
    private let rowID = "00000000-0000-4000-8000-000000000001"
    private let event = "00000000-0000-4000-8000-000000000002"

    private func change(rev: Int, title: String = "行程更新") -> NoticeValue {
        [
            "id": .string(rowID), "revision": .string(String(rev)), "sort_at": .string(Date.now.ISO8601Format()),
            "title": .string(title), "scene": "plan.cancelled", "group": "trip", "read": .flag(false),
        ]
    }
    private func page(_ items: [NoticeValue], tombstones: [NoticeValue] = [], cursor: String = "delta1") -> NoticeValue
    {
        [
            "items": .list(items), "next_cursor": .string(cursor), "delta_cursor": .string(cursor),
            "tombstones": .list(tombstones),
            "has_more": .flag(false),
            "counters": ["chat_main": .number(8), "counter_rev": "2", "service_unread": .number(1)],
        ]
    }
    private var payload: [AnyHashable: Any] {
        [
            "v": 1, "event_ref": event, "route_ref": rowID, "binding_rev": "2", "action_ref": "demo_action_ref_test",
            "expires_at": Int(Date.now.timeIntervalSince1970) + 60,
        ]
    }

    @MainActor func testDeviceTokenPreservesLeadingZeroesAndVariableLength() {
        XCTAssertEqual(NoticeSession.hex(Data([0, 1, 15, 64, 128, 255])), "00010f4080ff")
        XCTAssertEqual(NoticeSession.hex(Data(repeating: 0xab, count: 46)).count, 92)
    }
    func testRejectUnknownPayloadAndArbitraryLink() {
        var data = payload
        data["route_ref"] = "https://example.com/secret"
        XCTAssertNil(NoticeCard(data, category: "HK_CHAT", local: false))
        XCTAssertNil(NoticeCard(payload, category: "UNTRUSTED", local: false))
        XCTAssertNil(NoticeCard(payload, category: "HK_READ", local: false, now: Date.now.addingTimeInterval(70)))
        data["route_ref"] = "reminder.test:local"
        XCTAssertNil(NoticeCard(data, category: "HK_OPEN", local: false))
        XCTAssertNotNil(NoticeCard(data, category: "HK_OPEN", local: true))
    }
    func testReplyRequiresAllowedActionAndStableMessageID() throws {
        let chat = try XCTUnwrap(NoticeCard(payload, category: "HK_CHAT", local: false))
        XCTAssertNil(chat.command(action: "HK_REPLY", input: "  "))
        XCTAssertNil(chat.command(action: "HK_REPLY", input: String(repeating: "🌳", count: 501)))
        let reply = try XCTUnwrap(chat.command(action: "HK_REPLY", input: "  收到  "))
        XCTAssertEqual(reply.body?["text"].text, "收到")
        XCTAssertEqual(reply.body?["client_message_id"].text, reply.id)
        XCTAssertNil(NoticeCard(payload, category: "HK_READ", local: false)?.command(action: "HK_REPLY", input: "收到"))
        let mark = try XCTUnwrap(chat.command(action: "HK_MARK", input: "无权内容"))
        XCTAssertEqual(mark.body?["text"], .null)
        XCTAssertEqual(mark.body?["upper_seq"], .null)
    }
    func testQuietTimeUsesSelectedZoneAndHalfOpenEdges() throws {
        let values: NoticeValue = ["enabled": .flag(true), "start": "22:00", "end": "08:00", "zone": "Asia/Shanghai"]
        for (utc, expected) in [("13:59", false), ("14:00", true), ("23:59", true), ("00:00", false)] {
            let at = try ChatWire.date("2026-12-22T" + utc + ":00Z")
            XCTAssertEqual(NoticeSession.quiet(at: at, settings: values), expected)
        }
    }
    func testOnePresentationPerGeneration() async throws {
        let db = NoticeDatabase(folder: nil)
        let first = try await db.claim("1:" + event)
        let duplicate = try await db.claim("1:" + event)
        let rotated = try await db.claim("2:" + event)
        XCTAssertTrue(first)
        XCTAssertFalse(duplicate)
        XCTAssertTrue(rotated)
    }
    func testOutOfOrderPageTombstoneAndUndo() async throws {
        let db = NoticeDatabase(folder: nil)
        try await db.merge(page([change(rev: 2)]), mode: "bootstrap")
        try await db.merge(page([change(rev: 1, title: "旧版本")]), mode: "older")
        let saved = try await db.recent()
        XCTAssertEqual(saved.first?["title"].text, "行程更新")
        try await db.merge(page([], tombstones: [["id": .string(rowID), "revision": "2"]]), mode: "delta")
        try await db.merge(page([change(rev: 2)]), mode: "older")
        let deleted = try await db.recent()
        XCTAssertTrue(deleted.isEmpty)
        try await db.merge(page([change(rev: 3)]), mode: "delta")
        let restored = try await db.recent()
        XCTAssertEqual(restored.count, 1)
    }
    func testBootstrapRollbackPreservesPendingAndCursor() async throws {
        let db = NoticeDatabase(folder: nil)
        try await db.merge(page([change(rev: 1)]), mode: "bootstrap")
        let op = NoticeCommand("read/", "POST", ["ids": .list([.string(rowID)])])
        try await db.enqueue(op)
        try await db.enqueue(op)
        do {
            try await db.merge(page([["id": "broken"]], cursor: "invalid"), mode: "bootstrap")
            XCTFail("Malformed pages must not replace the snapshot")
        } catch {}
        let recent = try await db.recent()
        let pending = try await db.pending()
        let cursor = try await db.get("delta")
        XCTAssertEqual(recent.count, 1)
        XCTAssertEqual(pending.map(\.id), [op.id])
        XCTAssertEqual(cursor.text, "delta1")
        await db.erase()
        do {
            _ = try await db.pending()
            XCTFail("retired stores cannot reopen")
        } catch {}
    }
    @MainActor func testWarmChatResumeSkipsOnlyRecentSuccessfulAutomaticNotificationReads() async {
        var reads = 0
        let session = makeSession { _ in
            reads += 1
            return self.page([])
        }
        defer { session.retire() }
        await session.restore()
        session.online = true
        await session.refresh(retainedConnection: true)
        session.verified = Date().addingTimeInterval(-8)
        await session.refresh(retainedConnection: true)
        XCTAssertEqual(reads, 1)
        await session.refresh()
        XCTAssertEqual(reads, 2)
        await session.refresh(force: true, retainedConnection: true)
        XCTAssertEqual(reads, 3)
        session.verified = Date().addingTimeInterval(-31)
        await session.refresh(retainedConnection: true)
        XCTAssertEqual(reads, 4)
    }

    @MainActor func testIncrementalSyncAndOneExpiredCursorReset() async throws {
        let url = URL(string: "https://example.invalid/")!
        let api = DestinationAPI(
            baseURL: url, accountID: 2,
            tokens: AuthTokenProvider(
                transport: URLSessionNetworkTransport(), baseURL: url, keychainService: UUID().uuidString))
        var modes: [String] = []
        let transport = NoticeTransport(api: api, generation: UUID()) { op in
            XCTAssertEqual(op.path, "sync/")
            let mode = try XCTUnwrap(op.body?["mode"].text)
            modes.append(mode)
            if mode == "delta" { throw NoticeFailure(status: 410, code: "CURSOR_EXPIRED") }
            return self.page([self.change(rev: 1)])
        }
        let session = NoticeSession(account: 2, scope: "test", db: NoticeDatabase(folder: nil), transport: transport)
        await session.restore()
        session.online = true
        await session.refresh()
        await session.refresh()
        XCTAssertEqual(modes, ["bootstrap"])
        await session.refresh(force: true)
        XCTAssertEqual(modes, ["bootstrap", "delta", "bootstrap"])
        XCTAssertEqual(session.notices.count, 1)
        await session.applyCounters(["counter_rev": "1", "chat_main": .number(99)])
        XCTAssertEqual(session.counters["chat_main"].integer, 8)
        await session.applyCounters(["counter_rev": "3", "chat_main": .number(4)])
        await session.applyCounters(["counter_rev": "4", "chat_main": .number(0)])
        XCTAssertEqual(session.counters["chat_main"].integer, 0)
        session.retire()
    }
    func testVersionsAreLosslessAndNotParsedFromMessageText() throws {
        let data = Data(#"{"counter_rev":"9223372036854775807","read":false,"chat_main":0}"#.utf8)
        let decoded = try JSONDecoder().decode(NoticeValue.self, from: data)
        XCTAssertEqual(decoded["counter_rev"].integer, Int.max)
        XCTAssertEqual(decoded["read"], .flag(false))
        XCTAssertEqual(decoded["chat_main"], .number(0))
        let body = ChatSend(clientMessageId: event, kind: "text", body: "@徒友")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let json = try JSONDecoder().decode(NoticeValue.self, from: encoder.encode(body))
        XCTAssertEqual(json["mention_author_ids"], .null)
    }
}

extension HK30NotificationTests {
    @MainActor func testNotificationPathsAreAlwaysPrivateInCommonTransport() {
        let url = URL(string: "https://example.invalid/api/v1/notifications/actions/?token=hidden")
        XCTAssertEqual(NetworkLogSanitizer.privateRoute(url), "/notifications/…")
    }

    func testOnlyLastRouteSurvivesAndReplayedActionHasOneDurableCommand() async throws {
        let db = NoticeDatabase(folder: nil)
        let first = NoticeCommand("resolve/", "POST", ["route_ref": .string(event)])
        let latest = NoticeCommand("resolve/", "POST", ["route_ref": .string(rowID)])
        try await db.transfer(first, unique: nil)
        try await db.transfer(latest, unique: nil)
        let command = NoticeCommand("actions/", "POST", ["action": "read"])
        try await db.transfer(command, unique: event)
        try await db.transfer(NoticeCommand("actions/", "POST", ["action": "read"]), unique: event)
        let ops = try await db.pending()
        XCTAssertEqual(ops.map(\.id), [latest.id, command.id])
    }

    @MainActor func testAccountSwitchRejectsStaleBinding() throws {
        let url = URL(string: "https://example.invalid/")!
        let api = DestinationAPI(
            baseURL: url, accountID: 42,
            tokens: AuthTokenProvider(
                transport: URLSessionNetworkTransport(), baseURL: url, keychainService: UUID().uuidString))
        let transport = NoticeTransport(api: api, generation: UUID())
        let session = NoticeSession(account: 42, scope: "test", db: NoticeDatabase(folder: nil), transport: transport)
        session.restored = true
        session.binding = "1"
        let card = try XCTUnwrap(NoticeCard(payload, category: "HK_CHAT", local: false))
        XCTAssertFalse(session.accepts(card))
        session.binding = "2"
        XCTAssertTrue(session.accepts(card))
        session.retire()
        XCTAssertFalse(session.accepts(card))
    }

    @MainActor func testOfflinePrivacyTighteningPersistsUntilServerConfirms() async throws {
        let url = URL(string: "https://example.invalid/")!
        let api = DestinationAPI(
            baseURL: url, accountID: 42,
            tokens: AuthTokenProvider(
                transport: URLSessionNetworkTransport(), baseURL: url, keychainService: UUID().uuidString))
        let db = NoticeDatabase(folder: nil)
        let transport = NoticeTransport(api: api, generation: UUID())
        let session = NoticeSession(account: 42, scope: "test", db: db, transport: transport)
        await session.restore()
        await session.change("in_app_banner", .flag(false))
        let restored = NoticeSession(account: 42, scope: "test", db: db, transport: transport)
        await restored.restore()
        XCTAssertEqual(restored.pendingCount, 1)
        XCTAssertFalse(restored.prefs["in_app_banner"].bool(true))
    }
}

extension HK30NotificationTests {
    @MainActor private func makeSession(
        permissions: NoticePermissions = .live,
        exchange: @escaping @MainActor (NoticeCommand) async throws -> NoticeValue
    ) -> NoticeSession {
        let base = URL(string: "https://notification.invalid/")!
        let api = DestinationAPI(
            baseURL: base, accountID: 9,
            tokens: AuthTokenProvider(
                transport: URLSessionNetworkTransport(), baseURL: base,
                keychainService: UUID().uuidString))
        let transport = NoticeTransport(api: api, generation: UUID(), exchange: exchange)
        return NoticeSession(
            account: 9, scope: "isolated", db: NoticeDatabase(folder: nil),
            transport: transport, permissions: permissions)
    }

    func testRetentionKeepsNewest2000AndPrunesExpired() async throws {
        let db = NoticeDatabase(folder: nil)
        let base = Date()
        var all = [NoticeValue]()
        for i in 0...2001 {
            var row = change(rev: i + 1)
            row["id"] = .string(UUID().uuidString)
            row["sort_at"] = .string(base.addingTimeInterval(-Double(i)).ISO8601Format())
            all.append(row)
        }
        for start in stride(from: 0, to: all.count, by: 30) {
            try await db.merge(page(Array(all.dropFirst(start).prefix(30))), mode: start == 0 ? "bootstrap" : "older")
        }
        let kept = try await db.recent(2100)
        XCTAssertEqual(kept, Array(all.prefix(2000)))
        var expired = change(rev: 1)
        expired["sort_at"] = .string(base.addingTimeInterval(-91 * 86400).ISO8601Format())
        try await db.merge(page([expired]), mode: "bootstrap")
        let empty = try await db.recent()
        XCTAssertTrue(empty.isEmpty)
    }

    @MainActor func testAutomaticPreferenceRefreshRetriesFailuresAndRespectsExplicitReads() async {
        var reads = 0
        let session = makeSession { command in
            XCTAssertEqual(command.path, "preferences/")
            reads += 1
            if reads == 1 { throw URLError(.timedOut) }
            return ["revision": .number(Int64(reads)), "values": ["in_app_banner": .flag(true)]]
        }
        defer { session.retire() }
        await session.restore()
        session.online = true
        await session.refreshPreferences(ifStale: true)
        await session.refreshPreferences(ifStale: true)
        XCTAssertEqual(reads, 2)
        await session.refreshPreferences(ifStale: true)
        XCTAssertEqual(reads, 2)
        await session.refreshPreferences()
        XCTAssertEqual(reads, 3)
        session.preferenceWindow.recordSuccess(at: .now.addingTimeInterval(-1801))
        await session.refreshPreferences(ifStale: true)
        XCTAssertEqual(reads, 4)
    }

    @MainActor func testMidPage410BootstrapKeepsReadQueueAndNewCursor() async throws {
        var calls = [String]()
        let service = makeSession { op in
            let mode = try XCTUnwrap(op.body?["mode"].text)
            calls.append(mode)
            if mode == "older" {
                XCTAssertEqual(op.body?["cursor"], "older1")
                throw NoticeFailure(status: 410, code: "CURSOR_EXPIRED")
            }
            var result = self.page([self.change(rev: calls.count)], cursor: "new-delta")
            if calls.count == 1 {
                result["next_cursor"] = "older1"
                result["has_more"] = .flag(true)
            }
            return result
        }
        defer { service.retire() }
        await service.restore()
        service.online = true
        await service.refresh()
        let read = NoticeCommand("read/", "POST", ["ids": .list([.string(rowID)])])
        try await service.db.enqueue(read)
        XCTAssertTrue(service.hasOlder)
        await service.refresh(older: true)
        XCTAssertFalse(service.hasOlder)
        XCTAssertEqual(calls, ["bootstrap", "older", "bootstrap"])
        XCTAssertEqual(service.entries.first?["revision"], "3")
        XCTAssertEqual(service.pendingIDs, [rowID])
        let cursor = try await service.db.get("delta")
        XCTAssertEqual(cursor, "new-delta")
    }

    @MainActor func testPermissionIntentOnlyAndRegistrationRetriesWithSameSession() async throws {
        var permission = "notDetermined"
        var registered = 0
        var asked = 0
        let permissions = NoticePermissions(
            read: { (permission, ["badge": "enabled", "alert": "enabled", "sound": "disabled"]) },
            request: { options in
                XCTAssertEqual(options, [.alert, .sound, .badge])
                asked += 1
                permission = "authorized"
                return true
            }, register: { registered += 1 })
        var commands = [NoticeCommand]()
        let service = makeSession(permissions: permissions) { op in
            commands.append(op)
            if op.method == "PUT" {
                return ["binding_rev": "9", "revoke_handle": "fake_revoke_ref"]
            }
            return [:]
        }
        let token = service.hub.token
        defer {
            service.retire()
            service.hub.token = token
        }
        service.hub.token = Data()
        service.online = true
        await service.inspectPermission()
        await service.subscription?.value
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(registered, 0)
        XCTAssertFalse(service.allowed)
        await service.ask()
        await service.subscription?.value
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(registered, 1)
        XCTAssertEqual(service.endpointState, "等待设备令牌")
        service.registrationFailed()
        XCTAssertNotNil(service.subscription)
        XCTAssertTrue(service.endpointState.hasPrefix("暂未连接"))
        service.hub.token = Data(repeating: 1, count: 32)
        service.updateRegistration(explicit: service.explicitPending)
        await service.subscription?.value
        XCTAssertEqual(service.binding, "9")
        XCTAssertEqual(service.endpointState, "已连接")
        XCTAssertEqual(commands.map(\.method), ["PATCH", "PATCH", "PUT"])
        XCTAssertEqual(commands.last?.body?["capabilities"]["sound"], "disabled")
        service.updateRegistration()
        await service.subscription?.value
        XCTAssertEqual(commands.count, 3)
    }

    @MainActor func testAlarmTriggerAndQuietAndCancelledPlan() throws {
        let service = makeSession { _ in
            XCTFail("No network allowed")
            return [:]
        }
        defer { service.retire() }
        let meet = try ChatWire.date("2035-12-22T04:30:00Z")
        var plan: NoticeValue = [
            "state": "confirmed", "plan_ref": .string(rowID),
            "meet_at": .string(meet.ISO8601Format()), "slots": .list(["local_2h"]), "route_ref": "r_opaque_action",
        ]
        XCTAssertEqual(NoticeSession.reminderDate(plan), meet.addingTimeInterval(-7200))
        XCTAssertTrue(service.alarmDescription(plan).contains((L10n.usesChinese ? "权限" : "access")))
        service.permission = "authorized"
        service.scheduled = [rowID]
        XCTAssertTrue(service.alarmDescription(plan).contains((L10n.usesChinese ? "仅此设备" : "This device only")))
        service.prefs["quiet"] = ["enabled": .flag(true), "start": "10:00", "end": "11:00", "zone": "Asia/Shanghai"]
        XCTAssertTrue(service.alarmDescription(plan).contains((L10n.usesChinese ? "免打扰" : "quiet hours")))
        plan["state"] = "cancelled"
        XCTAssertNil(NoticeSession.reminderDate(plan))
    }

    @MainActor func testInAppDedupeReadingSuppressionAndRecording() async {
        let session = makeSession { _ in
            XCTFail("No network allowed")
            return [:]
        }
        let hub = session.hub
        let active = hub.active
        let room = hub.visibleRoom
        let recording = hub.recording
        defer {
            session.retire()
            hub.active = active
            hub.visibleRoom = room
            hub.recording = recording
            hub.clearBanners()
        }
        hub.active = true
        hub.visibleRoom = rowID
        hub.recording = false
        await session.present(event: event, route: rowID, room: rowID, claim: false, scene: "im.direct")
        XCTAssertNil(hub.banner)
        hub.visibleRoom = nil
        await session.present(event: event, route: rowID, room: nil, claim: false, scene: "im.direct")
        XCTAssertNil(hub.banner)
        hub.recording = true
        await session.present(event: UUID().uuidString, route: rowID, room: nil, claim: false, scene: "social.mutual")
        XCTAssertNil(hub.banner)
        hub.recording = false
        await session.present(event: rowID, route: rowID, room: nil, claim: false, scene: "im.direct")
        XCTAssertEqual(hub.banner?.title, (L10n.usesChinese ? "\(L10n.appName)有新消息" : "New \(L10n.appName) Message"))
        var pos = ChatUnreadPosition()
        pos.append(event)
        pos.append(rowID)
        XCTAssertEqual(pos.first, event)
        XCTAssertEqual(pos.count, 2)
    }

    @MainActor func testRouteWhitelistAnchorAndUnauthorizedRecovery() async throws {
        let service = makeSession { _ in throw NoticeFailure(status: 404, code: "NOT_AVAILABLE") }
        let hub = service.hub
        let old = hub.link
        let message = hub.message
        defer {
            service.retire()
            hub.link = old
            hub.message = message
        }
        service.online = true
        for kind in [
            "chat", "requests", "plan", "approval", "invite", "trail", "profile", "route", "service", "settings",
        ] {
            service.open([
                "target": ["kind": .string(kind), "id": .string(rowID)],
                "anchor": ["message_ref": .string(event), "notice_id": .string(event)],
            ])
            let link = try XCTUnwrap(hub.link)
            XCTAssertEqual(link.kind, kind)
            XCTAssertEqual(link.target, rowID)
            XCTAssertEqual(link.notice, event)
            XCTAssertEqual(link.anchor, event)
        }
        service.open(["target": ["kind": "https", "id": .string(rowID)]])
        XCTAssertEqual(hub.link?.kind, "center")
        hub.link = nil
        await service.resolve(event)
        XCTAssertEqual(hub.link?.kind, "center")
        XCTAssertEqual(hub.message, (L10n.usesChinese ? "通知已失效或没有访问权限" : "Notification expired or access denied"))
    }

    @MainActor func testDisabledBadgeAndOtherDeviceCounterRegression() async throws {
        let session = makeSession { _ in
            XCTFail("No network allowed")
            return [:]
        }
        defer { session.retire() }
        session.capabilities["badge"] = "enabled"
        await session.applyCounters([
            "counter_rev": "10", "chat_main": .number(101), "requests": .number(13), "service_unread": .number(7),
        ])
        XCTAssertEqual(session.iconCount, 101)
        session.prefs["badge_enabled"] = .flag(false)
        XCTAssertEqual(session.iconCount, 0)
        session.prefs["badge_enabled"] = .flag(true)
        await session.applyCounters(["counter_rev": "12", "chat_main": .number(0)])
        await session.applyCounters(["counter_rev": "11", "chat_main": .number(8)])
        XCTAssertEqual(session.iconCount, 0)
        XCTAssertEqual(session.counters["counter_rev"], "12")
    }

    @MainActor func testActionsRequireUnlockAndRejectExpiredReplies() async throws {
        let categories = await UNUserNotificationCenter.current().notificationCategories()
        let chat = try XCTUnwrap(categories.first { $0.identifier == "HK_CHAT" })
        XCTAssertEqual(chat.actions.map(\.identifier), ["HK_REPLY", "HK_MARK"])
        XCTAssertTrue(chat.actions.first is UNTextInputNotificationAction)
        XCTAssertTrue(chat.actions.allSatisfy { $0.options.contains(.authenticationRequired) })
        XCTAssertEqual(categories.first { $0.identifier == "HK_READ" }?.actions.map(\.identifier), ["HK_MARK"])
        XCTAssertTrue(categories.first { $0.identifier == "HK_OPEN" }?.actions.isEmpty == true)
        let card = try XCTUnwrap(NoticeCard(payload, category: "HK_CHAT", local: false))
        XCTAssertNil(card.command(action: "HK_REPLY", input: "你好", now: Date().addingTimeInterval(61)))
    }
}

extension HK30NotificationTests {
    @MainActor func testMax32LocalRemindersReplacementAndSound() async throws {
        let session = makeSession { _ in
            XCTFail("No network allowed")
            return [:]
        }
        defer { session.retire() }
        session.permission = "authorized"
        let meet = try ChatWire.date("2035-12-23T01:00:00Z")
        for offset in (0..<33).reversed() {
            let id = String(offset)
            session.alarms.insert(id)
            session.reminders.append([
                "plan_ref": .string(id), "state": "confirmed", "slots": .list(["local_2h"]),
                "meet_at": .string(meet.addingTimeInterval(Double(offset) * 3600).ISO8601Format()),
                "time_rev": "1", "route_ref": "r_opaque_sample",
            ])
        }
        let before = session.upcomingReminders()
        XCTAssertEqual(before.map(\.1), (0..<32).map(String.init))
        XCTAssertEqual(before.first?.2, try ChatWire.date("2035-12-22T23:00:00Z"))
        XCTAssertTrue(session.alarmDescription(session.reminders[0]).contains("32"))
        session.alarms.remove("0")
        session.reminders[1]["time_rev"] = "2"
        session.reminders[1]["meet_at"] = .string(meet.addingTimeInterval(60).ISO8601Format())
        let changed = session.upcomingReminders()
        XCTAssertEqual(changed.count, 32)
        XCTAssertEqual(changed.first?.1, "31")
        XCTAssertEqual(changed.last?.1, "32")
        XCTAssertFalse(changed.contains { $0.0 == before.last?.0 })
        session.prefs["sound"] = .flag(false)
        XCTAssertTrue(session.upcomingReminders().allSatisfy { $0.0.hasSuffix(".silent") })
    }

    @MainActor func testConflictKeepsIntentAndDoesNotOverwriteOtherFields() async throws {
        var requests = [NoticeCommand]()
        let service = makeSession { op in
            requests.append(op)
            if op.method == "GET" { return ["revision": "3", "values": ["sound": .flag(true), "preview": "generic"]] }
            if op.revision == "1" { throw NoticeFailure(status: 409, code: "REV_CONFLICT") }
            return ["revision": "4", "values": ["sound": .flag(false), "preview": "generic"]]
        }
        defer { service.retire() }
        service.preferenceRevision = "1"
        await service.change("sound", .flag(false))
        XCTAssertTrue(requests.isEmpty)
        service.online = true
        await service.flush()
        XCTAssertEqual(service.preferenceConflict?["sound"], .flag(false))
        XCTAssertEqual(service.prefs["sound"], .flag(true))
        XCTAssertEqual(service.prefs["preview"], "generic")
        XCTAssertEqual(service.preferenceRevision, "3")
        await service.change("sound", .flag(false))
        XCTAssertEqual(requests.last?.body?["changes"], ["sound": .flag(false)])
        XCTAssertEqual(requests.last?.revision, "3")
        XCTAssertEqual(service.prefs["sound"], .flag(false))
        XCTAssertEqual(service.prefs["preview"], "generic")
    }

    @MainActor func testRetryActionFromReopenedStoreAndNoReplayAfterLogout() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let db = NoticeDatabase(folder: folder)
        let card = try XCTUnwrap(NoticeCard(payload, category: "HK_CHAT", local: false))
        let command = try XCTUnwrap(card.command(action: "HK_REPLY", input: "收到"))
        let unique = "reply-" + event
        try await db.transfer(command, unique: unique)
        await db.suspend()
        let replay = NoticeDatabase(folder: folder)
        let duplicate = try XCTUnwrap(card.command(action: "HK_REPLY", input: "收到"))
        try await replay.transfer(duplicate, unique: unique)
        let queue = try await replay.pending()
        XCTAssertEqual(queue.map(\.id), [command.id])
        XCTAssertEqual(queue.first?.body?["client_message_id"].text, command.id)
        await replay.erase()
        do {
            _ = try await replay.pending()
            XCTFail("Retired notification queues must not resume")
        } catch {}
    }

    @MainActor func testForegroundBothOrdersAndNoDuplicateBanners() async throws {
        let session = makeSession { op in
            if op.path == "resolve/" {
                XCTAssertEqual(op.body?["intent"], "inspect")
                return ["target": ["kind": "chat", "id": .string(self.rowID)]]
            }
            return [:]
        }
        let hub = session.hub
        let old = hub.active
        let room = hub.visibleRoom
        defer {
            session.retire()
            hub.active = old
            hub.visibleRoom = room
            hub.clearBanners()
        }
        hub.active = true
        hub.visibleRoom = rowID
        session.binding = "2"
        session.online = true
        session.restored = true
        for first in [true, false] {
            var data = payload
            let ref = UUID().uuidString
            data["event_ref"] = ref
            let card = try XCTUnwrap(NoticeCard(data, category: "HK_CHAT", local: false))
            if first { await session.acceptForeground(card) }
            await session.present(event: ref, route: rowID, room: rowID, claim: true, scene: "im.direct")
            if !first { await session.acceptForeground(card) }
            XCTAssertNil(hub.banner)
        }
    }

    @MainActor func testTenOfflineReentriesUse2000LocalRowsWithoutBootstrap() async throws {
        var modes = [String]()
        let service = makeSession { op in
            modes.append(op.body?["mode"].text ?? "")
            return self.page([], cursor: "delta-b")
        }
        defer { service.retire() }
        let base = Date()
        var rows = [NoticeValue]()
        for i in 0..<2000 {
            var item = change(rev: i + 1)
            item["id"] = .string(UUID().uuidString)
            item["sort_at"] = .string(base.addingTimeInterval(-Double(i)).ISO8601Format())
            rows.append(item)
        }
        try await service.db.merge(page(rows, cursor: "delta-a"), mode: "bootstrap")
        await service.restore()
        let started = Date()
        for _ in 0..<10 {
            await service.refresh()
            XCTAssertEqual(service.entries.count, 90)
            XCTAssertEqual(service.entries.first, rows.first)
        }
        XCTAssertTrue(modes.isEmpty)
        service.online = true
        await service.refresh()
        let timeline = try await service.db.recent(2000)
        XCTAssertEqual(timeline, rows)
        XCTAssertEqual(modes, ["delta"])
        let attachment = XCTAttachment(
            string:
                "10 offline refresh calls, 0 requests, 1 delta after reconnect, 2000 retained. Elapsed seconds including SQLite verification: \(Date().timeIntervalSince(started))"
        )
        attachment.name = "T29"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

extension HK30NotificationTests {
    @MainActor func testExpiredQuickReplyDoesNotResendAndFailureKeepsOnlyRoute() async throws {
        var count = 0
        let service = makeSession { op in
            count += 1
            XCTAssertEqual(op.path, "actions/")
            throw NoticeFailure(status: 410, code: "ACTION_EXPIRED")
        }
        defer {
            service.retire()
            service.hub.message = nil
        }
        var op = try XCTUnwrap(
            NoticeCard(payload, category: "HK_CHAT", local: false)?.command(action: "HK_REPLY", input: "敏感草稿"))
        op.routeRef = rowID
        service.online = true
        await service.submit(op)
        await service.flush()
        XCTAssertEqual(count, 1)
        XCTAssertEqual(service.failedAction?["route_ref"], .string(rowID))
        XCTAssertTrue(service.failedAction?["message"].text.contains((L10n.usesChinese ? "过期" : "expired")) == true)
        XCTAssertEqual(service.failedAction?["text"], .null)
        await service.clearFailedAction()
        XCTAssertNil(service.failedAction)
        let saved = try await service.db.get("failedAction")
        XCTAssertEqual(saved, .null)
    }

    @MainActor func testSnapshotReadDoesNotUseVisibleNewArrivals() async throws {
        let snapshot: NoticeValue = ["upper_seq": "50", "filter_hash": "fixed_filter"]
        let service = makeSession { op in
            XCTAssertEqual(op.method, "POST")
            XCTAssertEqual(op.path, "read/")
            XCTAssertEqual(op.body, ["snapshot": snapshot])
            return ["counters": ["counter_rev": "2", "service_unread": .number(1), "chat_main": .number(0)]]
        }
        defer { service.retire() }
        service.online = false
        await service.submit(.init("read/", "POST", ["snapshot": snapshot]))
        var later = change(rev: 51)
        later["id"] = .string(event)
        try await service.db.merge(page([later]), mode: "delta")
        service.online = true
        await service.flush()
        XCTAssertEqual(service.pendingCount, 0)
        XCTAssertEqual(service.entries.first, later)
        XCTAssertFalse(service.notices[0].read)
        XCTAssertEqual(service.counters["service_unread"], .number(1))
    }
}
