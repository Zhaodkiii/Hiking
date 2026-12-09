import Foundation
import SQLite3

extension HikingTrackStore {
    func installReviewStorage() throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS hike_review (
              hike TEXT NOT NULL REFERENCES hike(id) ON DELETE CASCADE,
              draft INTEGER NOT NULL CHECK(draft IN (0,1)),
              payload TEXT NOT NULL,
              updated REAL NOT NULL,
              PRIMARY KEY (hike, draft))
            """)
        // Reconcile a termination between a database commit and removal of obsolete files.
        let root = directory.appendingPathComponent("Photos", isDirectory: true)
        for url in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            try? prunePhotos(for: url.lastPathComponent)
        }
    }

    func photoFolder(for recordID: String) -> URL? {
        guard UUID(uuidString: recordID) != nil else { return nil }
        return directory.appendingPathComponent("Photos", isDirectory: true)
            .appendingPathComponent(recordID, isDirectory: true)
    }

    func photoURL(_ id: UUID, recordID: String, thumbnail: Bool) -> URL? {
        photoFolder(for: recordID)?.appendingPathComponent(id.uuidString, isDirectory: true)
            .appendingPathComponent(thumbnail ? "preview.jpg" : "original")
    }

    func requireFinishedRecord(_ id: String) throws {
        var exists = false
        try query("SELECT 1 FROM hike WHERE id = ? AND ended IS NOT NULL", [.text(id)]) { _ in exists = true }
        guard exists else { throw HikingReviewError.missingRecord }
    }

    func review(for recordID: String, draft: Bool) throws -> HikingReview? {
        var payload: Data?
        try query("SELECT payload FROM hike_review WHERE hike = ? AND draft = ?",
                  [.text(recordID), .number(draft ? 1 : 0)]) { statement in
            payload = Data(Self.text(statement, 0).utf8)
        }
        guard let payload else { return nil }
        return try JSONDecoder().decode(HikingReview.self, from: payload)
    }

    func saveReview(_ value: HikingReview, recordID: String, draft: Bool) throws {
        guard (draft ? 0...5 : 1...5).contains(value.rating) else { throw HikingReviewError.invalidRating }
        var review = value
        review.coverID = value.effectiveCoverID
        guard Set(review.photoIDs).count == review.photoIDs.count,
              review.photoIDs.allSatisfy({ id in
                  guard let url = photoURL(id, recordID: recordID, thumbnail: false) else { return false }
                  return FileManager.default.fileExists(atPath: url.path)
              }) else { throw HikingReviewError.invalidPhotos }
        let payload = String(decoding: try JSONEncoder().encode(review), as: UTF8.self)
        try execute("BEGIN IMMEDIATE")
        do {
            try requireFinishedRecord(recordID)
            try execute("""
                INSERT INTO hike_review (hike,draft,payload,updated) VALUES (?,?,?,?)
                ON CONFLICT(hike,draft) DO UPDATE SET payload=excluded.payload,updated=excluded.updated
                """, [.text(recordID), .number(draft ? 1 : 0), .text(payload), .number(Date().timeIntervalSince1970)])
            if !draft { try removeDraftRow(recordID) }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
        if !draft { try? prunePhotos(for: recordID) }
    }

    private func removeDraftRow(_ recordID: String) throws {
        try execute("DELETE FROM hike_review WHERE hike = ? AND draft = 1", [.text(recordID)])
    }

    func discardDraft(for recordID: String) throws {
        try removeDraftRow(recordID)
        try? prunePhotos(for: recordID)
    }

    private func prunePhotos(for recordID: String) throws {
        guard let folder = photoFolder(for: recordID), FileManager.default.fileExists(atPath: folder.path) else { return }
        let committed = try review(for: recordID, draft: false)?.photoIDs ?? []
        let draft = try review(for: recordID, draft: true)?.photoIDs ?? []
        let live = Set(committed + draft).union(pendingPhotos)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        for photo in files {
            guard let id = UUID(uuidString: photo.lastPathComponent), !live.contains(id) else { continue }
            try FileManager.default.removeItem(at: photo)
        }
        if (try FileManager.default.contentsOfDirectory(atPath: folder.path)).isEmpty {
            try FileManager.default.removeItem(at: folder)
        }
    }
}
