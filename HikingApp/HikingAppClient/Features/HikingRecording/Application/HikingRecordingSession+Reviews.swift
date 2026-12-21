import Combine
import Foundation

extension HikingRecordingSession {
    private func reviewStore(_ record: HikingSavedRecord) throws -> HikingTrackStore {
        guard let store else { throw HikingReviewError.unavailable }
        try store.requireVisibleRecord(record.id)
        return store
    }

    func review(for record: HikingSavedRecord, draft: Bool = false) throws -> HikingReview? {
        try reviewStore(record).review(for: record.id, draft: draft)
    }

    func album(for record: HikingSavedRecord) throws -> HikingAlbum {
        try reviewStore(record).album(for: record.id)
    }

    func saveAlbum(_ value: HikingReview, for record: HikingSavedRecord) throws {
        try reviewStore(record).saveAlbum(value, recordID: record.id)
        objectWillChange.send()
        activitySyncDidChange?()
    }

    func saveReview(_ review: HikingReview, for record: HikingSavedRecord, draft: Bool = false) throws {
        try reviewStore(record).saveReview(review, recordID: record.id, draft: draft)
        objectWillChange.send()
        if !draft { activitySyncDidChange?() }
    }

    func discardDraft(for record: HikingSavedRecord) throws {
        try reviewStore(record).discardDraft(for: record.id)
        objectWillChange.send()
    }

    func importPhoto(_ data: Data, for record: HikingSavedRecord) async throws -> UUID {
        let store = try reviewStore(record)
        try store.requireFinishedRecord(record.id)
        let id = UUID()
        guard let parent = store.photoFolder(for: record.id) else { throw HikingReviewError.missingRecord }
        let folder = parent.appendingPathComponent(id.uuidString, isDirectory: true)
        store.pendingPhotos.insert(id)
        defer { store.pendingPhotos.remove(id) }
        do {
            try await HikingReviewPhotos.write(data, into: folder)
            try Task.checkCancellation()
            // The activity may have been deleted while Image I/O was running.
            try store.requireVisibleRecord(record.id)
            try store.requireFinishedRecord(record.id)
            return id
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    func photoURL(_ id: UUID, for record: HikingSavedRecord, thumbnail: Bool = false) -> URL? {
        (try? reviewStore(record))?.photoURL(id, recordID: record.id, thumbnail: thumbnail)
    }
}
