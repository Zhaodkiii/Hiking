import XCTest

nonisolated final class PlaceRouteMapTests: XCTestCase {
    @MainActor func testMapTracksVisiblePage() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-plaza-test", "-preview", "-empty-week", "-AppleLanguages", "(zh-Hans)"]
        app.launch()
        let map = app.buttons["destination.map"].firstMatch
        XCTAssertTrue(map.waitForExistence(timeout: 20))
        if map.frame.midY > app.frame.height * 0.65 { app.swipeUp(velocity: .slow) }
        XCTAssertGreaterThan(map.frame.width, app.frame.width - 30)
        for index in 0..<3 {
            let expected = ["环湖线、湖畔林荫道、北岸漫步线", "柳堤晨走、湖西短线、荷塘摄影线", "东岸栈道、湖心观景线、南岸慢行"][index]
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: map)], timeout: 5), .completed)
            if index < 2 {
                app.buttons["hikingDiscovery.route.\(index * 3)"].firstMatch.swipeLeft(velocity: .slow)
            }
        }
    }
}
