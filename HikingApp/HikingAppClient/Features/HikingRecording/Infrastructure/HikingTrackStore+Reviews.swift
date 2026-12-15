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
        try execute("""
            CREATE TABLE IF NOT EXISTS hike_album (
              hike TEXT PRIMARY KEY REFERENCES hike(id) ON DELETE CASCADE, payload TEXT NOT NULL)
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

    func appendUnlocatedPhoto(_ id: UUID, hike: String, capture: HikingPhotoCapture? = nil) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            var active = false
            try query("SELECT 1 FROM hike WHERE id=? AND ended IS NULL", [.text(hike)]) { _ in active = true }
            guard active else { throw HikingWaypointError.inactive }
            var album = try album(for: hike)
            album.photoIDs.append(id)
            if album.coverID == nil { album.coverID = id }
            let payload = String(decoding: try JSONEncoder().encode(album), as: UTF8.self)
            try execute("""
                INSERT INTO hike_album (hike,payload) VALUES (?,?)
                ON CONFLICT(hike) DO UPDATE SET payload=excluded.payload
                """, [.text(hike), .text(payload)])
            try registerAlbumPhotos(album.photoIDs, hike: hike)
            try recordCapture(capture, hike: hike, photoID: id.uuidString)
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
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
        try execute("BEGIN IMMEDIATE")
        do {
            try requireFinishedRecord(recordID)
            try writeReview(value, recordID: recordID, draft: draft)
            if !draft {
                try execute("DELETE FROM hike_album WHERE hike=?", [.text(recordID)])
                try removeDraftRow(recordID)
                try registerAlbumPhotos(value.photoIDs, hike: recordID)
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
        if !draft { try? prunePhotos(for: recordID) }
    }

    private func validatePhotos(_ ids: [UUID], recordID: String) throws {
        guard Set(ids).count == ids.count,
              ids.allSatisfy({ id in
                  guard let url = photoURL(id, recordID: recordID, thumbnail: false) else { return false }
                  return FileManager.default.fileExists(atPath: url.path)
              }) else { throw HikingReviewError.invalidPhotos }
    }

    func writeReview(_ value: HikingReview, recordID: String, draft: Bool) throws {
        var review = value
        review.coverID = value.effectiveCoverID
        try validatePhotos(review.photoIDs, recordID: recordID)
        let payload = String(decoding: try JSONEncoder().encode(review), as: UTF8.self)
        try execute("""
                INSERT INTO hike_review (hike,draft,payload,updated) VALUES (?,?,?,?)
                ON CONFLICT(hike,draft) DO UPDATE SET payload=excluded.payload,updated=excluded.updated
                """, [.text(recordID), .number(draft ? 1 : 0), .text(payload), .number(Date().timeIntervalSince1970)])
    }

    func album(for recordID: String) throws -> HikingAlbum {
        if let review = try review(for: recordID, draft: false) { return HikingAlbum(review) }
        var payload: Data?
        try query("SELECT payload FROM hike_album WHERE hike=?", [.text(recordID)]) {
            payload = Data(Self.text($0, 0).utf8)
        }
        guard let payload else { return HikingAlbum(HikingReview()) }
        return try JSONDecoder().decode(HikingAlbum.self, from: payload)
    }

    func saveAlbum(_ value: HikingReview, recordID: String) throws {
        let updated = HikingAlbum(value)
        try execute("BEGIN IMMEDIATE")
        do {
            try requireFinishedRecord(recordID)
            let original = try album(for: recordID)
            if let published = try review(for: recordID, draft: false) {
                try writeReview(updated.applying(to: published), recordID: recordID, draft: false)
            } else {
                try validatePhotos(updated.photoIDs, recordID: recordID)
                let payload = String(decoding: try JSONEncoder().encode(updated), as: UTF8.self)
                try execute("""
                    INSERT INTO hike_album (hike,payload) VALUES (?,?)
                    ON CONFLICT(hike) DO UPDATE SET payload=excluded.payload
                    """, [.text(recordID), .text(payload)])
            }
            try registerAlbumPhotos(updated.photoIDs, hike: recordID)
            if var draft = try review(for: recordID, draft: true) {
                let removed = Set(original.photoIDs).subtracting(updated.photoIDs)
                draft.photoIDs.removeAll { removed.contains($0) }
                let added = updated.photoIDs.filter { !original.photoIDs.contains($0) && !draft.photoIDs.contains($0) }
                draft.photoIDs.append(contentsOf: added)
                if original.coverID != updated.coverID || draft.coverID == original.coverID {
                    draft.coverID = updated.coverID
                }
                try writeReview(draft, recordID: recordID, draft: true)
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
        try? prunePhotos(for: recordID)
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
        let committed = try album(for: recordID).photoIDs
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
