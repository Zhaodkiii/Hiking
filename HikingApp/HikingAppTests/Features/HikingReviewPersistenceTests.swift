import CoreLocation
import XCTest
@testable import HikingApp

nonisolated final class HikingReviewPersistenceTests: XCTestCase {
    nonisolated private final class LocationSource: CLLocationManager {
        override var authorizationStatus: CLAuthorizationStatus { .authorizedWhenInUse }
        override func startUpdatingLocation() {}
        override func stopUpdatingLocation() {}
    }

    @MainActor func testDraftAndPublishedAttachmentsSurviveReopeningAndDeletion() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = HikingRecordingSession(locationManager: LocationSource(), storeDirectory: root)
        session.start()
        session.pause()
        let hike = try XCTUnwrap(session.finish())
        XCTAssertNil(try session.review(for: hike))
        XCTAssertNil(session.finish())
        let image = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEklEQVR4nGPkMaphYGBgYgADAAhyAL5mbnBMAAAAAElFTkSuQmCC"))
        let first = try await session.importPhoto(image, for: hike)
        let original = try XCTUnwrap(session.photoURL(first, for: hike))
        let thumbnail = try XCTUnwrap(session.photoURL(first, for: hike, thumbnail: true))
        XCTAssertEqual(try Data(contentsOf: original), image)
        XCTAssertTrue(FileManager.default.fileExists(atPath: thumbnail.path))
        var review = HikingReview()
        review.notes = "路面湿滑"
        review.photoIDs = [first]
        try session.saveReview(review, for: hike, draft: true)
        XCTAssertThrowsError(try session.saveReview(review, for: hike))
        let reopened = HikingRecordingSession(locationManager: LocationSource(), storeDirectory: root)
        let saved = try XCTUnwrap(reopened.records.first)
        XCTAssertNil(try reopened.review(for: saved))
        review = try XCTUnwrap(reopened.review(for: saved, draft: true))
        XCTAssertEqual(review.notes, "路面湿滑")
        review.rating = 4
        try reopened.saveReview(review, for: saved)
        XCTAssertNil(try reopened.review(for: saved, draft: true))
        let second = try await reopened.importPhoto(image, for: saved)
        let secondURL = try XCTUnwrap(reopened.photoURL(second, for: saved))
        review.photoIDs = [second]
        try reopened.saveReview(review, for: saved, draft: true)
        try reopened.discardDraft(for: saved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondURL.path))
        XCTAssertEqual(try reopened.review(for: saved)?.effectiveCoverID, first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
        XCTAssertTrue(reopened.delete(saved))
        XCTAssertNil(try reopened.review(for: saved))
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
        XCTAssertThrowsError(try reopened.saveReview(HikingReview(rating: 5), for: saved))
    }
    @MainActor func testAlbumSurvivesWithoutRatingAndPreservesIndependentReviewDraft() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = HikingRecordingSession(locationManager: LocationSource(), storeDirectory: root)
        session.start()
        session.pause()
        let record = try XCTUnwrap(session.finish())
        let image = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEklEQVR4nGPkMaphYGBgYgADAAhyAL5mbnBMAAAAAElFTkSuQmCC"))
        let first = try await session.importPhoto(image, for: record)
        try session.saveAlbum(HikingReview(photoIDs: [first]), for: record)
        let next = HikingRecordingSession(locationManager: LocationSource(), storeDirectory: root)
        XCTAssertNil(try next.review(for: record))
        var draft = try next.album(for: record).applying(to: HikingReview(rating: 3, notes: "未发表"))
        XCTAssertEqual(draft.effectiveCoverID, first)
        try next.saveReview(draft, for: record, draft: true)
        let second = try await next.importPhoto(image, for: record)
        try next.saveAlbum(HikingReview(photoIDs: [first, second], coverID: second), for: record)
        draft = try XCTUnwrap(next.review(for: record, draft: true))
        XCTAssertEqual(draft.photoIDs, [first, second])
        XCTAssertEqual(draft.notes, "未发表")
        XCTAssertNil(try next.review(for: record))
        try next.saveReview(draft, for: record)
        XCTAssertEqual(try next.review(for: record)?.rating, 3)
        try next.saveAlbum(HikingReview(photoIDs: [first]), for: record)
        XCTAssertEqual(try next.review(for: record)?.notes, "未发表")
        XCTAssertEqual(try next.album(for: record).coverID, first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(next.photoURL(second, for: record)).path))
    }
}
