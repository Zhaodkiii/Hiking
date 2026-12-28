import XCTest

nonisolated final class LocalizationUITests: XCTestCase {
    @MainActor func testProfileAndStorageInBothLanguages() {
        continueAfterFailure = false
        for chinese in [false, true] {
            let app = XCUIApplication()
            let language = chinese ? "zh-Hans" : "en"
            app.launchArguments = ["-AppleLanguages", "(\(language))", "-AppleLocale", chinese ? "zh_CN" : "en_US"]
            app.launch()
            let tabs = app.tabBars.firstMatch
            XCTAssertTrue(tabs.waitForExistence(timeout: 30))
            let close = app.buttons["recording.close"]
            if close.waitForExistence(timeout: 2) {
                close.tap()
                XCTAssertTrue(close.waitForNonExistence(timeout: 10))
            }
            let titles = chinese ? ["首页", "徒步记录", "队伍", "消息", "我的"] :
                ["Home", "Hike Log", "Team", "Messages", "Profile"]
            for title in titles {
                XCTAssertTrue(tabs.buttons[title].waitForExistence(timeout: 5), title)
            }
            tabs.buttons[titles[4]].tap()
            let settings = app.buttons[chinese ? "设置" : "Settings"].firstMatch
            XCTAssertTrue(settings.waitForExistence(timeout: 10))
            settings.tap()
            let storage = app.buttons["settings.storage"].firstMatch
            XCTAssertTrue(storage.waitForExistence(timeout: 10))
            let title = chinese ? "存储空间" : "Storage"
            XCTAssertEqual(storage.label, title)
            XCTAssertEqual(app.buttons["notice.settings"].firstMatch.label, chinese ? "消息通知" : "Notifications")
            let snapshot = XCTAttachment(screenshot: app.screenshot())
            snapshot.name = "Settings-\(language)"
            snapshot.lifetime = .keepAlways
            add(snapshot)
            storage.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 10))
            app.terminate()
        }
    }
}
