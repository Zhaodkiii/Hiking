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

    @MainActor @Observable final class TestScene {
        var phase: ScenePhase = .active
    }

    private struct PresencePage: View {
        let scene: TestScene
        let live: RecordingLiveSession
        let runtime: ChatRuntime

        var body: some View {
            Color.clear.modifier(MapPresenceHost(live: live))
                .environment(runtime)
                .environment(\.scenePhase, scene.phase)
        }
    }

    @MainActor func testMapShortReturnsKeepBothSocketsAndLongReturnCatchesUp() async throws {
        struct Seed: Decodable { let account, peer_account: Int64; let place, destination: String }
        let info = URL.documentsDirectory.appendingPathComponent("HK27/info")
        guard FileManager.default.fileExists(atPath: info.path) else { throw XCTSkip("需要隔离的 HK27 模拟服务") }
        let seed = try JSONDecoder().decode(Seed.self, from: Data(contentsOf: info))
        let (api, auth) = try await client(seed.account, "token")
        let (other, peerAuth) = try await client(seed.peer_account, "peer-token")
        defer { Task { await auth.clearTokens(); await peerAuth.clearTokens() } }

        let runtime = ChatRuntime(api: api, store: try ChatStore(directory: nil))
        let live = RecordingLiveSession()
        let scene = TestScene()
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        defer { window.isHidden = true; window.rootViewController = nil; live.leave(); runtime.stop() }
        await runtime.start()
        let page = try await api.discoverRooms(["destination_id": seed.destination])
        try await live.enter(XCTUnwrap(page.items.first { $0.id == seed.place }), runtime: runtime)
        window.rootViewController = UIHostingController(rootView: PresencePage(scene: scene, live: live, runtime: runtime))
        window.makeKeyAndVisible()
        let feeds = runtime.api.availability.sockets
        for _ in 0..<80 {
            if runtime.connected && feeds.allObjects.count == 2 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try await Task.sleep(for: .milliseconds(600))
        let before = Set(feeds.allObjects.map(ObjectIdentifier.init))
        XCTAssertEqual(before.count, 2)
        let generation = runtime.generation
        for _ in 0..<2 {
            scene.phase = .background
            runtime.enterBackground()
            try await Task.sleep(for: .milliseconds(1500))
            scene.phase = .active
            XCTAssertTrue(runtime.resumeConnections())
            await runtime.start()
            try await Task.sleep(for: .milliseconds(900))
            XCTAssertTrue(runtime.connected)
            XCTAssertFalse(runtime.connectionDelayed)
            XCTAssertEqual(runtime.generation, generation)
            XCTAssertEqual(Set(feeds.allObjects.map(ObjectIdentifier.init)), before)
        }

        scene.phase = .background
        runtime.enterBackground(grace: .milliseconds(100))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(runtime.realtimeSuspended)
        XCTAssertTrue(feeds.allObjects.isEmpty)
        let message = ChatSend(clientMessageId: UUID().uuidString.lowercased(), kind: "text", body: "在山顶等大家",
                               presenceSnapshot: ChatPresenceInput(identity: "unknown"), location: ChatLocationInput(state: "omitted"))
        let receipt: ChatReceipt = try await ChatAPI(api: other).post("rooms/\(seed.place)/messages/", body: message)
        scene.phase = .active
        await runtime.start()
        for _ in 0..<80 {
            if runtime.connected && feeds.allObjects.count == 2 && runtime.messages.contains(where: { $0.id == receipt.messageId }) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(runtime.connected)
        XCTAssertEqual(feeds.allObjects.count, 2)
        XCTAssertTrue(runtime.messages.contains { $0.id == receipt.messageId })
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

    @MainActor private func verifyCategorySwitches(_ window: UIWindow) async throws {
        func find(_ root: UIViewController) -> AttachmentAnchor? {
            if let anchor = root as? AttachmentAnchor { return anchor }
            for child in root.children { if let anchor = find(child) { return anchor } }
            return nil
        }
        let root = try XCTUnwrap(window.rootViewController)
        let anchor = try XCTUnwrap(find(root))
        print("ATTACHMENT_WALK_BEGIN")
        XCTAssertTrue(anchor.accessibilityActivate())
        try await Task.sleep(for: .milliseconds(700))
        let sheet = try XCTUnwrap(root.presentedViewController as? ChatAlbumController)
        let original = sheet.grid
        let top = sheet.panel.frame.minY
        XCTAssertEqual(sheet.tabs.current, "相册")
        let cases = [("相册","gallery"), ("提到地点","place"), ("大致位置","area"),
                     ("路线","routes"), ("行程","plans"), ("相册","return")]
        for (name, file) in cases {
            if sheet.tabs.current != name {
                let buttons = sheet.categories.subviews.compactMap { $0 as? UIButton }
                try XCTUnwrap(buttons.first { $0.accessibilityIdentifier == "chat.album.category." + name }, "未找到附件分类 " + name).sendActions(for: .touchUpInside)
            }
            try await Task.sleep(for: .milliseconds(file == "area" ? 4250 : 1050))
            XCTAssertTrue(root.presentedViewController === sheet)
            XCTAssertNil(sheet.presentedViewController)
            XCTAssertEqual(sheet.tabs.current, name)
            XCTAssertEqual(sheet.children.count, name == "相册" ? 0 : 1)
            XCTAssertTrue(sheet.grid === original)
            XCTAssertEqual(sheet.panel.frame.minY, top, accuracy: 1)
            XCTAssertEqual(sheet.backdrop.frame, sheet.view.bounds)
            XCTAssertFalse(sheet.categories.isHidden)
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            try XCTUnwrap(image.pngData()).write(to: URL.documentsDirectory.appendingPathComponent("HK27/attach-" + file + ".png"))
        }
        sheet.close.sendActions(for: .touchUpInside)
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(sheet.backdrop.frame, sheet.view.bounds)
        XCTAssertEqual(sheet.view.layer.presentation()?.transform.m42 ?? 0, 0, accuracy: 1)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(root.presentedViewController)
        print("ATTACHMENT_WALK_END")
    }

    @MainActor private func verifyAlbum(in window: UIWindow, room: ChatRoom) async throws {
        let style = window.overrideUserInterfaceStyle
        window.overrideUserInterfaceStyle = .light
        defer { window.overrideUserInterfaceStyle = style }
        let album = ChatAlbumController(config: ChatAlbumPicker(roomType: "team", limit: 9, caption: "出发前的风景",
            categories: ["位置","路线","行程","集合点","装备清单","重要通知"],
            onSend: { _,_,_,_,_ in XCTFail("浏览时不应发送") },
            onCancel: {}, roomTitle: room.title))
        album.modalPresentationStyle = .overFullScreen
        let root = try XCTUnwrap(window.rootViewController)
        print("HK18L_ALBUM_BEGIN")
        root.present(album, animated: true)
        defer { album.stop(); root.dismiss(animated: false) }
        try await Task.sleep(for: .milliseconds(600))
        func check(_ name: String) throws {
            album.view.layoutIfNeeded()
            XCTAssertEqual(album.bar.convert(album.bar.bounds, to: window).minX, max(22, (window.bounds.width - 620) / 2 + 22), accuracy: 6)
            let rect = album.grid.convert(album.grid.bounds, to: window)
            if window.bounds.width == 402 && window.bounds.height == 874 {
                XCTAssertEqual(rect.minY, album.expanded ? 132 : 357, accuracy: 2)
                XCTAssertEqual(album.bar.convert(album.bar.bounds, to: window).minY, 790, accuracy: 2)
            }
            let frame = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let image = XCTAttachment(image: frame)
            image.name = name
            image.lifetime = .keepAlways
            add(image)
            try XCTUnwrap(frame.pngData()).write(to: URL.documentsDirectory.appendingPathComponent("HK27").appendingPathComponent(name + ".png"))
        }
        try check("album-half")
        album.expanded = true
        album.view.setNeedsLayout()
        UIView.animate(withDuration: 0.25) { album.view.layoutIfNeeded() }
        try await Task.sleep(for: .milliseconds(400))
        try check("album-full")
        if let a = album.asset(IndexPath(item: 2, section: 0)), let b = album.asset(IndexPath(item: 1, section: 0)) {
            try album.session.append([ChatAlbumItem(asset:a),ChatAlbumItem(asset:b)])
            album.refreshSelection()
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertFalse(album.recipient.isHidden)
            try check("album-picked")
            window.overrideUserInterfaceStyle = .dark
            try await Task.sleep(for: .milliseconds(350))
            try check("album-dark")
            album.openPreview(nil)
            try await Task.sleep(for: .milliseconds(850))
            let preview = try XCTUnwrap(album.presentedViewController as? ChatAlbumPreview)
            XCTAssertEqual(preview.current.id, album.session.selected[0].id)
            try check("album-preview")
            album.dismiss(animated: false)
        }
    }

    @MainActor private func verifyPrivateTools(api: ChatAPI, room: ChatRoom, team: ChatRoom) async throws {
        struct Schedule: Encodable { let body: String; let timeZone: String; let sendAt: String }
        let scheduled: ChatScheduled = try await api.post("rooms/\(room.id)/scheduled/",
            body: Schedule(body: "明日集合提醒", timeZone: "Asia/Shanghai", sendAt: Date().addingTimeInterval(3600).ISO8601Format()))
        XCTAssertEqual(scheduled.state, "waiting")
        let page: ChatResultPage<ChatScheduled> = try await api.get("me/scheduled/", query: ["room_id":room.id])
        XCTAssertTrue(page.items.contains { $0.id == scheduled.id })
        let cancelled: ChatScheduled = try await api.delete("me/scheduled/\(scheduled.id)/",
            query: ["expected_version":String(scheduled.version)])
        XCTAssertEqual(cancelled.state, "cancelled")
        let history: ChatHistory = try await api.get("rooms/\(room.id)/messages/")
        let original = try XCTUnwrap(history.items.first { $0.mine && $0.kind == "text" })
        let selection = ChatRuntime.MessageSelection(messageIds: [original.id], roomId: room.id)
        let result: ChatWriteResult = try await api.post("me/saved/", body: selection)
        let savedID = try XCTUnwrap(result.savedIds?.first)
        let saved: ChatResultPage<ChatSaved> = try await api.get("me/saved/")
        XCTAssertEqual(saved.items.first(where: { $0.id == savedID })?.message?.id, original.id)
        let removed: ChatWriteResult = try await api.delete("me/saved/\(savedID)/")
        XCTAssertEqual(removed.removed, true)
        let delta: ChatPrivateChanges = try await api.post("me/changes/", body: ["limit":50])
        XCTAssertTrue(delta.changes.contains { $0.kind == "saved" })
        if team.capabilities.contains("team_card_manage"), let info = team.team, let revision = info.memberRevision {
            struct ListWrite: Encodable { let title: String; let items: [ChatTeamCard.Equipment]; let memberRevision: Int }
            let item = ChatTeamCard.Equipment(itemId: UUID().uuidString.lowercased(), label: "头灯")
            let base = "teams/\(info.planId)/"
            let card: ChatTeamCard = try await api.post(base + "checklists/", body: ListWrite(title: "夜行装备", items: [item], memberRevision: revision))
            XCTAssertEqual(card.payload?.items?.first?.label, "头灯")
            let closed: ChatTeamCard = try await api.post(base + "cards/\(card.id)/close/", body: ["expected_version":card.version])
            XCTAssertEqual(closed.state, "closed")
        }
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
        XCTAssertEqual(team.team?.teamKind, "plan")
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
        try await render("place-chat", HikingChatConversation(roomID: place.id))
        try await verifyCategorySwitches(window)
        try await render("team", HikingChatConversation(roomID: seed.room), dark: true)
        try Data(contentsOf: URL.documentsDirectory.appendingPathComponent("HK27/team.png")).write(to: URL.documentsDirectory.appendingPathComponent("HK27/team-chat.png"))

        try await verifyAlbum(in: window, room: team)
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
        try await verifyPrivateTools(api: api, room: opened, team: team)
        try await render("storage", ChatStoragePanel())
        try await render("place-details", ChatRoomDetails(room: place, initial: nil, selectRoute: nil, showMap: {}))
    }
}
#endif
