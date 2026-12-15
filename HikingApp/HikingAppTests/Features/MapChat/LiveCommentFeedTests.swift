import Foundation
import XCTest
@testable import HikingApp

nonisolated final class LiveCommentFeedTests: XCTestCase {
    private func message(_ n: Int, room: String = "a", client: String? = nil) -> ChatMessage {
        ChatMessage(id: String(n), roomId: room, version: 1, publishSeq: String(n), mine: client != nil,
                    clientMessageId: client, kind: "text", schemaVersion: 1, body: "第\(n)条",
                    submittedAt: "", publishedAt: "", expiresAt: "")
    }

    func testWindowDeduplicatesOrdersAndIsolatesRooms() {
        var feed = LiveCommentFeed()
        let batch = (1...100).reversed().map { message($0) }
        feed.refresh(batch + [message(100), message(101, room: "b")], room: "a")
        XCTAssertEqual(feed.rows.map(\.liveSequence), (51...100).map(Int64.init))
        XCTAssertEqual(feed.newCount, 0)
    }

    func testReviewExcludesHistoryAndRevokedMessages() {
        var feed = LiveCommentFeed()
        let rows = (51...100).map { message($0) }
        feed.refresh(rows, room: "a")
        feed.pause()
        let batch = (1...105).map { message($0) }
        feed.refresh(batch, room: "a")
        feed.refresh(batch, room: "a")
        XCTAssertEqual(feed.rows, rows)
        XCTAssertEqual(feed.newCount, 5)
        var withdrawn = message(104)
        withdrawn.kind = "withdrawn"
        let updated = batch.filter { $0.id != "52" } + [withdrawn]
        feed.refresh(updated, room: "a")
        XCTAssertEqual(feed.newCount, 4)
        XCTAssertFalse(feed.rows.contains { $0.id == "52" })
        feed.latest()
        feed.refresh(updated, room: "a")
        XCTAssertEqual(feed.rows.last?.id, "105")
        XCTAssertEqual(feed.newCount, 0)
    }

    func testSendingResumesButApprovalDoesNotInterruptReview() {
        var feed = LiveCommentFeed()
        let initial = [message(1), message(2)]
        let local = message(0, client: "mine")
        feed.refresh(initial, room: "a")
        feed.pause()
        feed.refresh(initial + [local], room: "a")
        XCTAssertFalse(feed.reviewing)
        feed.pause()
        let approved = message(3, client: "mine")
        feed.refresh(initial + [local, approved, message(4)], room: "a")
        XCTAssertTrue(feed.reviewing)
        XCTAssertEqual(feed.rows.last, approved)
        XCTAssertEqual(feed.newCount, 1)
        feed.refresh(initial + [approved, local, message(4)], room: "a")
        XCTAssertEqual(feed.rows.last, approved)
    }

    func testBurstKeepsReviewCountWhenRuntimeWindowRolls() {
        var feed = LiveCommentFeed()
        feed.refresh((1...100).map { message($0) }, room: "a")
        feed.pause()
        feed.refresh((101...200).map { message($0) }, room: "a")
        XCTAssertEqual(feed.newCount, 100)
        XCTAssertEqual(feed.rows.first?.id, "101")
        feed.latest()
        feed.refresh((101...200).map { message($0) }, room: "a")
        XCTAssertEqual(feed.rows.last?.id, "200")
        XCTAssertEqual(feed.newCount, 0)
    }

    func testPrivateImageHost() throws {
        XCTAssertTrue(ChatPublishedImage.permits(try XCTUnwrap(URL(string: "https://bucket.oss-cn-shanghai.aliyuncs.com/preview"))))
        for base in ["http://bucket.oss-cn-shanghai.aliyuncs.com",
                     "https://bucket.oss-cn-shanghai.aliyuncs.com.evil.invalid",
                     "https://bucket.oss-cn-shanghai.aliyuncs.com:8443",
                     "https://bad@bucket.oss-cn-shanghai.aliyuncs.com",
                     "https://unrelated.aliyuncs.com"] {
            XCTAssertFalse(ChatPublishedImage.permits(try XCTUnwrap(URL(string: base))))
        }
    }
}
