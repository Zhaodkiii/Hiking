import SwiftUI
import XCTest
@testable import HikingApp

nonisolated final class FeedbackSurfaceTests: XCTestCase {
    @MainActor private func fixture() async throws -> (UIWindow, NotificationAssemblyProduct) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let assembly = NotificationAssembly.makeCore(logger: ConsoleLogger())
        let root = NotificationHostView(store: assembly.notificationStore) {
            NavigationStack {
                List {
                    Label("消息通知", systemImage: "bell")
                    Label("隐私", systemImage: "lock")
                }.navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
            }
        }.environment(\.scenePhase, .active).environment(\.appFeedback, AppFeedback(client: assembly.notificationClient))
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
        try await settle()
        return (window, assembly)
    }

    @MainActor private func cleanup(_ window: UIWindow, _ assembly: NotificationAssemblyProduct) {
        assembly.notificationStore.enterBackground()
        window.rootViewController?.dismiss(animated: false)
        window.isHidden = true
        window.rootViewController = nil
        window.windowScene = nil
    }

    @MainActor private func settle() async throws { try await Task.sleep(for: .milliseconds(410)) }

    @MainActor private func overlay(_ window: UIWindow) -> FeedbackWindow? {
        window.windowScene?.windows.compactMap { $0 as? FeedbackWindow }.first { !$0.isHidden }
    }

    @MainActor private func capture(_ window: UIWindow, _ name: String) throws {
        let layer = try XCTUnwrap(overlay(window))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let frame = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            XCTAssertTrue(layer.drawHierarchy(in: layer.bounds, afterScreenUpdates: true))
        }
        let image = XCTAttachment(image: frame)
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    @MainActor func testSheetKeepsKeyboardAndCloseControlWhileBannerIsVisible() async throws {
        let (window, assembly) = try await fixture()
        defer { cleanup(window, assembly) }
        let sheet = UIViewController()
        sheet.view.backgroundColor = .systemBackground
        sheet.title = "编辑资料"
        sheet.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close)
        let input = UITextField(frame: CGRect(x: 16, y: 92, width: window.bounds.width - 32, height: 44))
        input.borderStyle = .roundedRect
        input.text = "徒步者"
        sheet.view.addSubview(input)
        let nav = UINavigationController(rootViewController: sheet)
        nav.sheetPresentationController?.detents = [.medium(), .large()]
        window.rootViewController?.present(nav, animated: false)
        try await settle()
        XCTAssertTrue(input.becomeFirstResponder())
        try await settle()
        let feedback = AppFeedback(client: assembly.notificationClient)
        feedback.error("网络暂时不可用，请稍后重试。", title: "资料未保存", source: "profile")
        try await settle()
        let layer = try XCTUnwrap(overlay(window))
        let card = try XCTUnwrap(layer.target)
        XCTAssertTrue(window.isKeyWindow)
        XCTAssertTrue(input.isFirstResponder)
        XCTAssertFalse(layer.canBecomeKey)
        XCTAssertGreaterThanOrEqual(card.frame.minY, window.safeAreaInsets.top + 44)
        XCTAssertNil(layer.hitTest(CGPoint(x: 10, y: 10), with: nil))
        XCTAssertNotNil(layer.hitTest(card.center, with: nil))
        XCTAssertGreaterThanOrEqual(card.frame.height, 44)
        let navRect = nav.navigationBar.convert(nav.navigationBar.bounds, to: layer)
        XCTAssertFalse(navRect.intersects(card.frame))
        XCTAssertFalse(input.convert(input.bounds, to: layer).intersects(card.frame))
        try capture(window, "Feedback-Sheet")
        assembly.notificationStore.dismissBanner(id: assembly.notificationStore.currentBanner?.id)
        try await settle()
        XCTAssertNil(overlay(window))
        XCTAssertTrue(input.isFirstResponder)
    }

    @MainActor func testFullScreenPassiveToastNeverStealsTouchOrFocus() async throws {
        let (window, assembly) = try await fixture()
        defer { cleanup(window, assembly) }
        let page = UIHostingController(rootView: NavigationStack {
            Image(systemName: "photo").font(.largeTitle).navigationTitle("相册")
        })
        page.modalPresentationStyle = .fullScreen
        window.rootViewController?.present(page, animated: false)
        try await settle()
        AppFeedback(client: assembly.notificationClient).success("照片已保存")
        try await settle()
        let layer = try XCTUnwrap(overlay(window))
        let card = try XCTUnwrap(layer.target)
        XCTAssertNil(layer.hitTest(card.center, with: nil))
        XCTAssertLessThan(card.frame.maxY, window.bounds.maxY - window.safeAreaInsets.bottom - 44)
        XCTAssertGreaterThan(card.frame.minY, window.bounds.midY)
        XCTAssertTrue(window.isKeyWindow)
        try capture(window, "Feedback-FullScreen")
    }

    @MainActor func testNativeConfirmationBlocksDeliveryAndResumesExactlyOnce() async throws {
        let (window, assembly) = try await fixture()
        defer { cleanup(window, assembly) }
        let alert = UIAlertController(title: "删除记录？", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        window.rootViewController?.present(alert, animated: false)
        try await settle()
        var shown = 0
        assembly.notificationClient.publish(.init(message: "新消息", level: .info, presentation: .banner,
                                                  onPresent: { shown += 1 }))
        try await settle()
        XCTAssertNil(overlay(window))
        XCTAssertEqual(shown, 0)
        alert.dismiss(animated: false)
        try await settle()
        XCTAssertNotNil(overlay(window))
        XCTAssertEqual(shown, 1)
    }

    @MainActor func testBannerAndToastStopGrowingAtXXLWithoutChangingPageTextSize() async throws {
        let (window, assembly) = try await fixture()
        defer { cleanup(window, assembly) }
        let page = try XCTUnwrap(window.rootViewController)
        window.overrideUserInterfaceStyle = .dark
        for style in [NotificationPresentation.banner, .toast] {
            page.traitOverrides.preferredContentSizeCategory = .extraExtraLarge
            assembly.notificationClient.publish(.init(
                title: style == .banner ? "行程提醒" : nil, message: "周六的集合时间有调整，请查看最新安排。",
                level: .info, presentation: style, source: "limit.\(style.rawValue)", autoDismissAfter: 8))
            try await settle()
            let target = try XCTUnwrap(overlay(window)?.target)
            let capped = target.frame.height
            XCTAssertGreaterThan(capped, 44)
            page.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
            try await settle()
            XCTAssertEqual(page.traitCollection.preferredContentSizeCategory, .accessibilityExtraExtraExtraLarge)
            XCTAssertEqual(target.frame.height, capped, accuracy: 1)
            XCTAssertLessThan(target.frame.height, 150)
            if style == .banner {
                try capture(window, "Feedback-Capped-Banner")
                assembly.notificationStore.dismissBanner(id: assembly.notificationStore.currentBanner?.id)
            } else {
                XCTAssertFalse(target.isUserInteractionEnabled)
                assembly.notificationStore.dismissToast(id: assembly.notificationStore.currentToast?.id)
            }
        }
    }

    @MainActor func testLongToastCanBeReadAtAccessibilitySizeAndDoesNotCoverNavigation() async throws {
        let (window, assembly) = try await fixture()
        defer { cleanup(window, assembly) }
        window.rootViewController?.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        window.overrideUserInterfaceStyle = .dark
        try await settle()
        let message = String(repeating: "保存完成，可在我的记录中查看。", count: 30)
        AppFeedback(client: assembly.notificationClient).info(message)
        try await settle()
        let layer = try XCTUnwrap(overlay(window))
        let card = try XCTUnwrap(layer.target)
        XCTAssertGreaterThan(card.frame.minY, window.safeAreaInsets.top + 44)
        XCTAssertLessThanOrEqual(card.frame.height, window.bounds.height * 0.45)
        XCTAssertNotNil(layer.hitTest(card.center, with: nil))
        try capture(window, "Feedback-AX-Dark")
    }

    @MainActor func testAppAlertIsPresentedOnTopOfSheetAndRemovedOnAccountSwitch() async throws {
        let (window, assembly) = try await fixture()
        defer { cleanup(window, assembly) }
        let sheet = UIViewController()
        window.rootViewController?.present(sheet, animated: false)
        try await settle()
        assembly.notificationClient.publish(.init(title: "确认", message: "测试", level: .warning, presentation: .alert))
        try await settle()
        let native = try XCTUnwrap(sheet.presentedViewController as? UIAlertController)
        XCTAssertEqual(native.title, "确认")
        XCTAssertEqual(native.actions.count, 1)
        XCTAssertNil(overlay(window))
        assembly.notificationStore.resetForAccountChange()
        try await settle()
        XCTAssertNil(sheet.presentedViewController)
        XCTAssertTrue(window.rootViewController?.presentedViewController === sheet)
    }

    @MainActor func testOnlyVisibleGroupMayActAndRetractionCancelsQueuedMessage() {
        let hub = NoticeHub.shared
        let active = hub.active
        let room = hub.visibleRoom
        let recording = hub.recording
        defer {
            hub.clearBanners()
            hub.active = active
            hub.visibleRoom = room
            hub.recording = recording
        }
        hub.active = true
        hub.recording = false
        hub.visibleRoom = nil
        func offer(_ event: String, _ group: String) {
            hub.offer(.init(group: group, id: event, route: event, title: "测试消息"))
        }
        offer("1", "a")
        offer("2", "a")
        XCTAssertEqual(hub.banner?.id, "2")
        offer("3", "b")
        hub.dismissBanner("3")
        hub.visibleRoom = "a"
        XCTAssertNil(hub.banner)
        offer("4", "a")
        XCTAssertNil(hub.banner)
        offer("5", "c")
        XCTAssertEqual(hub.banner?.id, "5")
        hub.recording = true
        XCTAssertNil(hub.banner)
    }
}
