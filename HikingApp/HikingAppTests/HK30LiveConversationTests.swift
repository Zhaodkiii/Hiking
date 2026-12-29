import SwiftUI
import UserNotifications
import XCTest

@testable import HikingApp

@MainActor private final class DirectNoticeFixture {
    let now = Date.now.ISO8601Format()
    let roomID = UUID().uuidString.lowercased()
    let peer = ChatAuthor(id: UUID().uuidString.lowercased(), name: "小林")
    let ids = (0..<3).map { _ in UUID().uuidString.lowercased() }
    let store: ChatStore
    let api: DestinationAPI
    var receipts = [Int]()
    var pauseRead = true
    var counterCalls = 0
    var cloudBadge = 1
    var team = false
    var behind = false
    var earlier = false
    var deltaCalls = 0
    var room: ChatRoom {
        ChatRoom(
            roomId: roomID, title: team ? "西山徒步队" : "小林", type: team ? "team" : "direct", state: "open", revision: 1,
            timezone: "Asia/Shanghai", capabilities: ["read", "send"], visibilityRevision: 1, serverTime: now,
            team: team ? ChatPlanInfo(planId: roomID, membershipEpoch: 1, members: [peer]) : nil,
            peer: team
                ? nil
                : ChatPeer(
                    contactId: peer.id, author: peer, isMutual: true, hasDialogue: true, chatMode: "mutual",
                    reserved: 0, canSend: true, foldMedia: false, relationRevision: 1, canInvite: false))
    }
    var texts: [ChatMessage] {
        ["明天早上几点集合？", "八点，在登山口见。", "我会提前十分钟到。"].enumerated().map { i, text in
            ChatMessage(
                id: ids[i], roomId: roomID, version: 1, publishSeq: String((behind ? 1 : 100) + i),
                author: i == 0 ? nil : peer,
                mine: i == 0,
                kind: "text", schemaVersion: 1, body: text, submittedAt: now, publishedAt: now,
                expiresAt: Date.now.addingTimeInterval(86400).ISO8601Format())
        }
    }
    func thread(read: Int) -> ChatThread {
        if behind {
            return ChatThread(
                roomId: roomID, type: room.type, title: room.title, folder: "main", latestAt: now,
                unread: max(0, 7 - read), pinned: false, muted: false, followed: false, lastReadSeq: String(read),
                visibilityRevision: 1, revision: read, projectionRev: 1, latestSeq: "7", latestId: ids[2],
                firstUnreadId: read < 7 ? ids[1] : nil, membershipEpoch: team ? 1 : nil)
        }
        return ChatThread(
            roomId: roomID, type: room.type, title: room.title, folder: "main", preview: "八点，在登山口见。", latestAt: now,
            unread: read == 100 ? 1 : 0, pinned: false, muted: false, followed: false, lastReadSeq: String(read),
            visibilityRevision: 1, revision: read - 99, projectionRev: 1, latestSeq: String(max(read, 101)),
            firstUnreadId: read == 100 ? ids[1] : nil, membershipEpoch: team ? 1 : nil)
    }
    init() throws {
        store = try ChatStore(directory: nil)
        let base = URL(string: "https://notification.invalid/")!
        api = DestinationAPI(
            baseURL: base, accountID: 7,
            tokens: .init(transport: URLSessionNetworkTransport(), baseURL: base, keychainService: UUID().uuidString),
            cloudAllowed: { false })
    }
    func chat(also other: DirectNoticeFixture? = nil) async throws -> ChatRuntime {
        if let other {
            try await store.history(
                .init(items: Array(other.texts.prefix(2)), watermark: "101", visibilityRevision: 1, serverTime: now),
                in: other.room)
        }
        try await store.history(
            .init(
                items: Array(texts.prefix(2)), nextCursor: earlier ? "previous" : nil, watermark: behind ? "2" : "101",
                visibilityRevision: 1, serverTime: now), in: room)
        let chat = ChatRuntime(
            api: api,
            exchange: { [self] method, path, _, body, _ in
                let encoder = JSONEncoder()
                encoder.keyEncodingStrategy = .convertToSnakeCase
                if path == "inbox/sync/" {
                    return try encoder.encode(
                        ChatInboxSync(
                            state: "snapshot", nextToken: "test", hasMore: false, visibilityRevision: 1,
                            serverTime: now,
                            upserts: [thread(read: behind ? 1 : 100), other?.thread(read: 100)].compactMap { $0 },
                            removals: [], invalidations: [])
                    )
                }
                if path == "rooms/\(roomID)/events/", behind {
                    deltaCalls += 1
                    try await Task.sleep(for: .milliseconds(140))
                    let events = (3...7).map { seq in
                        var item = texts[2]
                        item.publishSeq = String(seq)
                        if seq != 7 {
                            item.id = UUID().uuidString.lowercased()
                            item.body = "集合提醒 \(seq)"
                        }
                        return ChatEvent(
                            seq: String(seq), kind: "message.published", subjectId: item.id, version: 1, message: item)
                    }
                    return try encoder.encode(
                        ChatEvents(
                            events: events, scannedThrough: "7", watermark: "7", hasMore: false, visibilityRevision: 1))
                }
                if path.hasSuffix("/avatar-links/") { return Data(#"{"items":[]}"#.utf8) }
                if let other, path == "rooms/\(other.roomID)/me/", method == "PATCH" {
                    let request = try JSONDecoder().decode(NoticeValue.self, from: XCTUnwrap(body))
                    let seq = request["read_through"].integer
                    other.receipts.append(seq)
                    return try encoder.encode(other.thread(read: seq))
                }
                guard path == "rooms/\(roomID)/me/", method == "PATCH" else { throw URLError(.notConnectedToInternet) }
                let request = try JSONDecoder().decode(NoticeValue.self, from: XCTUnwrap(body))
                let seq = request["read_through"].integer
                receipts.append(seq)
                let until = Date.now.addingTimeInterval(5)
                while pauseRead && Date.now < until { try await Task.sleep(for: .milliseconds(10)) }
                cloudBadge = 0
                return try encoder.encode(thread(read: seq))
            }, store: store)
        try await chat.refreshThreads()
        try await chat.open(roomID: roomID)
        return chat
    }
    func notices(_ send: (@MainActor (NoticeCommand) async throws -> NoticeValue)? = nil) -> NoticeSession {
        let task = NoticeTransport(
            api: api, generation: UUID(),
            exchange: send ?? { [self] op in
                XCTAssertEqual(op.path, "counters/")
                counterCalls += 1
                return ["chat_main": .number(Int64(cloudBadge)), "counter_rev": "5"]
            })
        let service = NoticeSession(
            account: 7, scope: "isolated", db: NoticeDatabase(folder: nil), transport: task,
            permissions: NoticePermissions(
                read: { ("authorized", ["badge": "enabled"]) },
                request: { _ in
                    XCTFail("Permission should not be requested")
                    return false
                }, register: {}))
        service.online = true
        service.counters = ["chat_main": .number(1), "counter_rev": "4"]
        service.capabilities["badge"] = "enabled"
        return service
    }
    func wait(until: () -> Bool) async throws {
        let end = Date.now.addingTimeInterval(3)
        while !until(), Date.now < end { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertTrue(until())
    }
}

@Observable @MainActor private final class NoticeNavigationDriver {
    var link: NoticeLink?
}

private struct NoticeNavigationHost: View {
    let driver: NoticeNavigationDriver
    let api: DestinationAPI
    @State private var path = NavigationPath()
    var body: some View {
        NavigationStack(path: $path) {
            Text((L10n.usesChinese ? "消息" : "Messages"))
                .navigationDestination(for: NoticeLink.self) { link in
                    NoticeDestinationView(link: link, api: api, planning: .init(), signIn: {}, chooseRoute: { _ in })
                        .id(link.id)
                }
        }
        .onChange(of: driver.link, initial: true) { _, next in
            guard let next else { return }
            NoticeHub.shared.focus = next
            if NoticeHub.shared.visibleRoom != next.target { path = NavigationPath([next]) }
        }
    }
}

nonisolated final class HK30LiveConversationTests: XCTestCase {
    @MainActor private func capture(_ name: String, window: UIWindow) async throws {
        try await Task.sleep(for: .milliseconds(260))
        let frame = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            for case let surface as FeedbackWindow in window.windowScene?.windows ?? [] where !surface.isHidden {
                XCTAssertTrue(surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true))
            }
        }
        XCTAssertGreaterThan(try XCTUnwrap(frame.pngData()).count, 12000)
        let attachment = XCTAttachment(image: frame)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
    @MainActor func testColdPushWithOnlyTwoCachedMessagesReadsSeventhInDirectAndTeamTimeline() async throws {
        for team in [false, true] {
            let fixture = try DirectNoticeFixture()
            fixture.behind = true
            fixture.team = team
            fixture.pauseRead = false
            let chat = try await fixture.chat()
            XCTAssertEqual(chat.messages.count, 2)
            let service = fixture.notices()
            let hub = NoticeHub.shared
            let previous = hub.current
            let focus = hub.focus
            let link = hub.link
            hub.current = service
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            defer {
                window.isHidden = true
                window.rootViewController = nil
                hub.current = previous
                hub.focus = focus
                hub.link = link
                chat.stop()
                service.retire()
            }
            service.open([
                "target": ["kind": "chat", "id": .string(fixture.roomID)],
                "anchor": ["message_ref": .string(fixture.ids[2]), "publish_seq": "7"],
            ])
            XCTAssertEqual(hub.link?.published, 7)
            hub.focus = try XCTUnwrap(hub.link)
            hub.link = nil
            let root = NavigationStack { HikingChatConversation(roomID: fixture.roomID) }
                .environment(chat).environment(\.scenePhase, .active)
                .environment(\.locale, Locale(identifier: "zh_CN"))
            window.rootViewController = UIHostingController(rootView: root)
            window.makeKeyAndVisible()
            try await fixture.wait { hub.focus == nil && fixture.counterCalls > 0 }
            XCTAssertNil(window.rootViewController?.presentedViewController)
            XCTAssertEqual(chat.messages.count, 7)
            XCTAssertEqual(chat.messages.last?.id, fixture.ids[2])
            XCTAssertEqual(fixture.deltaCalls, 1)
            XCTAssertEqual(fixture.receipts, [7])
            XCTAssertNil(chat.unreadMarker(in: fixture.roomID))
            XCTAssertEqual(chat.badge, 0)
            XCTAssertEqual(service.iconCount, 0)
            XCTAssertTrue(chat.activeRoom?.chatAllowsSend == true)
            try await capture(team ? "HK30-R3-anchor-team" : "HK30-R3-anchor-direct", window: window)
        }
    }

    @MainActor func testPushJoinsOngoingPullAndOnlyOldAnchorsUseArchive() async throws {
        let fixture = try DirectNoticeFixture()
        fixture.behind = true
        let chat = try await fixture.chat()
        defer { chat.stop() }
        let started = Task { await chat.refreshOutingMessages(in: fixture.roomID) }
        try await fixture.wait { fixture.deltaCalls == 1 }
        let found = await chat.locate(fixture.ids[2], in: fixture.roomID, published: 7)
        await started.value
        guard case .timeline(let item) = found else { return XCTFail("Push must wait for the running pull") }
        XCTAssertEqual(item.publishSeq, "7")
        XCTAssertEqual(fixture.deltaCalls, 1)
        let older = try DirectNoticeFixture()
        older.earlier = true
        let other = try await older.chat()
        defer { other.stop() }
        let prior = await other.locate(older.ids[2], in: older.roomID, published: 50)
        guard case .archive = prior else { return XCTFail("Old anchor should open historical context") }
        let absent = await other.locate(older.ids[2], in: older.roomID, published: 102)
        guard case .missing = absent else { return XCTFail("A future sequence must never open archive on error") }
    }

    @MainActor func testTappingTeamPushWhileDirectHistoryIsPresentedMovesToTeamTimeline() async throws {
        let direct = try DirectNoticeFixture()
        direct.earlier = true
        direct.pauseRead = false
        let team = try DirectNoticeFixture()
        team.team = true
        let chat = try await direct.chat(also: team)
        let hub = NoticeHub.shared
        let focus = hub.focus
        let visible = hub.visibleRoom
        hub.visibleRoom = nil
        let driver = NoticeNavigationDriver()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            hub.focus = focus
            hub.visibleRoom = visible
            chat.stop()
        }
        let root = NoticeNavigationHost(driver: driver, api: direct.api)
            .environment(chat).environment(\.scenePhase, .active)
            .environment(\.locale, Locale(identifier: "zh_CN"))
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
        driver.link = NoticeLink(kind: "chat", target: direct.roomID, anchor: direct.ids[1], published: 101)
        try await direct.wait { direct.receipts == [101] && hub.visibleRoom == direct.roomID && chat.badge == 1 }
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertTrue(chat.hasEarlier)
        driver.link = NoticeLink(kind: "chat", target: direct.roomID, anchor: direct.ids[2], published: 50)
        try await direct.wait { window.rootViewController?.presentedViewController != nil }
        try await Task.sleep(for: .milliseconds(550))
        XCTAssertNotNil(window.rootViewController?.presentedViewController)
        driver.link = NoticeLink(kind: "chat", target: team.roomID, anchor: team.ids[1], published: 101)
        try await direct.wait {
            hub.visibleRoom == team.roomID && hub.focus == nil && team.receipts == [101] && chat.badge == 0
                && window.rootViewController?.presentedViewController == nil
        }
        XCTAssertEqual(chat.activeRoom?.id, team.roomID)
        XCTAssertEqual(chat.messages.map(\.id), Array(team.ids.prefix(2)))
        XCTAssertEqual(chat.badge, 0)
        try await capture("HK30-R3-anchor-switch", window: window)
    }

    @MainActor func testDirectConversationRemovesDividerAndBadgeAfterVisibleRead() async throws {
        let fixture = try DirectNoticeFixture()
        let chat = try await fixture.chat()
        let service = fixture.notices()
        let hub = NoticeHub.shared
        let previous = hub.current
        hub.current = service
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer {
            fixture.pauseRead = false
            window.isHidden = true
            window.rootViewController = nil
            hub.current = previous
            chat.stop()
            service.retire()
        }
        XCTAssertEqual(chat.unreadMarker(in: fixture.roomID), fixture.ids[1])
        let root = NavigationStack { HikingChatConversation(roomID: fixture.roomID) }
            .environment(chat).environment(\.scenePhase, .active)
            .environment(\.locale, Locale(identifier: "zh_CN"))
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
        try await fixture.wait { !fixture.receipts.isEmpty }
        try await capture("HK30-R3-unread", window: window)
        fixture.pauseRead = false
        try await fixture.wait { fixture.counterCalls > 0 }
        XCTAssertEqual(fixture.receipts, [101])
        XCTAssertNil(chat.unreadMarker(in: fixture.roomID, entry: fixture.ids[1]))
        XCTAssertEqual(chat.badge, 0)
        XCTAssertEqual(service.iconCount, 0)
        XCTAssertTrue(chat.activeRoom?.chatAllowsSend == true)
        try await capture("HK30-R3-read", window: window)
        let message = fixture.texts[2]
        let event = ChatEvent(
            seq: "102", kind: "message.published", subjectId: message.id, version: 1, message: message)
        try await fixture.store.events(
            ChatEvents(events: [event], scannedThrough: "102", watermark: "102", hasMore: false, visibilityRevision: 1),
            in: fixture.room, after: 101)
        try await chat.publish(fixture.room)
        try await fixture.wait { fixture.receipts == [101, 102] }
        XCTAssertNil(chat.unreadMarker(in: fixture.roomID))
        XCTAssertEqual(chat.messages.last?.id, message.id)
        try await capture("HK30-R3-active", window: window)
    }

    @MainActor func testInFlightReadFinishesBothVisibleBoundsAndIgnoresStaleDelta() async throws {
        let fixture = try DirectNoticeFixture()
        let chat = try await fixture.chat()
        defer {
            fixture.pauseRead = false
            chat.stop()
        }
        let first = Task { try await chat.read(through: 101) }
        try await fixture.wait { fixture.receipts == [101] }
        let message = fixture.texts[2]
        let event = ChatEvent(
            seq: "102", kind: "message.published", subjectId: message.id, version: 1, message: message)
        try await fixture.store.events(
            ChatEvents(events: [event], scannedThrough: "102", watermark: "102", hasMore: false, visibilityRevision: 1),
            in: fixture.room, after: 101)
        try await chat.publish(fixture.room)
        try await chat.read(through: 102)
        fixture.pauseRead = false
        try await first.value
        XCTAssertEqual(fixture.receipts, [101, 102])
        XCTAssertEqual(chat.threads.first?.lastReadSeq, "102")
        let stale = ChatInboxSync(
            state: "changed", nextToken: "older", hasMore: false, visibilityRevision: 1, serverTime: fixture.now,
            upserts: [fixture.thread(read: 100)], removals: [], invalidations: [])
        let page = try await fixture.store.apply(stale, stream: "delta", initial: false, limit: 30)
        XCTAssertEqual(page.threads.first?.lastReadSeq, "102")
        XCTAssertEqual(page.threads.first?.unread, 0)
        let pending = try await fixture.store.reads()
        XCTAssertTrue(pending.isEmpty)
    }

    @MainActor func testRevalidatedTokenAfterLoginCoalescesSimultaneousCallbacks() async throws {
        let fixture = try DirectNoticeFixture()
        let hub = NoticeHub.shared
        let previous = hub.current
        let token = hub.token
        hub.token = Data()
        var commands = [NoticeCommand]()
        let service = fixture.notices { op in
            commands.append(op)
            if op.method == "PATCH" { return ["refresh_required": .flag(true)] }
            return ["binding_rev": "8", "revoke_handle": "fake_handle"]
        }
        hub.current = service
        defer {
            hub.current = previous
            hub.token = token
            service.retire()
        }
        service.binding = "7"
        await service.inspectPermission()
        await service.subscription?.value
        XCTAssertTrue(service.binding.isEmpty)
        let data = Data(repeating: 23, count: 32)
        for _ in 0..<8 { hub.registered(data) }
        await service.subscription?.value
        XCTAssertEqual(commands.map(\.method), ["PATCH", "PUT"])
        XCTAssertEqual(commands.last?.body?["installation_id"], .string(NoticeHub.installation))
        XCTAssertEqual(commands.last?.body?["explicit_enable"], .null)
        XCTAssertEqual(service.binding, "8")
        let refreshed = NoticeSession(
            account: 7, scope: "isolated", db: service.db, transport: service.transport,
            permissions: service.permissions)
        defer { refreshed.retire() }
        await refreshed.restore()
        refreshed.online = true
        hub.current = refreshed
        await refreshed.inspectPermission()
        await refreshed.subscription?.value
        XCTAssertEqual(commands.map(\.method), ["PATCH", "PUT", "PUT"])
        XCTAssertNotNil(NoticeDiagnostics.reason("channel_disabled"))
        XCTAssertNil(NoticeDiagnostics.reason("none"))
    }

    @MainActor func testNewTapSuppressesAnOlderInFlightResolution() async throws {
        let fixture = try DirectNoticeFixture()
        var responses = [String]()
        let hub = NoticeHub.shared
        let oldLink = hub.link
        hub.link = nil
        let service = fixture.notices { op in
            let ref = try XCTUnwrap(op.body?["route_ref"].text)
            responses.append(ref)
            if ref == fixture.ids[0] {
                let deadline = Date.now.addingTimeInterval(3)
                while fixture.pauseRead && Date.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            } else {
                XCTAssertNil(hub.link)
            }
            return [
                "target": ["kind": "chat", "id": .string(fixture.roomID)], "anchor": ["message_ref": .string(ref)],
            ]
        }
        defer {
            hub.link = oldLink
            service.retire()
        }
        let first = Task { await service.resolve(fixture.ids[0]) }
        try await fixture.wait { !responses.isEmpty }
        await service.resolve(fixture.ids[1])
        fixture.pauseRead = false
        await first.value
        try await fixture.wait { hub.link != nil }
        XCTAssertEqual(responses, Array(fixture.ids.prefix(2)))
        XCTAssertEqual(hub.link?.anchor, fixture.ids[1])
        XCTAssertEqual(hub.link?.target, fixture.roomID)
    }
}

extension HK30LiveConversationTests {
    @MainActor func testDiagnosticsBoundWithSuspendedProviderShowsReason() async throws {
        let fixture = try DirectNoticeFixture()
        let session = fixture.notices { op in
            if op.path == "devices/" { return ["items": .list([])] }
            XCTAssertEqual(op.path, "diagnostics/")
            return [
                "binding_ready": .flag(true), "channel_enabled": .flag(false), "readiness": .flag(false),
                "reason": "channel_disabled",
            ]
        }
        session.endpointState = "已连接"
        session.permission = "authorized"
        session.capabilities = [
            "alert": "enabled", "sound": "enabled", "badge": "enabled", "lock_screen": "enabled",
            "notification_center": "enabled",
        ]
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            session.retire()
        }
        let root = NavigationStack { NoticeDiagnostics(service: session) }
            .environment(\.locale, Locale(identifier: "zh_CN"))
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
        try await fixture.wait { session.diagnostics != .null }
        XCTAssertEqual(session.endpointState, "已连接")
        XCTAssertTrue(session.diagnostics["binding_ready"].bool())
        XCTAssertFalse(session.diagnostics["readiness"].bool())
        try await capture("HK30-R3-diagnostics", window: window)
    }
}

extension HK30LiveConversationTests {
    @MainActor private func scrollViews(_ view: UIView) -> [UIScrollView] {
        var result = [UIScrollView]()
        if let scroll = view as? UIScrollView { result.append(scroll) }
        for child in view.subviews { result += scrollViews(child) }
        return result
    }
    @MainActor func testReadingHistoryKeepsViewportAndDoesNotAcknowledgeNewBubble() async throws {
        let fixture = try DirectNoticeFixture()
        let chat = try await fixture.chat()
        let hub = NoticeHub.shared
        let original = hub.current
        let active = hub.active
        let service = fixture.notices()
        hub.current = service
        hub.active = true
        fixture.pauseRead = false
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            hub.active = active
            hub.current = original
            hub.clearBanners()
            service.retire()
            chat.stop()
        }
        var events = [ChatEvent]()
        for seq in 102...138 {
            var item = fixture.texts[2]
            item.publishSeq = String(seq)
            item.id = UUID().uuidString
            item.body = "徒步路线讨论 · 第 \(seq - 101) 条"
            events.append(
                ChatEvent(
                    seq: item.publishSeq, kind: "message.published", subjectId: item.id, version: 1, message: item))
        }
        try await fixture.store.events(
            ChatEvents(events: events, scannedThrough: "138", watermark: "138", hasMore: false, visibilityRevision: 1),
            in: fixture.room, after: 101)
        try await chat.publish(fixture.room)
        try await chat.read()
        XCTAssertEqual(fixture.receipts, [138])
        let root = NavigationStack { HikingChatConversation(roomID: fixture.roomID) }
            .environment(chat).environment(\.scenePhase, .active).environment(\.locale, Locale(identifier: "zh_CN"))
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(700))
        let scroll = try XCTUnwrap(
            scrollViews(window).first { $0.frame.height > 280 && $0.contentSize.height > $0.frame.height + 250 })
        scroll.setContentOffset(CGPoint(x: 0, y: 200), animated: true)
        try await Task.sleep(for: .milliseconds(400))
        try await capture("HK30-R3-history-before", window: window)
        let before = scroll.contentOffset.y
        XCTAssertGreaterThan(scroll.contentSize.height - scroll.bounds.height - before, 150)
        let debug = XCTAttachment(
            string: scrollViews(window).map {
                String(describing: type(of: $0)) + " frame " + String(describing: $0.frame) + " offset "
                    + String(describing: $0.contentOffset) + " size " + String(describing: $0.contentSize)
            }.joined(separator: "\n"))
        debug.lifetime = .keepAlways
        add(debug)
        var latest = fixture.texts[2]
        latest.id = UUID().uuidString
        latest.publishSeq = "139"
        latest.body = "新消息不会打断你阅读"
        let event = ChatEvent(seq: "139", kind: "message.published", subjectId: latest.id, version: 1, message: latest)
        try await fixture.store.events(
            ChatEvents(events: [event], scannedThrough: "139", watermark: "139", hasMore: false, visibilityRevision: 1),
            in: fixture.room, after: 138)
        try await chat.publish(fixture.room)
        await service.present(
            event: latest.id, route: fixture.ids[0], room: fixture.roomID, claim: false, scene: "im.direct")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(fixture.receipts, [138])
        XCTAssertNil(hub.banner)
        XCTAssertEqual(scroll.contentOffset.y, before, accuracy: 2)
        try await capture("HK30-R3-history", window: window)
    }

    @MainActor func testTapSurvivesColdMailboxAndBindsToMatchingAccount() async throws {
        let fixture = try DirectNoticeFixture()
        let hub = NoticeHub.shared
        let original = NoticeHub.shared.current
        let oldLink = NoticeHub.shared.link
        hub.current = nil
        hub.link = nil
        var routes = [String]()
        var metrics = [String]()
        let service = fixture.notices { op in
            if op.path == "events/" {
                metrics += op.body?["items"].values.map { $0["kind"].text } ?? []
                return [:]
            }
            XCTAssertEqual(op.path, "resolve/")
            XCTAssertEqual(op.body?["intent"], "open")
            XCTAssertEqual(op.body?["installation_id"], .string(NoticeHub.installation))
            routes.append(op.body?["route_ref"].text ?? "")
            return [
                "target": ["kind": "chat", "id": .string(fixture.roomID)],
                "anchor": ["message_ref": .string(fixture.ids[1]), "publish_seq": "101"],
            ]
        }
        defer {
            hub.current = original
            hub.link = oldLink
            service.retire()
        }
        let card = try XCTUnwrap(
            NoticeCard(
                [
                    "v": 1, "binding_rev": "9876", "event_ref": fixture.ids[0], "route_ref": fixture.ids[2],
                    "expires_at": Date.now.timeIntervalSince1970 + 300,
                ], category: "HK_OPEN", local: false))
        await hub.respond(card, identifier: UNNotificationDefaultActionIdentifier, input: nil)
        XCTAssertTrue(routes.isEmpty)
        await service.restore()
        hub.current = service
        await hub.drainMail()
        XCTAssertTrue(routes.isEmpty)
        service.online = false
        service.binding = "9876"
        await hub.drainMail()
        XCTAssertTrue(routes.isEmpty && metrics.isEmpty)
        service.online = true
        await service.flush()
        try await fixture.wait { hub.link != nil && metrics.contains("opened") && metrics.contains("route_ok") }
        XCTAssertEqual(metrics.filter { $0 == "opened" }.count, 1)
        XCTAssertEqual(routes, [fixture.ids[2]])
        XCTAssertEqual(hub.link?.target, fixture.roomID)
        XCTAssertEqual(hub.link?.anchor, fixture.ids[1])
        await hub.drainMail()
        XCTAssertEqual(routes.count, 1)
    }

    @MainActor func testInboxTapWithSuspendedRoomShowsCacheWhileCloudIsUnavailable() async throws {
        let fixture = try DirectNoticeFixture()
        let runtime = try await fixture.chat()
        defer { runtime.stop() }
        XCTAssertNotNil(runtime.activeRoom)
        let initial = runtime.threads
        XCTAssertEqual(initial.count, 1)
        runtime.stop()
        runtime.prepareForInbox()
        await runtime.start(localOnly: true)
        await Task.yield()
        XCTAssertEqual(runtime.threads, initial)
        XCTAssertEqual(runtime.badge, 1)
        XCTAssertNil(runtime.activeRoom)
        XCTAssertTrue(runtime.messages.isEmpty)
        XCTAssertTrue(fixture.receipts.isEmpty)
    }

    @MainActor func testChatAndTeamTapOpenOnlyInboxBeforeValidationWithoutReading() async throws {
        let fixture = try DirectNoticeFixture()
        let hub = NoticeHub()
        var metrics = [String]()
        let service = fixture.notices { op in
            XCTAssertEqual(op.path, "events/", "No resolve, actions or reads for an inbox tap")
            metrics += op.body?["items"].values.map { $0["kind"].text } ?? []
            return [:]
        }
        defer { service.retire() }
        service.online = false
        for category in ["HK_CHAT", "HK_READ"] {
            let card = try XCTUnwrap(NoticeCard([
                "v": 1, "binding_rev": "9876", "event_ref": UUID().uuidString, "route_ref": fixture.ids[2],
                "action_ref": UUID().uuidString, "expires_at": Date.now.timeIntervalSince1970 + 300,
            ], category: category, local: false))
            hub.focus = .init(kind: "chat", target: fixture.roomID)
            await hub.respond(card, identifier: UNNotificationDefaultActionIdentifier, input: nil)
            XCTAssertNotNil(hub.inboxTap)
            XCTAssertNil(hub.link)
            XCTAssertNil(hub.focus)
            hub.consumeInboxTap()
            if hub.current == nil {
                await service.restore()
                service.binding = "9876"
                hub.current = service
            }
            await hub.drainMail()
            XCTAssertNil(hub.inboxTap)
            XCTAssertTrue(metrics.isEmpty)
        }
        let queued = try await service.db.pending()
        XCTAssertEqual(queued.map(\.path), ["events/", "events/"])
        service.online = true
        await service.flush()
        XCTAssertEqual(metrics, ["opened", "opened"])
        XCTAssertNil(hub.link)
        XCTAssertNil(hub.inboxTap)
        XCTAssertTrue(fixture.receipts.isEmpty)
    }

    @MainActor func testSceneAndDelegateCoalesceOneOpenAndRetryAfterTransportLoss() async throws {
        let fixture = try DirectNoticeFixture()
        let hub = NoticeHub()
        var attempts = [String]()
        let service = fixture.notices { op in
            XCTAssertEqual(op.path, "events/")
            attempts.append(op.id)
            if attempts.count == 1 { throw URLError(.timedOut) }
            return ["accepted_count": .number(1)]
        }
        defer { service.retire() }
        await service.restore()
        hub.current = service
        service.binding = "9876"
        service.online = false
        let card = try XCTUnwrap(NoticeCard([
            "v": 1, "binding_rev": "9876", "event_ref": fixture.ids[0], "route_ref": fixture.ids[2],
            "action_ref": UUID().uuidString, "expires_at": Date.now.timeIntervalSince1970 + 300,
        ], category: "HK_CHAT", local: false))
        hub.prepareInboxTap(card)
        XCTAssertNotNil(hub.inboxTap)
        hub.consumeInboxTap()
        for _ in 0..<2 { await hub.respond(card, identifier: UNNotificationDefaultActionIdentifier, input: nil) }
        XCTAssertNil(hub.inboxTap)
        XCTAssertTrue(service.seenEvents.contains(card.event))
        let wouldShow = try await service.db.claim("show:9876:" + card.event)
        XCTAssertFalse(wouldShow)
        service.online = true
        await service.flush()
        XCTAssertNil(service.queueMessage)
        let waiting = try await service.db.pending()
        XCTAssertEqual(waiting.count, 1)
        await service.flush()
        let complete = try await service.db.pending()
        XCTAssertTrue(complete.isEmpty)
        XCTAssertEqual(attempts.count, 2)
        XCTAssertEqual(attempts.first, attempts.last)
    }

    @MainActor func testInboxBannerSupersedesPendingDetailWithoutConsumingUnread() async throws {
        let fixture = try DirectNoticeFixture()
        let hub = NoticeHub.shared
        let original = hub.current
        let oldLink = hub.link
        hub.link = nil
        var started = false
        let service = fixture.notices { op in
            if op.path == "events/" { return [:] }
            XCTAssertEqual(op.path, "resolve/")
            started = true
            let deadline = Date.now.addingTimeInterval(3)
            while fixture.pauseRead && Date.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            return ["target": ["kind": "plan", "id": .string(fixture.ids[2])]]
        }
        hub.current = service
        defer {
            hub.current = original
            hub.link = oldLink
            hub.consumeInboxTap()
            service.retire()
        }
        let older = Task { await service.resolve(fixture.ids[0]) }
        try await fixture.wait { started }
        hub.tapBanner(.init(group: fixture.roomID, id: fixture.ids[1], route: fixture.ids[2],
                            title: "徒步有新消息", opensInbox: true))
        fixture.pauseRead = false
        await older.value
        XCTAssertNil(hub.link)
        XCTAssertTrue(fixture.receipts.isEmpty)
    }

    @MainActor func testNativeGroupingAndLockscreenActions() async throws {
        let fixture = try DirectNoticeFixture()
        let notices = fixture.notices()
        defer { notices.retire() }
        notices.restored = true
        notices.binding = "86"
        let categories = await UNUserNotificationCenter.current().notificationCategories()
        for index in 0..<2 {
            let payload: [AnyHashable: Any] = [
                "v": 1, "event_ref": fixture.ids[index], "route_ref": fixture.ids[2], "action_ref": "temporary_action",
                "binding_rev": "86", "expires_at": Date.now.timeIntervalSince1970 + 90,
            ]
            let card = try XCTUnwrap(NoticeCard(payload, category: "HK_CHAT", local: false))
            let content = UNMutableNotificationContent()
            content.threadIdentifier = "opaque_demo_thread"
            content.categoryIdentifier = card.category
            content.userInfo = payload
            let request = UNNotificationRequest(identifier: card.event, content: content, trigger: nil)
            XCTAssertEqual(request.content.threadIdentifier, "opaque_demo_thread")
            XCTAssertTrue(notices.accepts(card))
            let category = try XCTUnwrap(categories.first { $0.identifier == card.category })
            XCTAssertTrue(category.actions.allSatisfy { $0.options.contains(.authenticationRequired) })
            XCTAssertEqual(category.actions.map(\.identifier), ["HK_REPLY", "HK_MARK"])
        }
    }

    @MainActor func testFilterSnapshotIsFrozenAndHideUndoDoesNotRemoveChat() async throws {
        let fixture = try DirectNoticeFixture()
        let chat = try await fixture.chat()
        let frozen: NoticeValue = ["upper_seq": "31", "filter_hash": "trip_signed"]
        var ops = [NoticeCommand]()
        let service = fixture.notices { op in
            ops.append(op)
            switch op.path {
            case "sync/":
                return ["snapshot": frozen, "scoped_unread": .number(3)]
            case "read/":
                XCTAssertEqual(op.body, ["snapshot": frozen])
                return [:]
            default:
                XCTAssertEqual(op.path, "items/\(fixture.ids[1])/visibility/")
                if op.body?["hidden"] == .flag(true) { return ["revision": "2", "undo_ref": "only_this_user"] }
                XCTAssertEqual(op.body?["undo_ref"], "only_this_user")
                XCTAssertEqual(op.body?["revision"], "2")
                return ["revision": "3"]
            }
        }
        defer {
            service.retire()
            chat.stop()
        }
        let snapshot = try await service.request(
            .init("sync/", "POST", ["mode": "bootstrap", "group": "trip", "page_size": .number(1)]))
        XCTAssertEqual(snapshot["scoped_unread"], .number(3))
        XCTAssertTrue(ops.allSatisfy { $0.path == "sync/" })
        await service.submit(.init("read/", "POST", ["snapshot": snapshot["snapshot"]]))
        let target = "items/\(fixture.ids[1])/visibility/"
        let undo = try await service.request(.init(target, "POST", ["revision": "1", "hidden": .flag(true)]))
        _ = try await service.request(
            .init(target, "POST", ["revision": undo["revision"], "hidden": .flag(false), "undo_ref": undo["undo_ref"]]))
        XCTAssertEqual(ops.map(\.path), ["sync/", "read/", target, target])
        XCTAssertEqual(chat.messages.map(\.id), Array(fixture.ids.prefix(2)))
    }
}
extension HK30LiveConversationTests {
    @MainActor func testLargeDarkLandscapeGuideAndSettingsAndBanner() async throws {
        let fixture = try DirectNoticeFixture()
        let hub = NoticeHub.shared
        let previous = hub.current
        let active = hub.active
        let recording = hub.recording
        let session = fixture.notices { _ in throw URLError(.notConnectedToInternet) }
        session.online = false
        hub.current = session
        hub.active = true
        hub.recording = false
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            hub.clearBanners()
            hub.active = active
            hub.recording = recording
            hub.current = previous
            session.retire()
        }
        window.overrideUserInterfaceStyle = .dark
        let size = window.bounds.size
        window.frame = CGRect(x: 0, y: 0, width: max(size.width, size.height), height: min(size.width, size.height))
        let guide = NoticePermissionGuide(proceed: {}, postpone: {})
            .environment(\.locale, Locale(identifier: "zh_CN")).dynamicTypeSize(.accessibility5)
        window.rootViewController = UIHostingController(rootView: guide)
        window.makeKeyAndVisible()
        try await capture("HK30-R3-large-guide", window: window)
        XCTAssertGreaterThan(window.bounds.width, window.bounds.height)
        let scroll = try XCTUnwrap(scrollViews(window).first { $0.contentSize.height > $0.bounds.height })
        scroll.setContentOffset(.init(x: 0, y: scroll.contentSize.height - scroll.bounds.height), animated: true)
        try await Task.sleep(for: .milliseconds(300))
        try await capture("HK30-R3-large-actions", window: window)
        let notice = NotificationHostView(store: NotificationAssembly.live.notificationStore) { Color.clear }
            .environment(\.locale, Locale(identifier: "zh_CN")).dynamicTypeSize(.accessibility5)
        let host = UIHostingController(rootView: notice.environment(\.scenePhase, .active))
        host.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        window.rootViewController = host
        await session.present(
            event: fixture.ids[0], route: fixture.ids[1], room: fixture.roomID, claim: false, scene: "im.direct")
        XCTAssertEqual(hub.banner?.id, fixture.ids[0])
        try await capture("HK30-R3-large-banner", window: window)
        XCTAssertTrue(scene.windows.contains { $0 is FeedbackWindow && !$0.isHidden })
        hub.dismissBanner(fixture.ids[0])
        XCTAssertNil(hub.banner)
    }
}

extension HK30LiveConversationTests {
    @MainActor func testColdNotificationCallbackSelectsCachedInboxWithoutHomeOrCloud() async throws {
        let hub = NoticeHub.shared
        let fixture = try DirectNoticeFixture()
        let owner: Int64 = 70707097
        let base = try XCTUnwrap(URL(string: "https://inbox-launch.invalid"))
        let directory = ChatDatabase.root(server: base, account: owner)
        let db = try ChatStore(directory: directory)
        let seed = ChatInboxSync(
            state: "snapshot", nextToken: "local", hasMore: false, visibilityRevision: 1, serverTime: fixture.now,
            upserts: [fixture.thread(read: 100)], removals: [], invalidations: [])
        _ = try await db.apply(seed, stream: "bootstrap", initial: true, limit: 30)
        let previous = hub.app
        let live = AppContainer.live().contentDependencies.coordinator
        let deps = AppCoordinatorDependencies(
            sessionStore: live.sessionStore, lifecycle: live.lifecycle, authRepository: live.authRepository,
            accountManagementRepository: live.accountManagementRepository, makeLoginViewModel: live.makeLoginViewModel,
            makeDestinationAPI: { DestinationAPI(baseURL: base, accountID: $0, tokens: fixture.api.tokens,
                                                  cloudAllowed: { false }) },
            makeHikingOSSContext: { _ in nil }, makeAccountManagementViewModel: live.makeAccountManagementViewModel,
            notificationStore: live.notificationStore)
        let user = UserSession(accountID: owner, email: "", displayName: "离线用户", signedInAt: .now)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            hub.consumeInboxTap()
            hub.logout()
            hub.app = previous
        }
        let card = try XCTUnwrap(NoticeCard([
            "v": 1, "binding_rev": "local-fixture", "event_ref": fixture.ids[0], "route_ref": fixture.ids[2],
            "action_ref": UUID().uuidString, "expires_at": Date.now.timeIntervalSince1970 + 300,
        ], category: "HK_CHAT", local: false))
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            HikingTransferAppDelegate.finishResponse(card, identifier: UNNotificationDefaultActionIdentifier,
                                                      input: nil) { done.resume() }
        }
        let view = SupportMainCoordinatorView(session: user, identityReady: true, cloudReady: false, dependencies: deps)
        window.rootViewController = UIHostingController(rootView: view.environment(\.scenePhase, .active))
        window.makeKeyAndVisible()
        func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap { descendants($0) } }
        try await fixture.wait {
            let views = descendants(window)
            XCTAssertFalse(views.contains { NSStringFromClass(type(of: $0)) == "MKMapView" })
            return views.compactMap { $0 as? UITabBar }.contains {
                $0.selectedItem?.title == (L10n.usesChinese ? "消息" : "Messages") && $0.selectedItem?.badgeValue == "1"
            }
        }
        try await capture("HK30-R3-cold-inbox", window: window)
        XCTAssertNil(hub.link)
        XCTAssertNil(hub.focus)
        XCTAssertNil(hub.visibleRoom)
        let cached = try await db.inbox(limit: 30)
        XCTAssertEqual(cached.threads.first?.unread, 1)
        let reader = NoticeDatabase(folder: URL.applicationSupportDirectory.appending(
            path: "NotificationMail/\(NoticeHub.environment)/install", directoryHint: .isDirectory))
        for op in try await reader.pending() where op.body?["event"].text == card.event { try await reader.remove(op.id) }
        await reader.suspend()
        await db.erase()
    }
}
