import XCTest
import SwiftUI
@testable import HikingApp

private nonisolated final class AdminTabFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "admin-tab.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, url.lastPathComponent == "hiking-capabilities" else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let data = Data(#"{"code":0,"msg":"success","data":{"allowed_actions":["view","edit","publish","reassign","publish_routes"]}}"#.utf8)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

nonisolated final class HikingAdminTabTests: XCTestCase {
    @MainActor func testPlaceManagementTab() async throws {
        URLProtocol.registerClass(AdminTabFixture.self)
        defer { URLProtocol.unregisterClass(AdminTabFixture.self) }
        let base = URL(string: "https://admin-tab.invalid")!
        let provider = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: base,
                                         keychainService: "Hiking.TabTests.\(UUID().uuidString)")
        let payload = Data(#"{"user_id":38,"exp":4102444800}"#.utf8).base64EncodedString()
        await provider.setTokens(.init(accessToken: "test.\(payload).fixture", refreshToken: "",
                                       expiresAt: Date().addingTimeInterval(3600), tokenType: "Bearer"))
        let allowed = try await DestinationAPI(baseURL: base, accountID: 38, tokens: provider).capabilities()
        XCTAssertTrue(allowed.contains("view"))
        let live = AppContainer.live().contentDependencies.coordinator
        let deps = AppCoordinatorDependencies(sessionStore: live.sessionStore, lifecycle: live.lifecycle,
            authRepository: live.authRepository, accountManagementRepository: live.accountManagementRepository,
            makeLoginViewModel: live.makeLoginViewModel,
            makeDestinationAPI: { DestinationAPI(baseURL: base, accountID: $0, tokens: provider) },
            makeHikingOSSContext: { _ in nil }, makeAccountManagementViewModel: live.makeAccountManagementViewModel,
            notificationStore: live.notificationStore)
        let session = UserSession(accountID: 38, email: "", displayName: "测试", signedInAt: Date(), signInMethod: .phone)
        let view = SupportMainCoordinatorView(session: session, identityReady: true, cloudReady: true, dependencies: deps)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        window.rootViewController = UIHostingController(rootView: view.environment(\.scenePhase, .active))
        window.makeKeyAndVisible()
        func tabBar(_ parent: UIView) -> UITabBar? {
            if let bar = parent as? UITabBar { return bar }
            for child in parent.subviews {
                if let found = tabBar(child) { return found }
            }
            return nil
        }
        for _ in 0..<50 {
            try await Task.sleep(for: .milliseconds(100))
            if tabBar(window)?.items?.contains(where: { $0.title == "地点管理" }) == true { break }
        }
        try await Task.sleep(for: .milliseconds(600))
        let screenshot = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: screenshot)
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertEqual(tabBar(window)?.items?.compactMap(\.title), ["首页", "徒步记录", "消息", "地点管理", "我的"])
        await provider.clearTokens()
    }
}
