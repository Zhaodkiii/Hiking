import SwiftUI
import XCTest
@testable import HikingApp

nonisolated final class CommentHitTests: XCTestCase {
    func testOnlyVisibleBubblesExtendTheStripByEightPoints() {
        let viewport = CGRect(x: 0, y: 0, width: 300, height: 180)
        let short = CGRect(x: 0, y: 40, width: 110, height: 32)
        let long = CGRect(x: 0, y: -28, width: 200, height: 32)
        let hidden = long.offsetBy(dx: 0, dy: -10)
        XCTAssertEqual(CommentHitMask.hitRect(in: viewport, frames: [short, long]).width, 208)
        XCTAssertEqual(CommentHitMask.hitRect(in: viewport, frames: [short, hidden]).width, 118)
        XCTAssertTrue(CommentHitMask.hitRect(in: viewport, frames: [hidden]).isEmpty)
        XCTAssertEqual(CommentHitMask.hitRect(in: viewport, frames: [viewport]), viewport)
    }

    #if DEBUG
    @MainActor func testRouteModeKeepsCommentsAtTopLeading() async throws {
        let (runtime, _, _) = try await ChatPhotoFixture.make()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let comments = UIView()
        let input = UIView()
        let layer = LiveAvatarLayer()
        let person = LivePerson(id: "p", author: .init(id: "p", name: "徒步者"), area: "附近",
                                coordinate: .init(latitude: 31, longitude: 117),
                                sampledAt: .now, expiresAt: Date().addingTimeInterval(90))
        let browse = HomeMapBrowse(groups: [], focus: "fixture", mode: .live, satellite: false, location: nil,
                                   reset: 0, select: { _ in }, choose: { _ in }, updateArea: { _ in }, closePreview: {})
        let destination = HikingLiveMapCanvas(
            layer: layer, people: [person], destination: nil, routes: [], places: [], now: .now,
            selectedID: .constant(nil), showRoutes: .constant(true), showPeople: .constant(true),
            showDanmaku: .constant(true), onProfile: { _ in }, home: browse,
            comments: AnyView(MapProbe(view: comments).frame(width: 120, height: 40)))
            .overlay(alignment: .bottom) {
                MapProbe(view: input).frame(height: 46)
            }
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = HikingRecordingSession(storeDirectory: directory)
        window.rootViewController = UIHostingController(rootView: destination.environment(runtime).environmentObject(session))
        window.isHidden = false
        defer { window.isHidden = true; runtime.stop() }
        window.layoutIfNeeded()
        XCTAssertTrue(comments.window === window)
        let frame = comments.convert(comments.bounds, to: window)
        let safe = window.safeAreaLayoutGuide.layoutFrame
        XCTAssertFalse(frame.isEmpty)
        XCTAssertLessThan(frame.minX, safe.minX + 32)
        XCTAssertLessThan(frame.maxY, safe.midY)
        XCTAssertTrue(safe.contains(frame))
        XCTAssertTrue(input.window === window)
        let inputFrame = input.convert(input.bounds, to: window)
        XCTAssertGreaterThan(inputFrame.minY, safe.midY)
        XCTAssertEqual(inputFrame.height, 46, accuracy: 1)

        layer.show([person])
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(layer.selection.first?.id, person.id)
        XCTAssertTrue(comments.window === window)
        XCTAssertEqual(comments.convert(comments.bounds, to: window), frame)

        layer.dismiss()
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(comments.window === window)
        XCTAssertEqual(comments.convert(comments.bounds, to: window), frame)
        XCTAssertEqual(input.convert(input.bounds, to: window), inputFrame)
    }

    @MainActor func testRecordingChatButtonAppearsWhenRoomJoinsAfterFirstRender() async throws {
        let (runtime, room, _) = try await ChatPhotoFixture.make()
        runtime.imageOffline = true
        let live = RecordingLiveSession()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let map = UIView()
        window.rootViewController = UIHostingController(rootView: ZStack {
            MapProbe(view: map)
            RecordingChatButton(live: live).environment(runtime)
        })
        window.isHidden = false
        defer { window.isHidden = true; live.endSession(); runtime.stop() }
        func buttonHandlesTap() -> Bool {
            let center = CGPoint(x: map.bounds.midX, y: map.bounds.midY)
            let target = window.hitTest(map.convert(center, to: window), with: nil)
            return target != nil && target !== map
        }
        window.layoutIfNeeded()
        XCTAssertFalse(map.bounds.isEmpty)
        XCTAssertFalse(buttonHandlesTap())
        // Mount the button before the first automatic room connection, without
        // replacing the view or triggering an unrelated map refresh.
        try await live.enter(.init(roomId: room.id, destinationId: "park", title: room.title,
                                  region: "", state: "open", match: "inside"), runtime: runtime)
        XCTAssertEqual(live.room?.id, room.id)
        for _ in 0..<50 where !buttonHandlesTap() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(buttonHandlesTap(), "The chat button should appear as soon as the room is available")
        live.leave()
        for _ in 0..<50 where buttonHandlesTap() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(buttonHandlesTap())
    }
    #endif

    @MainActor func testRecordingToggleStaysAtTopAndReleasesMapWhenCollapsed() async throws {
        let url = try XCTUnwrap(URL(string: "https://chat.example.invalid"))
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: url,
                                     keychainService: "Hiking.ChatTests.\(UUID())")
        let api = DestinationAPI(baseURL: url, accountID: 1, tokens: auth)
        let time = ISO8601DateFormatter().string(from: Date())
        let room = ChatRoom(roomId: UUID().uuidString, title: "公园", type: "destination",
                            state: "open", revision: 1, timezone: "Asia/Shanghai", capabilities: ["read", "send"],
                            visibilityRevision: 1, serverTime: time, destinationId: "park")
        let rows = (1...4).map { index in
            ChatMessage(id: UUID().uuidString, roomId: room.id, version: 1, publishSeq: String(index),
                        mine: false, kind: "text", schemaVersion: 1, body: "到路口了",
                        submittedAt: time, publishedAt: time, expiresAt: "2099-01-01T00:00:00Z")
        }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let history = try encoder.encode(ChatHistory(items: rows, watermark: "4", visibilityRevision: 1, serverTime: time))
        let details = try encoder.encode(room)
        let runtime = ChatRuntime(api: api, exchange: { _, path, _, _, _ in
            if path.hasSuffix("/messages/") { return history }
            if path.hasSuffix("/\(room.id)/") { return details }
            throw URLError(.notConnectedToInternet)
        }, store: try ChatStore(directory: nil))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let recording = HikingRecordingSession(storeDirectory: directory)
        let live = recording.liveInteraction
        defer { live.endSession(); runtime.stop() }
        try await live.enter(.init(roomId: room.id, destinationId: "park", title: room.title, region: "",
                                   state: "open", match: "inside"), runtime: runtime)

        let map = UIView()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: ZStack(alignment: .topLeading) {
            MapProbe(view: map)
            RecordingMapComments(live: live, recording: recording, availableHeight: 240)
                .environment(runtime)
                .environment(\.scenePhase, .active)
                .dynamicTypeSize(.large)
                .environment(\.verticalSizeClass, .regular)
        }.frame(height: 260))
        window.isHidden = false
        defer { window.isHidden = true }
        func touchesMap(_ x: CGFloat, _ y: CGFloat) -> Bool {
            window.hitTest(map.convert(.init(x: x, y: y), to: window), with: nil) === map
        }
        // Portrait supports four messages. Compact height caps the feed at two.
        for expanded in [true, false, true] {
            live.expandedComments = expanded
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertFalse(touchesMap(28, 22))
            XCTAssertEqual(touchesMap(40, 64), !expanded)
            XCTAssertEqual(touchesMap(40, 90), !expanded)
            XCTAssertTrue(touchesMap(40, 198), "The map below the portrait feed stays interactive")
            XCTAssertTrue(touchesMap(map.bounds.width - 30, 64))
        }
        live.commentsEnabled = false
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(touchesMap(28, 22))
    }

    @MainActor func testContinuousCommentScrollStripLeavesMapInteractiveOnRight() async throws {
        let url = try XCTUnwrap(URL(string: "https://chat.example.invalid"))
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: url,
                                     keychainService: "Hiking.ChatTests.\(UUID())")
        let api = DestinationAPI(baseURL: url, accountID: 1, tokens: auth)
        let runtime = ChatRuntime(api: api, store: try ChatStore(directory: nil))
        let map = UIView()
        let controller = UIHostingController(rootView: ZStack {
            MapProbe(view: map)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(0..<12) { index in
                        let message = ChatMessage(id: String(index), roomId: "a", version: 1,
                                                  publishSeq: String(index), mine: false, kind: "text",
                                                  schemaVersion: 1, body: index == 0 ? String(repeating: "长消息", count: 12) : "好",
                                                  submittedAt: "", publishedAt: "", expiresAt: "")
                        LiveCommentRow(message: message, inspect: { _ in }, show: {}, scrollable: true)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .modifier(CommentHitMask())
            .environment(runtime)
            .dynamicTypeSize(.large)
            .mask(LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom))
        }.frame(width: 300, height: 180))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(300))
        func hit(_ x: CGFloat, _ y: CGFloat) -> UIView? {
            let p = map.convert(CGPoint(x: x, y: y), to: window)
            return window.hitTest(p, with: nil)
        }
        func scrollOwner(_ x: CGFloat, _ y: CGFloat) -> UIScrollView? {
            var target = hit(x, y)
            while let view = target, !(view is UIScrollView) { target = view.superview }
            return target as? UIScrollView
        }
        let scroll = try XCTUnwrap(scrollOwner(150, 16))
        XCTAssertTrue(scroll.isScrollEnabled)
        XCTAssertTrue(scroll.panGestureRecognizer.isEnabled)
        for offset in [CGFloat.zero, 36, scroll.contentSize.height - scroll.bounds.height, 0] {
            scroll.contentOffset.y = offset
            try await Task.sleep(for: .milliseconds(150))
            if offset == 0 {
                XCTAssertTrue(scrollOwner(270, 150) === scroll)
            } else if offset > 100 {
                XCTAssertTrue(hit(270, 16) === map)
                XCTAssertTrue(hit(190, 90) === map)
                XCTAssertTrue(hit(150, 34) === map)
            }
            // Avatar, padding, text, and inter-row gaps.
            for x in [4, 19, 50] {
                for y in [1, 16, 34, 52, 90, 178] {
                    XCTAssertTrue(scrollOwner(CGFloat(x), CGFloat(y)) === scroll, "x=\(x), y=\(y), offset=\(offset)")
                }
            }
        }
    }
}

private struct MapProbe: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
