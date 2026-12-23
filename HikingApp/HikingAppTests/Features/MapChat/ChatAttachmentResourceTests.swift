import XCTest
@testable import HikingApp

nonisolated final class ChatAttachmentResourceTests: XCTestCase {
    @MainActor func testRepeatedOpenSharesOneRequestAndIsolatesSession() async throws {
        let catalog = ChatAttachmentCatalog()
        let key = AttachmentRead(epoch: UUID(), room: "team", visibility: 1, source: .plans, query: "", cursor: nil)
        var count = 0
        let loader: @MainActor () async throws -> AttachmentPage = {
            count += 1
            try await Task.sleep(for: .milliseconds(30))
            return .init(items: [], next: "cursor")
        }
        let first = Task { try await catalog.read(key, refresh: false, fetch: loader) }
        let second = Task { try await catalog.read(key, refresh: false, fetch: loader) }
        _ = try await (first.value, second.value)
        _ = try await catalog.read(key, refresh: false, fetch: loader)
        XCTAssertEqual(count, 1)
        let other = AttachmentRead(epoch: UUID(), room: "team", visibility: 1, source: .plans, query: "", cursor: nil)
        XCTAssertNil(catalog.snapshot(other))
        _ = try await catalog.read(other, refresh: false, fetch: loader)
        _ = try await catalog.read(other, refresh: true, fetch: loader)
        XCTAssertEqual(count, 3)
    }

    @MainActor func testFailedReadCanRetryAndPrivateSavedBodyIsNeverCached() async throws {
        let catalog = ChatAttachmentCatalog()
        let key = AttachmentRead(epoch: UUID(), room: "r", visibility: 1, source: .saved, query: "", cursor: nil)
        do {
            _ = try await catalog.read(key, refresh: false) { throw URLError(.notConnectedToInternet) }
            XCTFail("Expected read failure")
        } catch { XCTAssertFalse(ChatAttachmentError.message(error).contains("-1009")) }
        let retry = try await catalog.read(key, refresh: false) { AttachmentPage(items: [], next: "next") }
        XCTAssertEqual(retry.next, "next")
        XCTAssertNil(catalog.snapshot(key))
    }

    func testTopicAndDestinationAreDistinctAndPagingDeduplicates() {
        XCTAssertEqual(AttachmentSource.choices("提到地点", hasRecent: false), [.places, .destinations])
        let row = AttachmentSummary(id: "1", title: "登山口", subtitle: "地点群", icon: "at", topicID: "1")
        let first = AttachmentPage(items: [row], next: "repeated")
        let merged = first.merging(first)
        XCTAssertEqual(merged.items.count, 1)
        XCTAssertTrue(row.matches("山口"))
        XCTAssertNil(merged.next)
        XCTAssertNil(row.resource)
    }

    func testRouteThumbnailPreservesAspectAndSegmentBreaks() {
        let lines = AttachmentSummary.normalize([[CGPoint(x: 1, y: 1), CGPoint(x: 3, y: 2)],
                                                  [CGPoint(x: 4, y: 2), CGPoint(x: 5, y: 3)]])
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines.first?.first, CGPoint(x: 0, y: 0.25))
        XCTAssertEqual(lines.last?.last, CGPoint(x: 1, y: 0.75))
        XCTAssertTrue(AttachmentSummary.normalize([[.zero, .zero]]).isEmpty)
    }
}
