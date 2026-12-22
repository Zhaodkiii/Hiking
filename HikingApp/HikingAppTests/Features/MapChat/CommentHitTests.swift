import SwiftUI
import XCTest
@testable import HikingApp

nonisolated final class CommentHitTests: XCTestCase {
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
        for offset in [CGFloat.zero, 36, scroll.contentSize.height - scroll.bounds.height] {
            scroll.contentOffset.y = offset
            try await Task.sleep(for: .milliseconds(150))
            if offset == 0 {
                XCTAssertTrue(scrollOwner(270, 150) === scroll)
            } else if offset > 100 {
                XCTAssertTrue(hit(270, 16) === map)
            }
            // Avatar, padding, text, inter-row gap and the space after short messages.
            for x in [4, 19, 50, 150, 210] {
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
