import XCTest

nonisolated final class TrailPortraitUITests: XCTestCase {
    @MainActor func testAdultOutfitsAndPortrait() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-plaza-test", "-my-outings", "-few", "-wardrobe", "-AppleLanguages", "(zh-Hans)"]
        app.launch()
        let star = app.buttons["wardrobe.item.4"].firstMatch
        XCTAssertTrue(star.waitForExistence(timeout:30))
        for index in [5,6,4] {
            let outfit = app.buttons["wardrobe.item.\(index)"].firstMatch
            if !outfit.isHittable { app.swipeUp() }
            outfit.tap()
            XCTAssertTrue(outfit.isSelected)
            let portrait = app.descendants(matching:.any)["wardrobe.avatar"].firstMatch
            XCTAssertTrue(portrait.waitForExistence(timeout: 4))
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "Wardrobe\(index)"
            shot.lifetime = .keepAlways
            add(shot)
        }
        app.buttons["保存"].firstMatch.tap()
        XCTAssertTrue(star.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        app.launch()
        XCTAssertTrue(star.waitForExistence(timeout: 30))
        XCTAssertTrue(star.isSelected)
    }
}
