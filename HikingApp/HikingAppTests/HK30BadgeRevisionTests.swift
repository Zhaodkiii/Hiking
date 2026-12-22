import XCTest
@testable import HikingApp

nonisolated final class HK30BadgeRevisionTests: XCTestCase {
    func testColdCacheCannotReplaceSystemBadgeOrClearChatCards() {
        XCTAssertFalse(NoticeSession.canApplyBadge(confirmed: false, revision: 7, delivered: nil))
        XCTAssertFalse(NoticeSession.canApplyBadge(confirmed: false, revision: 7, delivered: 7))
        XCTAssertFalse(NoticeSession.canApplyBadge(confirmed: true, revision: 7, delivered: 9))
        XCTAssertTrue(NoticeSession.canApplyBadge(confirmed: true, revision: 9, delivered: 9))
        XCTAssertTrue(NoticeSession.canApplyBadge(confirmed: true, revision: 10, delivered: 9))
    }
}
