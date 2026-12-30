import XCTest

nonisolated final class ChatPhotoUITests: XCTestCase {
    @MainActor func testRecordingTabReturnsToSource() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let bar = app.tabBars.firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 30))
        // Launch recovery can present a paused activity over the tab bar.
        let close = app.buttons["recording.close"]
        if close.waitForExistence(timeout: 3) {
            close.tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 10))
        }
        for source in ["我的", "队伍", "消息", "首页"] {
            if source == "队伍" && !bar.buttons[source].exists { continue }
            let origin = bar.buttons[source]
            origin.tap()
            XCTAssertTrue(origin.isSelected)
            bar.buttons["徒步记录"].tap()
            XCTAssertTrue(close.waitForExistence(timeout: 10))
            XCTAssertTrue(origin.wait(for: \.isHittable, toEqual: false, timeout: 5))
            close.tap()
            XCTAssertTrue(origin.wait(for: \.isHittable, toEqual: true, timeout: 10))
            XCTAssertTrue(origin.isSelected)
        }
    }

    @MainActor func testRecordingLinkReturnsToPushedPage() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let profile = app.tabBars.buttons["我的"]
        XCTAssertTrue(profile.waitForExistence(timeout: 30))
        let close = app.buttons["recording.close"]
        if close.waitForExistence(timeout: 3) {
            close.tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 10))
        }
        profile.tap()
        app.buttons["设置"].firstMatch.tap()
        let storage = app.buttons["settings.storage"]
        XCTAssertTrue(storage.waitForExistence(timeout: 10))
        XCUIDevice.shared.system.open(URL(string: "hiking://recording")!)
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        XCTAssertTrue(storage.wait(for: \.isHittable, toEqual: true, timeout: 10))
    }

    @MainActor func testRecordingDrawerInitialPosition() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-chat-photo-ui-test", "-recording-zoom", "-recording-ready"]
        app.launch()
        let entry = app.buttons["live.recordHike"]
        XCTAssertTrue(entry.waitForExistence(timeout: 20))
        entry.tap()
        let start = app.buttons["recording.start"]
        XCTAssertTrue(start.wait(for: \.isHittable, toEqual: true, timeout: 10))
        func capture(_ name: String, _ button: XCUIElement) -> CGRect {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
            print("Drawer position", name, button.frame, app.frame)
            return button.frame
        }
        let initial = capture("Initial", start)
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.71))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.90))
        top.press(forDuration: 0.15, thenDragTo: bottom)
        let compact = app.buttons["recording.drawer"]
        XCTAssertTrue(compact.waitForExistence(timeout: 5))
        compact.tap()
        XCTAssertTrue(compact.waitForNonExistence(timeout: 5))
        let restored = capture("Restored", start)
        XCTAssertEqual(initial.midY, restored.midY, accuracy: 1)
        start.tap()
        XCTAssertTrue(compact.waitForExistence(timeout: 5))
        let metrics = capture("Compact", compact)
        XCTAssertEqual(metrics.midX, app.frame.midX, accuracy: 1)
        compact.tap()
        let pause = app.buttons["recording.pause"]
        XCTAssertTrue(pause.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let running = pause.frame
        _ = capture("Running", pause)
        pause.tap()
        let resume = app.buttons["recording.resume"]
        XCTAssertTrue(resume.wait(for: \.isHittable, toEqual: true, timeout: 5))
        _ = capture("Paused", resume)
        XCTAssertEqual(running.midY, resume.frame.midY, accuracy: 1)
    }

    @MainActor func testRecordingMapRoundTrip() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-chat-photo-ui-test", "-recording-zoom"]
        app.launch()
        let entry = app.buttons["live.recordHike"]
        let drawer = app.buttons["recording.drawer"]
        for _ in 0..<2 {
            XCTAssertTrue(entry.waitForExistence(timeout: 20))
            entry.tap()
            XCTAssertTrue(drawer.waitForExistence(timeout: 10))
            app.buttons["recording.close"].tap()
            XCTAssertTrue(drawer.waitForNonExistence(timeout: 5))
            XCTAssertTrue(entry.waitForExistence(timeout: 5))
            XCTAssertTrue(entry.isHittable)
        }
    }

    @MainActor func testRepeatedRecordingKeyboardToConversation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-chat-photo-ui-test", "-recording-photos"]
        app.launch()
        let chat = app.buttons["recording.chat"]
        let toggle = app.buttons["chat.toggleMap"]
        let list = app.collectionViews["chat.timeline"]
        let dismiss = app.buttons["chat.dismissKeyboard"]
        for round in 0..<3 {
            XCTAssertTrue(chat.waitForExistence(timeout: 12))
            let comments = app.scrollViews["chat.liveComments"].firstMatch
            XCTAssertTrue(comments.waitForExistence(timeout: 5))
            let commentHeight = comments.frame.height
            chat.tap()
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            XCTAssertTrue(dismiss.waitForExistence(timeout: 4))
            XCTAssertFalse(app.buttons["chat.speech"].exists)
            XCTAssertTrue(app.buttons["chat.attach"].exists)
            if round == 0 {
                _ = XCUIScreen.main.screenshot()
                dismiss.tap()
                XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
                XCTAssertTrue(chat.waitForExistence(timeout: 5))
                chat.tap()
                XCTAssertTrue(dismiss.waitForExistence(timeout: 4))
            }
            let keyboardVisible = app.keyboards.firstMatch.exists
            if app.frame.height >= 850, app.frame.width < app.frame.height {
                XCTAssertEqual(comments.frame.height, commentHeight, accuracy: 1)
            }
            _ = XCUIScreen.main.screenshot()
            if keyboardVisible { XCTAssertTrue(app.keyboards.firstMatch.exists) }
            XCTAssertTrue(toggle.isHittable)
            toggle.tap()
            XCTAssertTrue(list.waitForExistence(timeout: 5))
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
            XCTAssertFalse(dismiss.exists)
            app.navigationBars.buttons["chat.toggleMap"].tap()
            XCTAssertTrue(app.buttons["recording.drawer"].waitForExistence(timeout: 5))
        }
    }

    @MainActor func testMapPhotoOnlyAttachments() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-chat-photo-ui-test", "-recording-photos"]
        app.launch()
        let chat = app.buttons["recording.chat"]
        XCTAssertTrue(chat.waitForExistence(timeout: 12))
        chat.tap()
        let attach = app.buttons["chat.attach"]
        let album = app.buttons["chat.album.category.相册"]
        let extra = ["提到地点", "大致位置", "路线", "行程"]
        XCTAssertTrue(attach.waitForExistence(timeout: 5))
        attach.tap()
        XCTAssertTrue(album.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["chat.album.camera"].exists)
        for name in extra { XCTAssertFalse(app.buttons["chat.album.category." + name].exists) }
        app.buttons["chat.album.close"].tap()
        XCTAssertTrue(app.buttons["chat.dismissKeyboard"].waitForExistence(timeout: 5))
        app.buttons["chat.toggleMap"].tap()
        XCTAssertTrue(app.collectionViews["chat.timeline"].waitForExistence(timeout: 5))
        attach.tap()
        XCTAssertTrue(album.waitForExistence(timeout: 5))
        for name in extra { XCTAssertTrue(app.buttons["chat.album.category." + name].exists) }
    }

    @MainActor func testRecordingPhotosSwipeToDismiss() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-chat-photo-ui-test", "-recording-photos"]
        app.launch()
        let close = app.buttons["关闭"].firstMatch
        let drawer = app.buttons["recording.drawer"]
        let list = app.collectionViews["chat.timeline"]
        let photos = app.descendants(matching: .any).matching(identifier: "chat.thumbnail")
        func openAndSwipeBack(to origin: XCUIElement) throws {
            XCTAssertTrue(origin.waitForExistence(timeout: 12))
            XCTAssertTrue(photos.firstMatch.waitForExistence(timeout: 6))
            let photo = try XCTUnwrap(photos.allElementsBoundByIndex.last(where: { $0.isHittable }))
            photo.tap()
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            // A cancelled interactive transition must keep the current photo open.
            center.press(forDuration: 0.06, thenDragTo: center.withOffset(CGVector(dx: 1, dy: 36)),
                         withVelocity: .slow, thenHoldForDuration: 0.35)
            XCTAssertTrue(close.isHittable)
            center.press(forDuration: 0.06, thenDragTo: center.withOffset(CGVector(dx: 4, dy: 330)),
                         withVelocity: .fast, thenHoldForDuration: 0)
            XCTAssertTrue(close.waitForNonExistence(timeout: 4))
            XCTAssertTrue(origin.waitForExistence(timeout: 4))
            XCTAssertTrue(photo.isHittable)
            photo.tap()
            XCTAssertTrue(close.waitForExistence(timeout: 4))
            close.tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 4))
            XCTAssertTrue(origin.isHittable)
        }
        try openAndSwipeBack(to: drawer)
        app.buttons["recording.chat"].tap()
        let chat = app.buttons["chat.toggleMap"]
        XCTAssertTrue(chat.waitForExistence(timeout: 5))
        // With the composer visible the map, not the drawer, presents the gallery.
        let comment = try XCTUnwrap(photos.allElementsBoundByIndex.last(where: { $0.isHittable }))
        comment.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 4))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 4))
        if !chat.exists { app.buttons["recording.chat"].tap() }
        XCTAssertTrue(chat.waitForExistence(timeout: 5))
        chat.tap()
        try openAndSwipeBack(to: list)
    }

    @MainActor func testImageDragDoesNotOpenAndTapReturnsToSameRow() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-chat-photo-ui-test"]
        app.launch()
        let list = app.collectionViews["chat.timeline"]
        XCTAssertTrue(list.waitForExistence(timeout: 15))
        let close = app.buttons["关闭"]
        let origin = app.coordinate(withNormalizedOffset: .zero)
        func photoPoint() throws -> XCUICoordinate {
            let mid = list.frame.midY
            let cell = try XCTUnwrap(list.cells.allElementsBoundByIndex.filter { $0.frame.contains(
                CGPoint(x: list.frame.midX, y: mid)) }.first)
            let point = CGVector(dx: cell.frame.maxX - 60, dy: cell.frame.midY)
            return origin.withOffset(point)
        }
        let start = list.cells.firstMatch.identifier
        for index in 0..<10 {
            let point = try photoPoint()
            let dy: CGFloat = (index / 2).isMultiple(of: 2) ? 230 : -230
            point.press(forDuration: 0.04, thenDragTo: point.withOffset(CGVector(dx: 2, dy: dy)),
                        withVelocity: .fast, thenHoldForDuration: 0)
            XCTAssertFalse(close.exists)
            if index == 0 { XCTAssertNotEqual(start, list.cells.firstMatch.identifier) }
        }
        let cell = list.cells.firstMatch
        let anchor = cell.identifier
        let y = cell.frame.minY
        // First presentation is disk-only. Reopen the same item from decoded memory.
        for _ in 0..<2 {
            try photoPoint().tap()
            XCTAssertTrue(close.waitForExistence(timeout: 4))
            XCTAssertFalse(app.descendants(matching: .any)["正在加载大图"].exists)
            close.tap()
            XCTAssertTrue(list.waitForExistence(timeout: 4))
            XCTAssertEqual(cell.identifier, anchor)
            XCTAssertEqual(cell.frame.minY, y, accuracy: 1)
        }
    }
}

extension ChatPhotoUITests {
    @MainActor func testGalleryPagingBothDirections() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-chat-photo-ui-test", "-gallery-paging"]
        app.launch()
        func check(_ page: Int) {
            let button = app.buttons["第 \(page) 张，共 6 张"]
            XCTAssertTrue(button.waitForExistence(timeout: 6))
            XCTAssertTrue(button.isSelected)
        }
        check(3)
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        var previous = 3
        for page in [4, 5, 6, 5, 4, 3, 2, 1] {
            let delta = app.frame.width * (page > previous ? 0.62 : -0.62)
            previous = page
            center.withOffset(CGVector(dx: delta / 2, dy: 0)).press(forDuration: 0.05,
                thenDragTo: center.withOffset(CGVector(dx: -delta / 2, dy: 0)), withVelocity: .fast, thenHoldForDuration: 0)
            check(page)
        }
        app.buttons["第 4 张，共 6 张"].tap()
        check(4)
    }
}

extension ChatPhotoUITests {
    @MainActor func testCaptureRequirementsScreens() {
        let app = XCUIApplication()
        func launch() {
            app.terminate()
            app.launch()
            _ = app.tabBars.firstMatch.waitForExistence(timeout: 30)
        }
        func capture(_ name: String) {
            Thread.sleep(forTimeInterval: 2)
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        func tapText(_ text: String) -> Bool {
            let item = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", text)).firstMatch
            guard item.waitForExistence(timeout: 5), item.isHittable else { return false }
            item.tap()
            return true
        }
        launch()
        app.tabBars.buttons["徒步记录"].tap()
        if app.buttons["recording.close"].waitForExistence(timeout: 10) { capture("记录-地图") }

        launch()
        app.tabBars.buttons["更多"].tap()
        let camera = app.staticTexts["相机"].firstMatch
        if camera.waitForExistence(timeout: 5), camera.isHittable {
            camera.tap()
            capture("相机-主页")
        }

        launch()
        app.tabBars.buttons["更多"].tap()
        let profile = app.staticTexts["我的"].firstMatch
        if profile.waitForExistence(timeout: 5), profile.isHittable {
            profile.tap()
            capture("我的-主页")
        }

        launch()
        app.tabBars.buttons["我的"].tap()
        app.buttons["profile.createTeam"].tap()
        capture("队伍-发起")

        launch()
        if tapText("搜索地点或线路") { capture("首页-搜索") }
    }
}

extension ChatPhotoUITests {
    @MainActor func testCaptureModuleScreens() {
        let app = XCUIApplication()
        func capture(_ name: String) {
            Thread.sleep(forTimeInterval: 2)
            let item = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            item.name = name
            item.lifetime = .keepAlways
            add(item)
        }
        func openText(_ name: String) -> Bool {
            let item = app.staticTexts[name].firstMatch
            guard item.waitForExistence(timeout: 4), item.isHittable else { return false }
            item.tap()
            return true
        }
        func back() {
            let button = app.navigationBars.buttons.element(boundBy: 0)
            if button.exists, button.isHittable { button.tap() }
        }
        app.launch()
        _ = app.tabBars.firstMatch.waitForExistence(timeout: 30)
        let profile = app.tabBars.buttons["我的"]
        if profile.exists {
            profile.tap()
            if openText("路线与活动") { capture("我的-路线与活动"); back() }
            if openText("收藏线路") { capture("我的-收藏线路"); back() }
            if openText("离线下载") { capture("我的-离线下载"); back() }
            let settings = app.buttons["设置"].firstMatch
            if settings.exists, settings.isHittable {
                settings.tap()
                capture("我的-设置")
                if openText("徒步云同步") { capture("记录-云同步"); back() }
            }
        }
    }
}
