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
            // Team is only shown for accounts with active teams.
            for title in titles where title != titles[2] || tabs.buttons[title].exists {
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
            for (id, zh, en) in [
                ("settings.account", "账号与安全", "Account & Security"),
                ("settings.privacy", "隐私设置", "Privacy Settings"),
                ("settings.location", "定位权限", "Location Access")
            ] {
                XCTAssertEqual(app.buttons[id].firstMatch.label, chinese ? zh : en)
            }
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

extension LocalizationUITests {
    @MainActor private func openChineseSettings(large: Bool = false) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        if large {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
        }
        app.launch()
        let profile = app.tabBars.buttons["我的"].firstMatch
        XCTAssertTrue(profile.waitForExistence(timeout: 40))
        let close = app.buttons["recording.close"].firstMatch
        if close.waitForExistence(timeout: 3) {
            close.tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 10))
        }
        profile.tap()
        let settings = app.buttons["设置"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        XCTAssertTrue(app.buttons["settings.account"].firstMatch.waitForExistence(timeout: 15))
        return app
    }

    @MainActor private func recordSettings(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    @MainActor func testSettingsDetailsAndReturn() throws {
        continueAfterFailure = false
        let app = try openChineseSettings()
        for (key, title) in [("notice.settings", "消息通知"), ("hiking.sync.settings", "徒步云同步"),
                             ("settings.privacy", "隐私设置"), ("settings.location", "定位与隐私"),
                             ("settings.storage", "存储空间")] {
            let entry = app.buttons[key].firstMatch
            XCTAssertTrue(entry.waitForExistence(timeout: 10))
            entry.tap()
            let page = app.navigationBars[title]
            XCTAssertTrue(page.waitForExistence(timeout: 15), title)
            recordSettings(title)
            if key == "settings.storage" {
                let clear = app.buttons["storage.clear"].firstMatch
                XCTAssertTrue(clear.waitForExistence(timeout: 5))
                if clear.isEnabled {
                    let amount = clear.label
                    let selection = app.buttons["图片"].firstMatch.value as? String
                    clear.tap()
                    let prompt = app.staticTexts["清理所选缓存？"].firstMatch
                    XCTAssertTrue(prompt.waitForExistence(timeout: 5))
                    recordSettings("clear-confirm")
                    let cancel = app.buttons["取消"].firstMatch
                    if cancel.exists {
                        cancel.tap()
                    } else {
                        // Compact popovers use the surrounding dismissal region.
                        let outside = app.otherElements["PopoverDismissRegion"].firstMatch
                        XCTAssertTrue(outside.exists)
                        let point = outside.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.65))
                        XCTAssertFalse(app.popovers.firstMatch.frame.contains(point.screenPoint))
                        point.tap()
                    }
                    XCTAssertTrue(prompt.waitForNonExistence(timeout: 5))
                    XCTAssertEqual(clear.label, amount)
                    XCTAssertEqual(app.buttons["图片"].firstMatch.value as? String, selection)
                    recordSettings("clear-cancelled")
                }
            }
            page.buttons.firstMatch.tap()
            XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 10))
        }
    }

    @MainActor func testSettingsLegalPages() throws {
        continueAfterFailure = false
        let app = try openChineseSettings()
        for (key, name) in [("用户协议", "terms"), ("隐私政策", "privacy")] {
            app.buttons[key].firstMatch.tap()
            let bar = app.navigationBars[key]
            XCTAssertTrue(bar.waitForExistence(timeout: 10))
            let retry = app.buttons["重试"].firstMatch
            if retry.waitForExistence(timeout: 17) {
                let browser = app.descendants(matching: .any)["在浏览器中打开"].firstMatch
                XCTAssertTrue(browser.exists)
                recordSettings(name + "-fallback")
                retry.tap()
                if retry.waitForExistence(timeout: 17) {
                    recordSettings(name + "-retry")
                    if name == "privacy" {
                        browser.tap()
                        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 12))
                        Thread.sleep(forTimeInterval: 2)
                        recordSettings("browser")
                        app.activate()
                        XCTAssertTrue(bar.waitForExistence(timeout: 10))
                    }
                }
            }
            XCTAssertTrue(retry.exists || app.webViews.firstMatch.exists)
            recordSettings(name)
            bar.buttons.firstMatch.tap()
            XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 10))
        }
    }

    @MainActor func testSettingsLargeText() throws {
        continueAfterFailure = false
        let app = try openChineseSettings(large: true)
        recordSettings("large-top")
        let storage = app.buttons["settings.storage"].firstMatch
        for _ in 0..<3 {
            if storage.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(storage.isHittable)
        storage.tap()
        XCTAssertTrue(app.navigationBars["存储空间"].waitForExistence(timeout: 15))
        recordSettings("large-storage")
    }
}

extension LocalizationUITests {
    @MainActor func testPhoneLoginInputWithoutSendingSMS() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "-auth.login.initial_legal_prompt_accepted", "YES"]
        app.launch()
        let tabs = app.tabBars.firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 45))
        let close = app.buttons["recording.close"].firstMatch
        if close.waitForExistence(timeout: 3) { close.tap() }
        tabs.buttons["我的"].tap()
        let login = app.buttons["登录"].firstMatch
        try XCTSkipUnless(login.waitForExistence(timeout: 8), "需要游客环境")
        login.tap()
        let phone = app.buttons["login.phone"].firstMatch
        XCTAssertTrue(phone.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["login.email"].exists)
        XCTAssertFalse(app.buttons["login.google"].exists)
        try captureLogin("CN")
        phone.tap()
        let number = app.textFields["login.number"].firstMatch
        XCTAssertTrue(number.waitForExistence(timeout: 8))
        let send = app.buttons["获取验证码"].firstMatch
        XCTAssertFalse(send.isEnabled)
        number.tap()
        number.typeText("13800001234")
        XCTAssertTrue(send.isEnabled)
        app.buttons["清空"].firstMatch.tap()
        XCTAssertFalse(send.isEnabled)
    }

    @MainActor private func captureLogin(_ name: String) throws {
        let screen = XCUIScreen.main.screenshot()
        let shot = XCTAttachment(screenshot: screen)
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor func testInternationalLogin() throws {
        continueAfterFailure = false
        for region in ["US", "IR"] {
            let app = XCUIApplication()
            app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_\(region)",
                                   "-auth.login.initial_legal_prompt_accepted", "YES"]
            app.launch()
            let tabs = app.tabBars.firstMatch
            XCTAssertTrue(tabs.waitForExistence(timeout: 45))
            let close = app.buttons["recording.close"].firstMatch
            if close.waitForExistence(timeout: 3) { close.tap() }
            tabs.buttons["我的"].tap()
            let login = app.buttons["登录"].firstMatch
            try XCTSkipUnless(login.waitForExistence(timeout: 8), "需要游客环境")
            login.tap()
            let email = app.buttons["login.email"].firstMatch
            XCTAssertTrue(email.waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["login.phone"].exists)
            XCTAssertEqual(app.buttons["login.google"].exists, region == "US")
            try captureLogin(region)
            email.tap()
            let address = app.textFields["login.address"].firstMatch
            XCTAssertTrue(address.waitForExistence(timeout: 8))
            let send = app.buttons["获取验证码"].firstMatch
            XCTAssertFalse(send.isEnabled)
            address.tap()
            address.typeText("walker@example.org")
            XCTAssertTrue(send.isEnabled)
            try captureLogin("email")
            app.terminate()
        }
    }
}
