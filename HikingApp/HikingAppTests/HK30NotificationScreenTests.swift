import SwiftUI
import XCTest

@testable import HikingApp

nonisolated final class HK30NotificationScreenTests: XCTestCase {
    @MainActor private func capture<V: View>(
        _ name: String, _ view: V, in window: UIWindow,
        runtime: ChatRuntime, dark: Bool = false, large: Bool = false, landscape: Bool = false
    ) async throws {
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        let root = NavigationStack { view }
            .environment(runtime).environment(\.scenePhase, .active)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .dynamicTypeSize(large ? .accessibility5 : .large)
        let host = UIHostingController(rootView: root)
        if landscape {
            let size = window.bounds.size
            window.frame = CGRect(x: 0, y: 0, width: max(size.width, size.height), height: min(size.width, size.height))
        }
        window.rootViewController = host
        window.makeKeyAndVisible()
        // Wait for the real list task and SQLite projection before capturing S10.
        // The sync callback can finish after the navigation transition on a busy simulator.
        if name == "HK30-S10" {
            let deadline = ContinuousClock.now + .seconds(5)
            while runtime.services == nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(30))
            }
        }
        try await Task.sleep(for: .milliseconds(520))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        if landscape { XCTAssertGreaterThan(window.bounds.width, window.bounds.height) }
        let frame = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            for case let surface as FeedbackWindow in window.windowScene?.windows ?? [] where !surface.isHidden {
                XCTAssertTrue(surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true))
            }
        }
        XCTAssertGreaterThan(try XCTUnwrap(frame.pngData()).count, 8000)
        let attachment = XCTAttachment(image: frame)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
    @MainActor func testCenterAndSettingsAppearInSystemNavigation() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let existing = NoticeHub.shared.current
        let baseURL = URL(string: "https://notification.invalid/")!
        let api = DestinationAPI(
            baseURL: baseURL, accountID: 9,
            tokens: AuthTokenProvider(
                transport: URLSessionNetworkTransport(), baseURL: baseURL, keychainService: UUID().uuidString))
        let runtime = ChatRuntime(
            api: api, exchange: { _, _, _, _, _ in throw URLError(.notConnectedToInternet) },
            store: try ChatStore(directory: nil))
        let transport = NoticeTransport(api: api, generation: UUID()) { _ in throw URLError(.notConnectedToInternet) }
        let service = NoticeSession(account: 9, scope: "screens", db: NoticeDatabase(folder: nil), transport: transport)
        defer {
            service.retire()
            window.isHidden = true
            window.rootViewController = nil
            NoticeHub.shared.current = existing
        }
        service.verified = .now
        service.online = true
        service.preferenceRevision = "1"
        NoticeHub.shared.current = service
        let values = [
            ("trip", "plan.itinerary_changed", "集合安排有变更", "领队调整了集合时间，请查看最新行程并重新确认。"),
            ("trip", "outing.invited", "收到同行邀请", "你有一份新的同行邀请，打开后可查看详情。"),
            ("system", "account.security", "账号安全提醒", "请核对最近登录过的设备。"),
            ("social", "social.mutual", "你们已互相关注", "前往主页查看对方公开分享的路线。"),
            ("operation", "operation.route", "周末路线推荐", "你订阅的徒步路线已更新。"),
        ]
        for (i, value) in values.enumerated() {
            let date = Date.now.addingTimeInterval(i < 3 ? Double(i * -1200) : Double(i * -36000))
            service.entries.append([
                "id": .string(UUID().uuidString), "sort_at": .string(date.ISO8601Format()),
                "group": .string(value.0), "scene": .string(value.1), "title": .string(value.2),
                "summary": .string(value.3), "read": .flag(i > 1), "revision": "1",
            ])
        }
        XCTAssertEqual(service.notices.count, 5)
        try await capture("HK30-S11", NoticeCenterView(), in: window, runtime: runtime)
        try await capture("HK30-S11-dark", NoticeCenterView(), in: window, runtime: runtime, dark: true)
        service.failed = true
        try await capture("HK30-S50", NoticeCenterView(), in: window, runtime: runtime)
        service.failed = false
        service.online = false
        try await capture("HK30-S15-max", NoticeCenterView(), in: window, runtime: runtime, large: true)
        service.entries.removeAll()
        service.online = true
        try await capture("HK30-S13", NoticeCenterView(), in: window, runtime: runtime)
        service.syncing = true
        try await capture("HK30-S12", NoticeCenterView(), in: window, runtime: runtime)
        service.syncing = false
        try await capture("HK30-S14", NoticeCenterView(unread: true), in: window, runtime: runtime)
        service.failed = true
        try await capture("HK30-S16", NoticeCenterView(), in: window, runtime: runtime)
    }
}

extension HK30NotificationScreenTests {
    @MainActor func testPermissionAndDeliveryScreensInIsolation() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let hub = NoticeHub.shared
        let existing = hub.current
        let active = hub.active
        let baseURL = URL(string: "https://notification.invalid/")!
        let api = DestinationAPI(
            baseURL: baseURL, accountID: 9,
            tokens: AuthTokenProvider(
                transport: URLSessionNetworkTransport(), baseURL: baseURL, keychainService: UUID().uuidString))
        let now = Date().ISO8601Format()
        let id = UUID().uuidString
        let journey = UUID().uuidString
        var permission = "notDetermined"
        var state = "已连接"
        var capabilities: NoticeValue = [
            "alert": "enabled", "sound": "enabled", "badge": "enabled", "lock_screen": "enabled",
            "notification_center": "enabled",
        ]
        let gates = NoticePermissions(
            read: { (permission, capabilities) },
            request: { _ in
                XCTFail("No OS prompt during rendering")
                return false
            }, register: {})
        let prefs: NoticeValue = [
            "quiet": ["enabled": .flag(true), "start": "22:00", "end": "08:00", "zone": "Asia/Shanghai"],
            "sound": .flag(true), "in_app_banner": .flag(true), "topics": ["chat": .flag(true), "team": .flag(true)],
        ]
        let plan: NoticeValue = [
            "plan_ref": .string(journey), "time_rev": "9", "state": "confirmed", "route_ref": "r_opaque_sample",
            "meet_at": .string(Date.now.addingTimeInterval(86400).ISO8601Format()), "slots": .list(["local_2h"]),
        ]
        let item: NoticeValue = [
            "id": .string(id), "sort_at": .string(now), "title": "账号安全提醒", "group": "system",
            "summary": "有设备登录了你的账号。请核对最近登录过的设备。", "scene": "account.security", "read": .flag(true),
        ]
        let transport = NoticeTransport(api: api, generation: UUID()) { op in
            switch op.path {
            case "preferences/": return ["revision": "1", "values": prefs]
            case "preferences/?scope=room&scope_id=" + id:
                return ["revision": "2", "membership_epoch": "2", "values": ["mode": "mentions"]]
            case "diagnostics/": return ["readiness": .flag(true), "last_seen": .string(now)]
            case "devices/":
                return [
                    "items": .list([
                        ["alias": "iPhone", "is_current": .flag(true)], ["alias": "iPad", "enabled": .flag(true)],
                    ])
                ]
            case "items/\(id)/":
                return [
                    "notice": item, "current_state": "read", "allowed_actions": .list(["open"]),
                    "route_ref": "r_opaque_example",
                ]
            case "endpoints/current/permission/": return [:]
            default: throw URLError(.notConnectedToInternet)
            }
        }
        let service = NoticeSession(
            account: 9, scope: "fake", db: NoticeDatabase(folder: nil), transport: transport, permissions: gates)
        let request = ChatThread(
            roomId: id, type: "direct", title: "一位徒友", folder: "requests", preview: "你好，可以了解集合时间吗？", latestAt: now,
            unread: 1, pinned: false, muted: false, followed: false, lastReadSeq: "0", visibilityRevision: 1,
            revision: 1)
        let chat = ChatThread(
            roomId: journey, type: "team", title: "周末徒步小队", folder: "main", preview: "好，周日见。", latestAt: now, unread: 4,
            pinned: false, muted: true, followed: true, lastReadSeq: "1", visibilityRevision: 1, revision: 1,
            projectionRev: 1, validUntil: Date.now.addingTimeInterval(3600).ISO8601Format(), membershipEpoch: 1,
            teamEnded: true)
        let summary = ChatServices(
            plan: .init(kind: "plan", title: "行程通知", preview: "集合时间已调整", latestAt: now, unread: 1),
            outing: .init(kind: "outing", title: "同行邀请", preview: "收到一条邀请", latestAt: now, pending: 1), unavailable: [],
            serverTime: now)
        let snapshot = ChatInboxSync(
            state: "snapshot", nextToken: "new", hasMore: false, visibilityRevision: 1, serverTime: now,
            upserts: [chat], removals: [], invalidations: [], services: summary)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        var trailCalls = 0
        let runtime = ChatRuntime(
            api: api,
            exchange: { method, path, _, _, _ in
                if path == "me/changes/" {
                    XCTAssertEqual(method, "POST", path)
                    return try encoder.encode(ChatPrivateChanges(changes: [], cursor: "local", hasMore: false))
                }
                XCTAssertEqual(method, path == "inbox/sync/" ? "POST" : "GET", path)
                if path == "inbox/" {
                    return try encoder.encode(ChatInbox(items: [request], serverTime: now, badge: 0, requestUnread: 1))
                }
                if path == "inbox/sync/" { return try encoder.encode(snapshot) }
                if path == "plan-live/\(journey)/" {
                    trailCalls += 1
                    return Data(
                        #"{"plan_id":"\#(journey)","room_id":"\#(id)","title":"西山小队","role":"leader","lifecycle":"active","expires_at":"2035-12-22T02:00:00Z","my_id":"demo_me","member_revision":2,"itinerary_revision":3,"route_revision":1,"recruiting":false,"max_people":8,"adopted_count":0,"adopted_by_me":false,"members":[{"id":"demo_me","role":"leader","name":"我"}],"requests":[{"id":"demo_request","name":"一位徒友"}]}"#
                            .utf8)
                }
                throw URLError(.notConnectedToInternet)
            }, store: try ChatStore(directory: nil))
        defer {
            runtime.stop()
            service.retire()
            window.isHidden = true
            window.rootViewController = nil
            hub.current = existing
            hub.active = active
            hub.clearBanners()
            hub.message = nil
        }
        hub.current = nil
        try await capture("HK30-S01", NoticeSettingsView(signIn: {}), in: window, runtime: runtime)
        try await capture("HK30-S02", NoticePermissionGuide(proceed: {}, postpone: {}), in: window, runtime: runtime)
        hub.current = service
        hub.active = true
        service.online = true
        service.verified = .now
        service.prefs = prefs
        service.preferenceRevision = "1"
        service.counters = ["counter_rev": "3", "service_unread": .number(2)]
        service.entries = [item]
        for (screen, authorization, connection) in [
            ("S04", "denied", "未开启系统通知"),
            ("S05", "authorized", "已连接"),
            ("S06", "provisional", "已连接"),
            ("S07", "authorized", "等待设备令牌"),
            ("S08", "authorized", "暂未连接，联网后重试"),
            ("S34", "authorized", "已连接"),
        ] {
            permission = authorization
            state = connection
            capabilities["sound"] = screen == "S05" ? "disabled" : "enabled"
            service.permission = permission
            service.capabilities = capabilities
            service.endpointState = state
            service.registeredAt = .now
            service.registeredDigest = ChatDatabase.fingerprint(
                Data(
                    (permission + capabilities.fields.sorted { $0.key < $1.key }.map { $0.key + $0.value.text }.joined())
                        .utf8))
            try await capture("HK30-" + screen, NoticeSettingsView(), in: window, runtime: runtime)
            XCTAssertEqual(service.endpointState, state)
        }
        try await capture("HK30-S09", NoticeDiagnostics(service: service), in: window, runtime: runtime)
        XCTAssertEqual(service.devices.count, 2)
        let controls = ChatInboxControls()
        try await capture(
            "HK30-S10",
            ChatInboxList(controls: controls).navigationTitle("消息").navigationBarTitleDisplayMode(.inline).toolbar {
                ChatInboxToolbar(inbox: controls)
            }, in: window, runtime: runtime)
        XCTAssertEqual(runtime.services?.plan?.unread, 1)
        try await capture("HK30-S19-S48", ServiceNoticeDetail(id: id), in: window, runtime: runtime)
        hub.offer(.init(group: id, id: id, route: id, title: "行程有更新，点按查看"))
        try await capture(
            "HK30-S20", NotificationHostView(store: NotificationAssembly.live.notificationStore) { NoticeCenterView() }, in: window, runtime: runtime)
        hub.clearBanners()
        try await capture("HK30-S23", ChatMessageRequests(), in: window, runtime: runtime)
        service.reminders = [plan]
        service.alarms = [journey]
        service.scheduled = [journey]
        service.prefs["quiet"] = .null
        try await capture(
            "HK30-S28", Form { PlanAlarmOption(id: journey) }.navigationTitle("个人集合提醒"), in: window, runtime: runtime)
        service.prefs = prefs
        let invite = OutingInbox.Invitation(
            id: id, title: "周末出发", name: "一位徒友", day: "2035-12-23", destination: "西山", state: "pending",
            roomId: journey, departure: "09:00", incoming: true)
        try await capture(
            "HK30-S29", List { OutingNoticeRow(item: invite) }.navigationTitle("同行邀请"), in: window, runtime: runtime)
        try await capture("HK30-S30", NoticeTrailTeamView(planID: journey), in: window, runtime: runtime)
        XCTAssertEqual(trailCalls, 1)
        XCTAssertNil(runtime.recordingTeam)
        service.resolving = true
        try await capture(
            "HK30-S31", NotificationHostView(store: NotificationAssembly.live.notificationStore) { Color.clear }, in: window, runtime: runtime)
        service.resolving = false
        hub.message = "通知已失效或没有访问权限"
        try await capture(
            "HK30-S32", NotificationHostView(store: NotificationAssembly.live.notificationStore) { NoticeCenterView() }, in: window, runtime: runtime)
        hub.message = nil
        try await capture("HK30-S35", NoticeTopics(service: service), in: window, runtime: runtime)
        let room = ChatRoom(
            roomId: id, title: "周末徒步小队", type: "team", state: "open", revision: 1, timezone: "Asia/Shanghai",
            capabilities: ["read", "send"], visibilityRevision: 1, serverTime: now)
        try await capture("HK30-S36", NoticeRoomPolicy(room: room), in: window, runtime: runtime)
        try await capture("HK30-S37", QuietHours(service: service), in: window, runtime: runtime)
        try await capture(
            "HK30-S38-S47", Form { NoticePrivacyOptions(service: service) }.navigationTitle("消息通知"), in: window,
            runtime: runtime)
        service.tokenDeadline?.cancel()
        service.endpointState = "已连接"
        service.preferenceConflict = ["sound": .flag(false)]
        try await capture("HK30-S39", NoticeSettingsView(), in: window, runtime: runtime)
        service.preferenceConflict = nil
        service.failedAction = ["message": "快捷回复未发送，此通知已过期", "route_ref": .string(id)]
        try await capture("HK30-S42", NoticeCenterView(), in: window, runtime: runtime)
        service.failedAction = nil
        try await capture(
            "HK30-T52", NoticeCenterView(), in: window, runtime: runtime, dark: true, large: true, landscape: true)
    }
}
