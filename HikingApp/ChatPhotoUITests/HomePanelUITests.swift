import XCTest

nonisolated final class HomePanelUITests: XCTestCase {
    @MainActor func testFastPullFromTopSkipsPreview() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-home-panel-test"]
        app.launch()
        let header = app.staticTexts["panel.header"]
        XCTAssertTrue(header.waitForExistence(timeout: 20))
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.31))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.64))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: XCUIGestureVelocity(rawValue: 2400), thenHoldForDuration: 0)
        XCTAssertGreaterThan(header.frame.midY, app.frame.height * 0.80)
    }

    @MainActor func testScrollAndDrawerShareOneDrag() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-home-panel-test"]
        app.launch()
        let header = app.staticTexts["panel.header"]
        XCTAssertTrue(header.waitForExistence(timeout: 20))
        let top = header.frame.minY
        let height = app.frame.height
        let first = app.staticTexts["panel.row.0"]
        XCTAssertTrue(first.waitForExistence(timeout: 4))
        let spacing = first.frame.minY - top
        func drag(_ start: CGFloat, _ end: CGFloat) {
            let a = app.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: start))
            let b = app.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: end))
            a.press(forDuration: 0.1, thenDragTo: b, withVelocity: .slow, thenHoldForDuration: 0.35)
        }
        drag(0.65, 0.49)
        XCTAssertEqual(header.frame.minY, top, accuracy: 3)
        XCTAssertFalse(first.isHittable)
        // One uninterrupted downward swipe must consume the scrolled rows and reach preview.
        drag(0.28, 0.87)
        XCTAssertGreaterThan(header.frame.minY - top, height * 0.30)
        XCTAssertLessThan(header.frame.minY - top, height * 0.55)
        XCTAssertEqual(first.frame.minY - header.frame.minY, spacing, accuracy: 4)
        // The inverse gesture should continue through full height and into the list.
        drag(0.88, 0.22)
        XCTAssertEqual(header.frame.minY, top, accuracy: 3)
        XCTAssertFalse(first.isHittable)
    }
}
