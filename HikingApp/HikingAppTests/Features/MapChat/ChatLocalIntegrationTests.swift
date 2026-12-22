#if targetEnvironment(simulator)
import SwiftUI
import XCTest
@testable import HikingApp

/// Uses only the disposable run_trail_local.py fixture and its synthetic accounts.
nonisolated final class ChatLocalIntegrationTests: XCTestCase {
    @MainActor private func client(_ account: Int64, _ file: String) async throws -> (DestinationAPI, AuthTokenProvider) {
        let folder = URL.documentsDirectory.appendingPathComponent("HK27")
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:18947"))
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: url,
                                     keychainService: "HK18K.fixture.\(account)")
        let access = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
        await auth.setTokens(.init(accessToken: access, refreshToken: "",
                                   expiresAt: Date().addingTimeInterval(1200), tokenType: "Bearer"))
        return (DestinationAPI(baseURL: url, accountID: account, tokens: auth), auth)
    }

    @MainActor private func capture<V: View>(_ name: String, _ view: V, in window: UIWindow,
                                             runtime: ChatRuntime, dark: Bool = false) async throws {
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        let host = UIHostingController(rootView: NavigationStack { view }
            .environment(runtime).environment(\.destinationAPI, runtime.destinationAPI)
            .environment(\.hikingPlanningActions, HikingPlanningActions(api: runtime.destinationAPI))
            .environment(\.scenePhase, .active))
        window.rootViewController = host
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(1100))
        let frame = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let image = XCTAttachment(image: frame)
        image.name = name
        image.lifetime = .keepAlways
        add(image)
        try XCTUnwrap(frame.pngData()).write(to: URL.documentsDirectory.appendingPathComponent("HK27").appendingPathComponent(name + ".png"))
    }

    @MainActor func testArchiveReentryReadAndEmptyInbox() async throws {
        struct Seed: Decodable { let archive_account, empty_account: Int64 }
        let folder = URL.documentsDirectory.appendingPathComponent("HK27")
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("archive-token").path) else {
            throw XCTSkip("需要独立的队伍归档模拟服务")
        }
        let seed = try JSONDecoder().decode(Seed.self, from: Data(contentsOf: folder.appendingPathComponent("info")))
        let (viewer, viewerAuth) = try await client(seed.archive_account, "archive-token")
        let (guest, guestAuth) = try await client(seed.empty_account, "empty-token")
        defer { Task { await viewerAuth.clearTokens(); await guestAuth.clearTokens() } }
        let first = ChatRuntime(api: viewer, store: try ChatStore(directory: nil))
        try await first.refreshThreads()
        XCTAssertEqual(first.badge, 8)
        first.stop(logout: true)
        let chat = ChatRuntime(api: viewer, store: try ChatStore(directory: nil))
        let empty = ChatRuntime(api: guest, store: try ChatStore(directory: nil))
        defer { empty.stop() }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; chat.stop() }
        func inbox(_ runtime: ChatRuntime) -> some View {
            let controls = ChatInboxControls()
            // Mount the live inbox in a native tab bar to check its badge and safe area together.
            return TabView(selection: .constant(2)) {
                Tab("首页", systemImage: "house", value: 0) { Color.clear }
                Tab("徒步记录", systemImage: "figure.hiking", value: 1) { Color.clear }
                Tab("消息", systemImage: "bubble.left.and.bubble.right", value: 2) {
                    HikingMessagesView(controls: controls, planning: .init(api: runtime.destinationAPI), signIn: {})
                }.badge(runtime.badge)
                Tab("我的", systemImage: "person.fill", value: 3) { Color.clear }
            }
                .navigationTitle("消息").navigationBarTitleDisplayMode(.inline)
                .toolbar { ChatInboxToolbar(inbox: controls) }
                .navigationDestination(for: ChatInboxDestination.self) { page in
                    switch page {
                    case .discovery: ChatRoomDiscovery()
                    case .contacts: ChatContacts()
                    default: EmptyView()
                    }
                }
        }
        await empty.start()
        try await capture("empty-inbox", inbox(empty), in: window, runtime: empty)
        XCTAssertTrue(empty.threads.isEmpty)
        XCTAssertEqual(empty.badge, 0)
        await chat.start()
        try await capture("archived-inbox", inbox(chat), in: window, runtime: chat)
        XCTAssertEqual(chat.badge, 8)
        XCTAssertEqual(chat.threads.map(\.unread), [4,4])
        let rows = chat.threads
        for (index, row) in rows.enumerated() {
            XCTAssertTrue(row.teamEnded == true)
            try await capture(index == 0 ? "archived-room" : "second-room",
                             HikingChatConversation(roomID: row.id).id(row.id), in: window, runtime: chat)
            let room = try XCTUnwrap(chat.activeRoom)
            XCTAssertFalse(room.chatAllowsSend)
            XCTAssertEqual(room.team?.members, [])
            XCTAssertEqual(chat.messages.count, 4)
            for _ in 0..<30 {
                if chat.badge == (index == 0 ? 4 : 0) { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertEqual(chat.badge, index == 0 ? 4 : 0)
            chat.close()
        }
        let verified = try await chat.api.syncInbox(mode: "bootstrap")
        XCTAssertEqual(verified.counters?.badge, 0)
    }

    // Exercise the rendered composer through the real local HTTP/socket stack.
    // Confirm delivery from the other account, independent of optimistic rows.
    @MainActor private func verifyBurst(in window: UIWindow, chat: ChatRuntime, peer: ChatAPI, room: ChatRoom) async throws {
        func views(_ root: UIView) -> [UIView] { [root] + root.subviews.flatMap { views($0) } }
        let field = try XCTUnwrap(views(window).compactMap { $0 as? (UIView & UIKeyInput) }.first)
        XCTAssertTrue(field.becomeFirstResponder())
        defer { field.resignFirstResponder() }
        try await Task.sleep(for: .milliseconds(800))
        let initialY = field.convert(field.bounds, to: window).minY
        let timeline = try XCTUnwrap(views(window).compactMap { $0 as? UIScrollView }
            .filter { !$0.isDescendant(of: field) }.max { $0.bounds.height < $1.bounds.height })
        let before = chat.messages.count
        let lines = ["带好水", "好", "好", "我到了", "在东门\n穿蓝色外套", "看到你了"]
        for line in lines {
            field.insertText(line)
            try await Task.sleep(for: .milliseconds(145))
            let button = try XCTUnwrap(views(window).first { $0.accessibilityIdentifier == "chat.send" } as? UIButton)
            button.sendActions(for: .touchUpInside)
            try await Task.sleep(for: .milliseconds(160))
            XCTAssertTrue(field.isFirstResponder)
            XCTAssertFalse(field.hasText)
            XCTAssertEqual(field.convert(field.bounds, to: window).minY, initialY, accuracy: 1)
            XCTAssertLessThanOrEqual(timeline.contentSize.height - timeline.bounds.maxY, 14, line)
        }
        for _ in 0..<100 {
            if chat.messages.count == before + lines.count && chat.pending.isEmpty { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(field.isFirstResponder)
        XCTAssertTrue(chat.pending.isEmpty)
        XCTAssertEqual(chat.messages.suffix(lines.count).compactMap(\.body), lines)
        let history: ChatHistory = try await peer.get("rooms/\(room.id)/messages/", query: ["limit": "30"])
        let received = history.items.sorted { $0.liveSequence < $1.liveSequence }
        XCTAssertEqual(received.count, before + lines.count)
        XCTAssertEqual(received.suffix(lines.count).compactMap(\.body), lines)
    }

    @MainActor func testTwoAccountChatAndNativeScreens() async throws {
        struct Seed: Decodable { let account, peer_account: Int64; let room, place: String }
        let folder = URL.documentsDirectory.appendingPathComponent("HK27")
        let info = folder.appendingPathComponent("info")
        guard FileManager.default.fileExists(atPath: info.path) else { throw XCTSkip("需要隔离的 HK27 模拟服务") }
        let seed = try JSONDecoder().decode(Seed.self, from: Data(contentsOf: info))
        let (clientA, authA) = try await client(seed.account, "token")
        let (clientB, authB) = try await client(seed.peer_account, "peer-token")
        defer { Task { await authA.clearTokens(); await authB.clearTokens() } }
        let chat = ChatRuntime(api: clientA, store: try ChatStore(directory: nil))
        let api = chat.api
        let peer = ChatAPI(api: clientB)
        let team: ChatRoom = try await api.get("rooms/\(seed.room)/")
        let place: ChatRoom = try await api.get("rooms/\(seed.place)/")
        XCTAssertEqual(team.team?.teamKind, "trail")
        let author = try XCTUnwrap(team.team?.members.first { $0.name == "小溪" })
        let card: ChatCard = try await api.get("rooms/\(team.id)/authors/\(author.id)/card/")
        let direct: ChatRoom = try await api.post("direct/", body: ChatDirectInput(contactToken: XCTUnwrap(card.contactToken)))
        let messages = "rooms/\(direct.id)/messages/"
        func publish(_ sender: ChatAPI, _ body: String) async throws {
            let command = ChatSend(clientMessageId: UUID().uuidString.lowercased(), kind: "text", body: body)
            let receipt: ChatReceipt = try await sender.post(messages, body: command)
            XCTAssertEqual(receipt.state, "published")
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil; chat.stop() }
        func render<V: View>(_ name: String, _ view: V, dark: Bool = false) async throws {
            try await capture(name, view, in: window, runtime: chat, dark: dark)
        }
        await chat.start()
        if direct.peer?.chatMode == "limited" {
            for value in ["明天一起上山吗？", "我准备从东门出发。", "七点在游客中心集合，可以吗？"] {
                try await publish(api, value)
            }
            let waiting: ChatRoom = try await api.get("rooms/\(direct.id)/")
            XCTAssertEqual(waiting.peer?.chatMode, "waiting")
            try await render("waiting", HikingChatConversation(roomID: direct.id))
            XCTAssertEqual(chat.activeRoom?.peer?.chatMode, "waiting")
            do {
                let _: ChatReceipt = try await api.post(messages, body: ChatSend(
                    clientMessageId: UUID().uuidString.lowercased(), kind: "text", body: "第四条"))
                XCTFail("回复前不应允许第四条")
            } catch DestinationAPIError.http(403, "STRANGER_LIMIT_REACHED") {}
            let requests: ChatInbox = try await peer.get("inbox/", query: ["folder": "requests"])
            XCTAssertTrue(requests.items.contains { $0.id == direct.id })
            try await publish(peer, "好，我会提前十分钟到。")
            for _ in 0..<60 {
                if chat.activeRoom?.peer?.chatMode == "replied" { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertEqual(chat.activeRoom?.peer?.chatMode, "replied")
            try await publish(api, "明早见！别忘了带外套。")
        }
        let opened: ChatRoom = try await api.get("rooms/\(direct.id)/")
        XCTAssertEqual(opened.peer?.chatMode, "replied")
        let result = try await api.searchMessages(roomId: direct.id, q: "集合")
        XCTAssertEqual(result.items.count, 1)
        let _: ChatThread = try await api.patch("rooms/\(place.id)/me/", body: ChatSetThreadBody(followed: true))
        try await chat.refreshThreads()
        XCTAssertTrue(chat.threads.contains { $0.id == direct.id })
        let controls = ChatInboxControls()
        try await render("inbox", HikingMessagesView(controls: controls, planning: .init(api: clientA), signIn: {})
            .navigationTitle("消息").navigationBarTitleDisplayMode(.inline)
            .toolbar { ChatInboxToolbar(inbox: controls) })
        XCTAssertTrue(chat.connected)
        try await render("direct", HikingChatConversation(roomID: direct.id))
        XCTAssertEqual(chat.messages.count, 5)
        try await verifyBurst(in: window, chat: chat, peer: peer, room: opened)
        try await render("history", ChatArchive(room: opened, anchor: nil))
        try await render("profile", ChatProfilePage(room: team, author: author))
        try await render("team", HikingChatConversation(roomID: seed.room), dark: true)
        try await render("team-details", ChatRoomDetails(room: team, initial: nil, selectRoute: nil, showMap: {}))
        try await render("privacy", ChatPrivacySettings())
        let me = try XCTUnwrap(team.team?.members.first { $0.name == "山行" })
        let reverse: ChatCard = try await peer.get("rooms/\(team.id)/authors/\(me.id)/card/")
        struct Follow: Decodable { let following, isMutual: Bool }
        func follow(_ client: DestinationAPI, _ target: ChatCard, _ enabled: Bool) async throws -> Follow {
            let id = try XCTUnwrap(target.publicId)
            return try await client.send("profiles/\(id)/follow/", method: enabled ? "PUT" : "DELETE",
                                         body: nil as String?, authenticated: true)
        }
        let one = try await follow(clientA, card, true)
        XCTAssertTrue(one.following)
        XCTAssertFalse(one.isMutual)
        let both = try await follow(clientB, reverse, true)
        XCTAssertTrue(both.isMutual)
        let friends: ChatFriendPage = try await api.get("friends/")
        XCTAssertTrue(friends.items.contains { $0.publicId == card.publicId })
        try await render("contacts", ChatContacts())
        let removed = try await follow(clientA, card, false)
        XCTAssertFalse(removed.isMutual)
        _ = try await follow(clientB, reverse, false)
        let after: ChatRoom = try await api.get("rooms/\(direct.id)/")
        XCTAssertEqual(after.peer?.chatMode, "replied")
        XCTAssertTrue(after.chatAllowsSend)
        try await render("storage", ChatStoragePanel())
        try await render("place-details", ChatRoomDetails(room: place, initial: nil, selectRoute: nil, showMap: {}))
    }
}
#endif
