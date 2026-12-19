import SwiftUI
import XCTest
@testable import HikingApp

nonisolated final class CommentHitTests: XCTestCase {
    @MainActor func testPassThrough() async throws {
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
                                                  schemaVersion: 1, body: index == 0 ? "这是比较长的消息" : "好",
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
        XCTAssertTrue(hit(250, 16) === map)
        XCTAssertTrue(hit(4, 16) === map)
        XCTAssertFalse(hit(19, 16) === map)
        var target = hit(150, 16)
        while let view = target, !(view is UIScrollView) { target = view.superview }
        let scroll = try XCTUnwrap(target as? UIScrollView)
        XCTAssertTrue(hit(150, 52) === map)
        XCTAssertTrue(hit(50, 34) === map)
        scroll.contentOffset.y = 36
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(hit(150, 16) === map)
        XCTAssertFalse(hit(50, 16) === map)
    }
}

private struct MapProbe: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
