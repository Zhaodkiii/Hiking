import CoreLocation
import Foundation
import SQLite3
import zlib

struct HikingCloudRestoreCursor {
    var snapshotCursor: Int64?
    var pageToken: String?
    var changeCursor: Int64?
    var replayDeletions = false
}

struct HikingCloudRestoreConflict: Identifiable {
    let id: UUID
    let revision: Int64
    let deleted: Bool
}

private struct HikingLocalCloudBinding {
    let id: String
    let owner: Int64
    let localRevision: Int64
    let ackedRevision: Int64
    let serverRevision: Int64
    let deleted: Bool

    var dirty: Bool { localRevision != ackedRevision }
}

extension HikingTrackStore {
    func installCloudRestoreStorage() throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS hike_cloud_restore_cursor (
                owner_id INTEGER PRIMARY KEY, snapshot_cursor INTEGER, page_token TEXT,
                change_cursor INTEGER, replay_deletions INTEGER NOT NULL DEFAULT 0
            )
            """)
        try execute("""
            CREATE TABLE IF NOT EXISTS hike_cloud_restore_blocked (
                owner_id INTEGER NOT NULL, activity_id TEXT NOT NULL, revision INTEGER NOT NULL,
                deleted INTEGER NOT NULL, PRIMARY KEY(owner_id, activity_id)
            )
            """)
    }

    func setCloudVisibility(owner: Int64?) {
        cloudVisibilityOwner = owner
    }

    func isCloudVisible(to owner: Int64) -> Bool { cloudVisibilityOwner == owner }

    func cloudRestoreCursor(owner: Int64) throws -> HikingCloudRestoreCursor {
        var result = HikingCloudRestoreCursor()
        try query("""
            SELECT snapshot_cursor,page_token,change_cursor,replay_deletions FROM hike_cloud_restore_cursor
            WHERE owner_id=?
            """, [.text(String(owner))]) { row in
            result.snapshotCursor = sqlite3_column_type(row, 0) == SQLITE_NULL ? nil : sqlite3_column_int64(row, 0)
            result.pageToken = sqlite3_column_type(row, 1) == SQLITE_NULL ? nil : Self.text(row, 1)
            result.changeCursor = sqlite3_column_type(row, 2) == SQLITE_NULL ? nil : sqlite3_column_int64(row, 2)
            result.replayDeletions = sqlite3_column_int(row, 3) != 0
        }
        return result
    }

    func saveCloudRestoreCursor(owner: Int64, _ value: HikingCloudRestoreCursor) throws {
        try execute("""
            INSERT INTO hike_cloud_restore_cursor (owner_id,snapshot_cursor,page_token,change_cursor,replay_deletions)
            VALUES (?,?,?,?,?)
            ON CONFLICT(owner_id) DO UPDATE SET snapshot_cursor=excluded.snapshot_cursor,
                page_token=excluded.page_token,change_cursor=excluded.change_cursor,replay_deletions=excluded.replay_deletions
            """, [.text(String(owner)), value.snapshotCursor.map { .text(String($0)) } ?? .null,
                  value.pageToken.map(Value.text) ?? .null, value.changeCursor.map { .text(String($0)) } ?? .null,
                  .number(value.replayDeletions ? 1 : 0)])
    }

    func resetCloudRestoreCursor(owner: Int64) throws {
        try saveCloudRestoreCursor(owner: owner, .init(replayDeletions: true))
    }

    private func cloudBinding(_ id: UUID) throws -> HikingLocalCloudBinding? {
        var result: HikingLocalCloudBinding?
        try query("""
            SELECT hike_id,owner_id,local_revision,acked_revision,server_revision,deleted
            FROM hike_sync_activity WHERE hike_id=? COLLATE NOCASE
            """, [.text(id.uuidString)]) { row in
            result = .init(
                id: Self.text(row, 0), owner: sqlite3_column_int64(row, 1),
                localRevision: sqlite3_column_int64(row, 2), ackedRevision: sqlite3_column_int64(row, 3),
                serverRevision: sqlite3_column_int64(row, 4), deleted: sqlite3_column_int(row, 5) != 0
            )
        }
        return result
    }

    private func localRecordID(_ activity: UUID) throws -> String? {
        var id: String?
        try query("SELECT id FROM hike WHERE id=? COLLATE NOCASE", [.text(activity.uuidString)]) { id = Self.text($0, 0) }
        return id
    }

    /// Candidates are restricted to a committed revision of this account and activity.
    func restoreSources(owner: Int64, activity: UUID) throws -> (verified: URL, photos: [UUID: HikingPhotoTransfer])? {
        guard isCloudVisible(to: owner), let binding = try cloudBinding(activity), binding.owner == owner,
              !binding.deleted, !binding.dirty, binding.serverRevision > 0 else { return nil }
        let previous = cloudRevisionFolder(owner: owner, activity: activity, revision: binding.serverRevision)
        let photos = (try? photoTransfers(owner: owner, activity: binding.id)) ?? []
        return (previous.appendingPathComponent("Verified"),
                Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }))
    }

    func cloudImportDisposition(_ id: UUID, revision: Int64, owner: Int64) throws -> HikingCloudImportResult {
        let localID = try localRecordID(id)
        guard let binding = try cloudBinding(id) else { return localID == nil ? .imported : .conflict }
        guard binding.owner == owner, revision > binding.serverRevision else { return .skipped }
        let hasDraft = localID == nil ? false : try review(for: binding.id, draft: true) != nil
        if binding.dirty || hasDraft { return .conflict }
        return binding.deleted ? .skipped : .imported
    }

    func retryOwnCloudReceipt(owner: Int64, activity: UUID) throws {
        try execute("""
            UPDATE hike_sync_activity SET next_attempt=NULL
            WHERE owner_id=? AND hike_id=? COLLATE NOCASE AND local_revision>acked_revision
              AND (last_error IS NULL OR last_error NOT IN ('cloud_deleted_conflict','cloud_revision_conflict'))
            """, [.text(String(owner)), .text(activity.uuidString)])
    }

    func cloudRestoreConflicts(owner: Int64) throws -> [HikingCloudRestoreConflict] {
        var conflicts: [HikingCloudRestoreConflict] = []
        try query("""
            SELECT activity_id,revision,deleted FROM hike_cloud_restore_blocked
            WHERE owner_id=? ORDER BY revision DESC,activity_id
            """, [.text(String(owner))]) { row in
            if let id = UUID(uuidString: Self.text(row, 0)) {
                conflicts.append(.init(id: id, revision: sqlite3_column_int64(row, 1), deleted: sqlite3_column_int(row, 2) != 0))
            }
        }
        return conflicts
    }

    func blockCloudImport(_ id: UUID, revision: Int64, owner: Int64, deleted: Bool) throws {
        let error = deleted ? "cloud_deleted_conflict" : "cloud_revision_conflict"
        try execute("""
            INSERT INTO hike_cloud_restore_blocked (owner_id,activity_id,revision,deleted) VALUES (?,?,?,?)
            ON CONFLICT(owner_id,activity_id) DO UPDATE SET revision=excluded.revision,deleted=excluded.deleted
            WHERE excluded.revision>=hike_cloud_restore_blocked.revision
            """, [.text(String(owner)), .text(id.uuidString), .text(String(revision)), .number(deleted ? 1 : 0)])
        try execute("""
            UPDATE hike_sync_activity SET last_error=?,next_attempt=NULL WHERE owner_id=?
            AND hike_id=? COLLATE NOCASE AND server_revision<? AND coalesce(last_error,'') != 'cloud_deleted_conflict'
            """, [.text(error), .text(String(owner)), .text(id.uuidString), .text(String(revision))])
    }

    func cloudRevisionFolder(owner: Int64, activity: UUID, revision: Int64) -> URL {
        cloudActivityFolder(owner: owner, activity: activity).appendingPathComponent(String(revision), isDirectory: true)
    }

    func cloudActivityFolder(owner: Int64, activity: UUID) -> URL {
        directory.appendingPathComponent("CloudRestore", isDirectory: true)
            .appendingPathComponent(String(owner), isDirectory: true)
            .appendingPathComponent(activity.uuidString, isDirectory: true)
    }

    func prepareCloudPhotos(
        _ revision: HikingCloudActivityRevision, files: [UUID: URL], cache: URL
    ) async throws -> [UUID: URL] {
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try JSONEncoder().encode(revision).write(to: cache.appendingPathComponent("manifest.json"), options: .atomic)
        var result: [UUID: URL] = [:]
        for item in revision.attachments where item.role != "waypoint_photo" {
            guard let source = files[item.fileID], result[item.id] == nil else { throw HikingOSSFileError.badResponse }
            let target = cache.appendingPathComponent("Photos", isDirectory: true)
                .appendingPathComponent(item.id.uuidString, isDirectory: true)
            let original = target.appendingPathComponent("original")
            if (try? HikingOSSFiles.verify(original, size: item.size, sha256: item.sha256)) == nil ||
                !FileManager.default.fileExists(atPath: target.appendingPathComponent("preview.jpg").path) {
                let data = try Data(contentsOf: source, options: .mappedIfSafe)
                try await HikingReviewPhotos.write(data, into: target)
            }
            result[item.id] = target
        }
        return result
    }

    func applyCloudRevision(
        _ revision: HikingCloudActivityRevision, owner: Int64, files: [UUID: URL], preparedPhotos: [UUID: URL]
    ) async throws -> HikingCloudImportResult {
        guard let started = cloudDate(revision.startedAt), let ended = cloudDate(revision.endedAt),
              ended >= started, revision.activeSeconds.isFinite, revision.distance.isFinite,
              revision.activeSeconds >= 0, revision.distance >= 0 else { throw HikingOSSFileError.badResponse }
        let markerIDs = Set(revision.waypoints.map(\.id))
        let attachmentIDs = Set(revision.attachments.map(\.id))
        guard markerIDs.count == revision.waypoints.count, attachmentIDs.count == revision.attachments.count else {
            throw HikingOSSFileError.badResponse
        }
        var track: HikingRestoredTrack?
        if let trackID = revision.trackFileID {
            guard let trackURL = files[trackID] else { throw HikingOSSFileError.badResponse }
            track = try await HikingRestoredTrack.open(trackURL, activityID: revision.activityID)
        }
        try Task.checkCancellation()
        guard isCloudVisible(to: owner) else { throw HikingOSSFileError.accountChanged }
        let albumAttachments = revision.attachments.filter { $0.role != "waypoint_photo" }.sorted {
            $0.sortOrder == $1.sortOrder ? $0.id.uuidString < $1.id.uuidString : $0.sortOrder < $1.sortOrder
        }
        let markerPhotos = Dictionary(grouping: revision.attachments.filter { $0.role == "waypoint_photo" }) {
            $0.waypointID
        }.mapValues { $0.sorted { $0.sortOrder == $1.sortOrder ? $0.id.uuidString < $1.id.uuidString : $0.sortOrder < $1.sortOrder } }
        let albumIDs = albumAttachments.map(\.id)
        let localReview = try restoredReview(revision.review, album: albumIDs)
        let recordID = try localRecordID(revision.activityID) ?? revision.activityID.uuidString
        var createdFiles: [URL] = []
        try execute("BEGIN IMMEDIATE")
        do {
            let disposition = try cloudImportDisposition(revision.activityID, revision: revision.serverRevision, owner: owner)
            guard disposition == .imported else {
                if disposition == .conflict {
                    try blockCloudImport(revision.activityID, revision: revision.serverRevision, owner: owner, deleted: false)
                }
                try execute("COMMIT")
                return disposition
            }
            try setRemoteSyncWritesSuspended(true)
            guard let albumFolder = photoFolder(for: recordID) else { throw HikingOSSFileError.badResponse }
            try FileManager.default.createDirectory(at: albumFolder, withIntermediateDirectories: true)
            for item in albumAttachments {
                guard let source = preparedPhotos[item.id] else { throw HikingOSSFileError.badResponse }
                let target = albumFolder.appendingPathComponent(item.id.uuidString, isDirectory: true)
                if FileManager.default.fileExists(atPath: target.path) {
                    do {
                        try HikingOSSFiles.verify(target.appendingPathComponent("original"), size: item.size, sha256: item.sha256)
                    } catch {
                        throw HikingCloudImportConflict.changedPhoto
                    }
                    let preview = target.appendingPathComponent("preview.jpg")
                    if !FileManager.default.fileExists(atPath: preview.path) {
                        try FileManager.default.copyItem(at: source.appendingPathComponent("preview.jpg"), to: preview)
                        createdFiles.append(preview)
                    }
                } else {
                    try FileManager.default.copyItem(at: source, to: target)
                    createdFiles.append(target)
                }
            }

            let referenceID: String?
            if let reference = revision.referenceActivityUUID, reference != revision.activityID,
               let binding = try cloudBinding(reference), binding.owner == owner, !binding.deleted {
                referenceID = try localRecordID(reference)
            } else {
                referenceID = nil
            }
            try execute("""
                INSERT INTO hike (id,activity,route,started,ended,seconds,distance,ascent,descent,segment,reference_id,moving_s)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET activity=excluded.activity,route=excluded.route,started=excluded.started,
                    ended=excluded.ended,seconds=excluded.seconds,distance=excluded.distance,ascent=excluded.ascent,
                    descent=excluded.descent,segment=excluded.segment,reference_id=excluded.reference_id,moving_s=excluded.moving_s
                """, [.text(recordID), .text(revision.activityType), .number(referenceID == nil ? 0 : 1),
                      .number(started.timeIntervalSince1970), .number(ended.timeIntervalSince1970),
                      .number(revision.activeSeconds), .number(revision.distance), .number(revision.ascent ?? 0),
                      .number(revision.descent ?? 0), .number(Double(max(0, (track?.segments.count ?? 1) - 1))),
                      referenceID.map(Value.text) ?? .null, revision.movingSeconds.map(Value.number) ?? .null])
            try execute("UPDATE hike SET stats_version=? WHERE id=?", [.text(revision.statsAlgorithmVersion), .text(recordID)])
            try savePlanContext(revision.planUUID.map {
                HikingPlanRecordingContext(planID: $0, versionID: revision.referenceVersionID)
            }, activityID: recordID)
            try restoreCloudFixes(track, recordID: recordID, started: started)
            if let id = revision.destinationID, let name = revision.destinationName,
               let assignment = revision.destinationAssignment, ["manual","auto"].contains(assignment) {
                try execute("""
                    INSERT INTO hike_destination (hike,assignment,destination_id,display_name) VALUES (?,?,?,?)
                    ON CONFLICT(hike) DO UPDATE SET assignment=excluded.assignment,
                        destination_id=excluded.destination_id, display_name=excluded.display_name
                    """, [.text(recordID),.text(assignment),.text(id.uuidString.lowercased()),.text(name)])
            } else if revision.destinationAssignment == "pending" {
                try execute("DELETE FROM hike_destination WHERE hike=?", [.text(recordID)])
            } else if revision.destinationAssignment == "skipped" {
                try execute("""
                    INSERT INTO hike_destination (hike,assignment) VALUES (?,'skipped')
                    ON CONFLICT(hike) DO UPDATE SET assignment='skipped',destination_id=NULL,display_name=NULL
                    """, [.text(recordID)])
            }
            let oldMarkerFiles = try waypoints(for: recordID).flatMap(\.photoURLs)
            try execute("DELETE FROM hike_waypoint WHERE hike=?", [.text(recordID)])
            let markerFolder = directory.appendingPathComponent("WaypointPhotos", isDirectory: true)
            if !markerPhotos.isEmpty {
                try FileManager.default.createDirectory(at: markerFolder, withIntermediateDirectories: true)
            }
            var keptMarkerFiles = Set<URL>()
            for marker in revision.waypoints {
                let photos = markerPhotos[marker.id] ?? []
                for (index, photo) in photos.enumerated() {
                    if index > 0 && markerIDs.contains(photo.id) { throw HikingOSSFileError.badResponse }
                    let markedFile = markerFolder.appendingPathComponent((index == 0 ? marker.id : photo.id).uuidString)
                    guard let source = files[photo.fileID] else { throw HikingOSSFileError.badResponse }
                    if FileManager.default.fileExists(atPath: markedFile.path) {
                        do {
                            try HikingOSSFiles.verify(markedFile, size: photo.size, sha256: photo.sha256)
                        } catch {
                            throw HikingCloudImportConflict.changedPhoto
                        }
                    } else {
                        try FileManager.default.copyItem(at: source, to: markedFile)
                        createdFiles.append(markedFile)
                    }
                    keptMarkerFiles.insert(markedFile)
                }
                try execute("""
                    INSERT INTO hike_waypoint (id,hike,lat,lon,title,note,created,symbol,has_photo)
                    VALUES (?,?,?,?,?,?,?,?,?)
                    """, [.text(marker.id.uuidString), .text(recordID), .number(marker.latitude), .number(marker.longitude),
                          .text(marker.name), .text(marker.description ?? ""),
                          .number((cloudDate(marker.observedAt) ?? started).timeIntervalSince1970),
                          .text(cloudWaypointSymbol(marker.category, withPhoto: !photos.isEmpty)), .number(photos.isEmpty ? 0 : 1)])
                for (index, photo) in photos.enumerated().dropFirst() {
                    try execute("INSERT INTO hike_waypoint_extra(photo_id,marker,position) VALUES(?,?,?)",
                                [.text(photo.id.uuidString), .text(marker.id.uuidString), .number(Double(index))])
                }
            }
            if revision.review != nil {
                try writeReview(localReview, recordID: recordID, draft: false)
            } else {
                try execute("DELETE FROM hike_review WHERE hike=? AND draft=0", [.text(recordID)])
            }
            let album = HikingAlbum(localReview)
            let albumJSON = String(decoding: try JSONEncoder().encode(album), as: UTF8.self)
            try execute("""
                INSERT INTO hike_album (hike,payload) VALUES (?,?)
                ON CONFLICT(hike) DO UPDATE SET payload=excluded.payload
                """, [.text(recordID), .text(albumJSON)])
            try recordCloudBinding(revision, owner: owner, recordID: recordID)
            // Imported originals already belong to the verified remote revision.
            // An album edit must not enqueue unchanged restored photos again.
            try execute("DELETE FROM hike_photo_transfer WHERE hike=?", [.text(recordID)])
            for photo in revision.attachments {
                try execute("""
                    INSERT INTO hike_photo_transfer(hike,photo_id,waypoint,file_id,sha256)
                    VALUES(?,?,?,?,?)
                    """, [.text(recordID), .text(photo.id.uuidString), .number(photo.role == "waypoint_photo" ? 1 : 0),
                          .text(photo.fileID.uuidString), .text(photo.sha256)])
            }
            try execute("DELETE FROM hike_cloud_restore_blocked WHERE owner_id=? AND activity_id=? AND revision<=?",
                        [.text(String(owner)), .text(revision.activityID.uuidString), .text(String(revision.serverRevision))])
            try setRemoteSyncWritesSuspended(false)
            try execute("COMMIT")
            for old in oldMarkerFiles where !keptMarkerFiles.contains(old) { try? FileManager.default.removeItem(at: old) }
            removeOldCloudRevisions(owner: owner, activity: revision.activityID, keepingAtLeast: revision.serverRevision)
            return .imported
        } catch {
            try? execute("ROLLBACK")
            for new in createdFiles { try? FileManager.default.removeItem(at: new) }
            if error is HikingCloudImportConflict {
                try blockCloudImport(revision.activityID, revision: revision.serverRevision, owner: owner, deleted: false)
                return .conflict
            }
            throw error
        }
    }

    private func recordCloudBinding(
        _ revision: HikingCloudActivityRevision, owner: Int64, recordID: String
    ) throws {
        var versions: [String: Int] = [:]
        for item in revision.waypoints { versions["waypoint:\(item.id.uuidString)"] = item.objectRevision }
        for item in revision.attachments { versions["attachment:\(item.id.uuidString)"] = item.objectRevision }
        let json = String(decoding: try JSONEncoder().encode(versions), as: UTF8.self)
        try execute("""
            INSERT INTO hike_sync_activity (hike_id,owner_id,server_revision,object_revisions,origin,track_file_id)
            VALUES (?,?,?,?,'remote',?)
            ON CONFLICT(hike_id) DO UPDATE SET server_revision=excluded.server_revision,
                acked_revision=local_revision,object_revisions=excluded.object_revisions,
                deleted=0,track_file_id=excluded.track_file_id,last_error=NULL,next_attempt=NULL
            """, [.text(recordID), .text(String(owner)), .text(String(revision.serverRevision)),
                  .text(json), revision.trackFileID.map { .text($0.uuidString) } ?? .null])
    }

    func removeCloudActivity(_ id: UUID, revision: Int64, owner: Int64) throws -> HikingCloudImportResult {
        var removed = false
        try execute("BEGIN IMMEDIATE")
        do {
            let binding = try cloudBinding(id)
            if let binding, binding.owner != owner || binding.serverRevision >= revision {
                try execute("COMMIT")
                return .skipped
            }
            let local = try localRecordID(id)
            if let local {
                let draft = try review(for: local, draft: true)
                if binding == nil || binding?.dirty == true || draft != nil {
                    try blockCloudImport(id, revision: revision, owner: owner, deleted: true)
                    try execute("COMMIT")
                    return .conflict
                }
            }
            try setRemoteSyncWritesSuspended(true)
            if let local {
                try execute("DELETE FROM hike WHERE id=?", [.text(local)])
                removed = true
            }
            try execute("""
                INSERT INTO hike_sync_activity (hike_id,owner_id,server_revision,deleted,origin)
                VALUES (?,?,?,1,'remote')
                ON CONFLICT(hike_id) DO UPDATE SET server_revision=excluded.server_revision,
                    acked_revision=local_revision,deleted=1,last_error=NULL,next_attempt=NULL
                """, [.text(binding?.id ?? id.uuidString), .text(String(owner)), .text(String(revision))])
            try execute("DELETE FROM hike_cloud_restore_blocked WHERE owner_id=? AND activity_id=?",
                        [.text(String(owner)), .text(id.uuidString)])
            try setRemoteSyncWritesSuspended(false)
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
        try? runPendingCleanup()
        if !removed { try? FileManager.default.removeItem(at: cloudActivityFolder(owner: owner, activity: id)) }
        return removed ? .imported : .skipped
    }

    private func removeOldCloudRevisions(owner: Int64, activity: UUID, keepingAtLeast: Int64) {
        let parent = cloudActivityFolder(owner: owner, activity: activity)
        let folders = (try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where (Int64(folder.lastPathComponent) ?? .max) < keepingAtLeast {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func restoreCloudFixes(_ track: HikingRestoredTrack?, recordID: String, started: Date) throws {
        try execute("DELETE FROM fix WHERE hike=?", [.text(recordID)])
        try execute("DELETE FROM hike_segment WHERE hike=?", [.text(recordID)])
        try execute("DELETE FROM fix_measurement WHERE hike=?", [.text(recordID)])
        var last = -Double.infinity
        for (index, segment) in (track?.segments ?? []).enumerated() {
            try execute("INSERT INTO hike_segment(hike,segment,file_id,start_reason) VALUES(?,?,?,?)",
                        [.text(recordID), .number(Double(index)), .text(segment.id ?? "segment-\(index)"),
                         .text(segment.start_reason ?? "legacy_unknown")])
            for point in segment.points {
                let sourceTime = cloudDate(point.time)?.timeIntervalSince1970
                let raw = sourceTime ?? started.timeIntervalSince1970
                // The legacy index has a timestamp primary key. Keep all verified
                // points and file order even when measurements have equal timestamps.
                let stamp = raw > last ? raw : last.nextUp
                last = stamp
                try execute("INSERT INTO fix(hike,segment,stamp,lat,lon,altitude,hacc,vacc) VALUES (?,?,?,?,?,?,?,?)",
                            [.text(recordID), .number(Double(index)), .number(stamp), .number(point.latitude),
                             .number(point.longitude), .number(point.altitude ?? 0),
                             .number(point.horizontalAccuracy ?? -1), .number(point.verticalAccuracy ?? -1)])
                try execute("""
                    INSERT INTO fix_measurement(hike,stamp,raw_stamp,speed,speed_accuracy,course,course_accuracy)
                    VALUES(?,?,?,?,?,?,?)
                    """, [.text(recordID), .number(stamp), sourceTime.map(Value.number) ?? .null,
                          point.speed_mps.map(Value.number) ?? .null, point.speed_accuracy_mps.map(Value.number) ?? .null,
                          point.course_deg.map(Value.number) ?? .null, point.course_accuracy_deg.map(Value.number) ?? .null])
            }
        }
    }

    private func restoredReview(_ value: HikingCloudActivityRevision.Review?, album: [UUID]) throws -> HikingReview {
        guard let value else { return HikingReview(photoIDs: album) }
        let photos = Set(value.photoIDs)
        guard (1...5).contains(value.rating), photos.count == value.photoIDs.count,
              photos.isSubset(of: Set(album)), value.coverID.map(photos.contains) ?? true else {
            throw HikingOSSFileError.badResponse
        }
        return HikingReview(
            rating: value.rating, reasons: Set(value.reasons), notes: value.notes ?? "", difficulty: value.difficulty,
            conditions: Set(value.conditions), access: Set(value.access), parkingCost: value.parkingCost, parkingSize: value.parkingSize,
            photoIDs: value.photoIDs + album.filter { !photos.contains($0) }, coverID: value.coverID
        )
    }
}

private enum HikingCloudImportConflict: Error { case changedPhoto }

private func cloudWaypointSymbol(_ category: String, withPhoto: Bool) -> String {
    if withPhoto { return "camera.fill" }
    switch category {
    case "junction": return "arrow.triangle.branch"
    case "hazard", "danger": return "exclamationmark.triangle"
    case "water": return "drop.fill"
    case "camp": return "tent.fill"
    default: return "mappin"
    }
}

private func cloudDate(_ value: String?) -> Date? {
    guard let value else { return nil }
    return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
        ?? (try? Date.ISO8601FormatStyle().parse(value))
}

nonisolated struct HikingRestoredTrack: Decodable, Sendable {
    let schemaVersion: Int
    let activityID: UUID
    let coordinateSystem: String?
    let segments: [Segment]
    let markers: [LiveMarker]?
    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case activityID = "activity_id"
        case coordinateSystem = "coordinate_system"
        case segments, markers
    }

    struct Segment: Decodable, Sendable {
        let id: String?
        let start_reason: String?
        let points: [Point]
    }

    struct Point: Decodable, Sendable {
        let time: String?
        let speed_mps: Double?
        let speed_accuracy_mps: Double?
        let course_deg: Double?
        let course_accuracy_deg: Double?
        let longitude: Double
        let latitude: Double
        let altitude: Double?
        let horizontalAccuracy: Double?
        let verticalAccuracy: Double?
        enum CodingKeys: String, CodingKey {
            case time, speed_mps, speed_accuracy_mps, course_deg, course_accuracy_deg
            case longitude = "lon"
            case latitude = "lat"
            case altitude = "altitude_m"
            case horizontalAccuracy = "horizontal_accuracy_m"
            case verticalAccuracy = "vertical_accuracy_m"
        }
    }

    @concurrent static func open(_ url: URL, activityID: UUID) async throws -> Self {
        guard let file = gzopen(url.path, "rb") else { throw HikingOSSFileError.corruptFile }
        defer { gzclose(file) }
        var decoded = Data()
        let chunkSize = 128 * 1024
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        while true {
            try Task.checkCancellation()
            let count = gzread(file, &chunk, UInt32(chunkSize))
            guard count >= 0, decoded.count <= 160 * 1024 * 1024 - Int(count) else {
                throw HikingOSSFileError.corruptFile
            }
            if count == 0 { break }
            decoded.append(contentsOf: chunk.prefix(Int(count)))
        }
        let track = try JSONDecoder().decode(Self.self, from: decoded)
        guard track.schemaVersion == 1, track.activityID == activityID,
              track.coordinateSystem == nil || track.coordinateSystem == "WGS84",
              track.segments.allSatisfy({ segment in
                  segment.points.allSatisfy {
                      CLLocationCoordinate2DIsValid(.init(latitude: $0.latitude, longitude: $0.longitude))
                  }
              }) else { throw HikingOSSFileError.corruptFile }
        return track
    }
}
