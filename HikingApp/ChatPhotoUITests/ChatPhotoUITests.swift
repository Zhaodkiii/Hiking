import XCTest

nonisolated final class ChatPhotoUITests: XCTestCase {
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
