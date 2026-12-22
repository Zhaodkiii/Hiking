import UIKit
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

extension LiveCommentFeedTests {
    @MainActor func testPhotoSelectionKeepsFirstTapAndRejectsChangedScope() {
        let epoch = UUID()
        let photo = ChatAttachment(id: "a1", source: "camera", width: 480, height: 720)
        var row = message(3)
        row.media = photo
        row.kind = "image"
        let snapshot = ChatPreviewSelection(attachment: photo, message: row, room: "a",
            visibility: 4, archive: 0, generation: epoch, thumbnail: UIImage())
        func valid(_ rows: [ChatMessage], room: String = "a", revision: Int = 4, generation: UUID? = nil) -> Bool {
            snapshot.isValid(roomID: room, revision: revision, epoch: generation ?? epoch,
                             archiveRevision: 0, messages: rows)
        }
        XCTAssertTrue(valid([row]))
        XCTAssertFalse(valid([]))
        XCTAssertFalse(valid([row], room: "b"))
        XCTAssertFalse(valid([row], revision: 5))
        XCTAssertFalse(valid([row], generation: UUID()))
        row.kind = "withdrawn"
        XCTAssertFalse(valid([row]))
        row.kind = "revoked"
        XCTAssertFalse(valid([row]))
        row.kind = "image"
        row.media?.id = "a2"
        XCTAssertFalse(valid([row]))
        let archived = ChatPreviewSelection(attachment: photo, message: nil, room: "a",
            visibility: 4, archive: 9, generation: epoch, thumbnail: UIImage())
        XCTAssertTrue(archived.isValid(roomID: "a", revision: 4, epoch: epoch, archiveRevision: 9, messages: []))
        XCTAssertFalse(archived.isValid(roomID: "a", revision: 4, epoch: epoch, archiveRevision: 10, messages: []))
    }

    @MainActor func testPreviewScrollRestorationOnlyCorrectsDrift() throws {
        let frame = CGRect(x: 0, y: -21, width: 130, height: 170)
        let anchor = try XCTUnwrap(ChatPreviewAnchor(key: "msg", frame: frame, followsTail: false))
        XCTAssertFalse(anchor.needsRestore(current: frame.offsetBy(dx: 0, dy: 1)))
        XCTAssertTrue(anchor.needsRestore(current: frame.offsetBy(dx: 0, dy: 130)))
        XCTAssertTrue(anchor.needsRestore(current: nil))
        XCTAssertEqual(anchor.offset, -21)
        XCTAssertNil(ChatPreviewAnchor(key: "unknown", frame: nil, followsTail: true))
    }
}

extension LiveCommentFeedTests {
    @MainActor func testScrollAwayWithoutDragDiffersFromKeyboardAndMessageGrowth() {
        typealias Sample = ChatTailPosition.Sample
        let bottom = Sample(content: 2000, viewport: 600, offset: 1400)
        XCTAssertTrue(Sample(content: 2000, viewport: 600, offset: 200).movedIntoHistory(from: bottom))
        XCTAssertFalse(Sample(content: 2000, viewport: 300, offset: 1400).movedIntoHistory(from: bottom))
        XCTAssertFalse(Sample(content: 2200, viewport: 600, offset: 1400).movedIntoHistory(from: bottom))
        XCTAssertFalse(Sample(content: 2000, viewport: 600, offset: 200).movedIntoHistory(from: nil))
    }
}
