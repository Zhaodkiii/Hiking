import Foundation
import XCTest
@testable import HikingApp

nonisolated final class HikingActivityOutboxOwnershipTests: XCTestCase {
    @MainActor
    func testRecordingKeepsTheAccountThatStartedIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HikingTrackStore(directory: root)
        try store.activateSyncOwner(10, includeExisting: false)
        var activity = HikingTrackHeader(activity: "徒步")
        try store.save(activity)
        let started = try XCTUnwrap(store.syncActivityState(recordID: activity.id))
        XCTAssertEqual(started.ownerID, 10)
        XCTAssertFalse(started.isPending)

        try store.deactivateSyncOwner(10)
        try store.activateSyncOwner(20, includeExisting: false)
        activity.endedAt = activity.startedAt.addingTimeInterval(60)
        try store.save(activity)
        let ended = try XCTUnwrap(store.syncActivityState(recordID: activity.id))
        XCTAssertEqual(ended.ownerID, 10)
        XCTAssertTrue(ended.isPending)
        XCTAssertEqual(try store.pendingActivitySync(ownerID: 20, dueOnly: false).count, 0)
        XCTAssertEqual(try store.pendingActivitySync(ownerID: 10, dueOnly: false).map(\.recordID), [activity.id])
    }

    @MainActor
    func testUnclaimedRecordingNeedsExplicitConsentAndLocalOnlyDeleteDoesNotQueueTombstone() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HikingTrackStore(directory: root)
        var activity = HikingTrackHeader(activity: "徒步")
        try store.save(activity)
        try store.activateSyncOwner(10, includeExisting: false)
        activity.endedAt = activity.startedAt.addingTimeInterval(30)
        try store.save(activity)
        XCTAssertNil(try store.syncActivityState(recordID: activity.id))

        try store.claimActivityForSync(activity.id, ownerID: 10)
        XCTAssertTrue(try XCTUnwrap(store.syncActivityState(recordID: activity.id)).isPending)
        try store.deactivateSyncOwner(10)
        try store.delete(activity.id)
        let deletedLocally = try XCTUnwrap(store.syncActivityState(recordID: activity.id))
        XCTAssertFalse(deletedLocally.deleted)
        XCTAssertFalse(deletedLocally.isPending)
    }
}
