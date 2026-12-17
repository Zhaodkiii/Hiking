import CoreLocation
import Foundation
import SQLite3

extension HikingTrackStore {
    // Use the same WGS84 coordinates and order as the frozen OSS export.
    func trackEndpoints(recordID: String) throws -> [[Double]] {
        var endpoints: [[Double]] = []
        for order in ["ASC", "DESC"] {
            try query("SELECT lon,lat FROM fix WHERE hike=? ORDER BY stamp \(order) LIMIT 1", [.text(recordID)]) { row in
                endpoints.append([sqlite3_column_double(row, 0), sqlite3_column_double(row, 1)])
            }
        }
        guard endpoints.count == 2 else { throw HikingOSSFileError.unavailable }
        return endpoints
    }

    func makeFrozenActivityUpload(
        state: HikingActivitySyncState, activityID: UUID, directory: URL, track: URL, preparedTrack: Bool = false
    ) throws -> ActivityFrozenUpload {
        let id = state.recordID
        guard let record = try records(matching: id).first else { throw HikingOSSFileError.unavailable }
        let snapshotID = UUID()
        let cloud = try cachedCloudSnapshot(state: state, activityID: activityID)
        let timestamp = ISO8601DateFormatter()
        timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let started = cloud?.startedAt ?? timestamp.string(from: record.startedAt)
        let ended = cloud?.endedAt ?? timestamp.string(from: record.endedAt)
        var localReference: UUID?
        try query("SELECT reference_id FROM hike WHERE id=? AND reference_id IS NOT NULL", [.text(id)]) { row in
            localReference = UUID(uuidString: Self.text(row, 0))
        }
        let published = try readPublishedReference(for: id)
        let plan = try readPlanContext(for: id)
        let shell = HikingActivityShellUpload(
            started_at: started, activity_type: record.activity, reference_activity_uuid: localReference,
            reference_version_id: cloud?.referenceVersionID ?? plan?.versionID ?? published.flatMap { UUID(uuidString: $0.versionId) },
            plan_uuid: cloud?.planUUID ?? plan?.planID
        )
        let review = try review(for: id, draft: false)
        let album = try album(for: id)
        let markers = try waypoints(for: id)
        let waypoints: [HikingActivityWaypointUpload] = try markers.enumerated().map { index, marker in
            guard let markerID = UUID(uuidString: marker.id) else { throw HikingOSSFileError.unavailable }
            let objectRevision = state.objectRevisions[HikingActivitySyncUploader.objectKey("waypoint", markerID), default: 0]
            return HikingActivityWaypointUpload(
                waypoint_id: markerID, object_revision: objectRevision, category: marker.symbol,
                geometry_kind: "point", name: marker.title, description: marker.note,
                lon: marker.coordinate.longitude, lat: marker.coordinate.latitude,
                location_source: "recorded", observed_at: timestamp.string(from: marker.createdAt), sequence: index
            )
        }
        let markerIDs = Set(waypoints.map(\.waypoint_id))
        let retainedWaypoints = Set((cloud?.waypoints ?? []).map(\.id))
        let retainedMarkerPhotos = (cloud?.attachments ?? []).filter { item in
            guard item.role == "waypoint_photo", let marker = item.waypointID else { return false }
            return markerIDs.contains(marker) &&
                state.objectRevisions[HikingActivitySyncUploader.objectKey("attachment", item.id)] != nil
        }
        let photoMarkers = Set(retainedMarkerPhotos.compactMap(\.waypointID))
        let cloudPhotos = Dictionary(uniqueKeysWithValues: (cloud?.attachments ?? []).map { ($0.id, $0) })
        var attachments = album.photoIDs.enumerated().map { index, photoID in
            frozenAttachment(photoID, role: review == nil ? "activity_photo" : "review_photo",
                             waypoint: nil, order: index, state: state, existing: cloudPhotos[photoID])
        }
        for (marker, frozen) in zip(markers, waypoints) where marker.photoURL != nil && !photoMarkers.contains(frozen.waypoint_id) {
            attachments.append(frozenAttachment(frozen.waypoint_id, role: "waypoint_photo", waypoint: frozen.waypoint_id, order: 0, state: state))
        }
        let captures = try photoCaptures(hike: id)
        for index in attachments.indices {
            guard let capture = captures[attachments[index].id] else { continue }
            attachments[index].capturedAt = timestamp.string(from: capture.capturedAt)
            attachments[index].segmentID = capture.position?.segmentID
            attachments[index].offsetMM = capture.position?.offsetMM
        }
        let transfers = Dictionary(uniqueKeysWithValues: try photoTransfers(owner: state.ownerID, activity: id).map { ($0.id, $0) })
        let ready = transfers.compactMapValues(\.remoteID)
        for index in attachments.indices {
            if let fileID = ready[attachments[index].id] { attachments[index].existingFileID = fileID }
        }
        let uploadIDs = Set(attachments.filter { $0.existingFileID == nil }.map(\.id))
        let sources: [ActivityFrozenUpload.Source] = try backupSources(
            recordID: id, trackURL: track, includeTrack: state.trackFileID == nil && record.pointCount > 0, preparedTrack: preparedTrack, excluding: Set(ready.keys).union(photoMarkers)
        ).filter { $0.purpose == "activity_track" || uploadIDs.contains($0.fileID) }.map { source in
            // Photo bytes are already in the durable per-file queue. Freeze their
            // descriptors only. The independently uploaded track owns its own file.
            if source.purpose == "activity_photo" {
                let size: Int
                let digest: String
                if let hash = transfers[source.fileID]?.sha256,
                   let count = try source.url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    size = count
                    digest = hash
                } else {
                    (size, digest) = try HikingOSSFiles.digest(source.url)
                }
                return .init(id: source.fileID, mime: source.mimeType, purpose: source.purpose, sizeBytes: size, sha256: digest)
            }
            let destination = directory.appendingPathComponent(source.fileID.uuidString)
            try FileManager.default.moveItem(at: source.url, to: destination)
            let (size, digest) = try HikingOSSFiles.digest(destination)
            return ActivityFrozenUpload.Source(
                id: source.fileID, mime: source.mimeType, purpose: source.purpose, sizeBytes: size, sha256: digest
            )
        }
        let rating = review.map {
            HikingActivityReviewUpload(
                rating: $0.rating, reasons: $0.reasons.sorted(), notes: $0.notes, difficulty: $0.difficulty,
                conditions: $0.conditions.sorted(), access: $0.access.sorted(), parking_cost: $0.parkingCost,
                parking_size: $0.parkingSize, photo_attachment_ids: $0.photoIDs, cover_attachment_id: $0.effectiveCoverID
            )
        }
        let endpoints = state.trackFileID == nil && record.pointCount > 0
            ? try trackEndpoints(recordID: id) : nil
        let assigned = try destination(for: id)
        let revision = HikingActivityRevisionUpload(
            destination_assignment: assigned?.assignment.rawValue,
            destination_id: assigned?.id.flatMap(UUID.init(uuidString:)),
            track_endpoints: endpoints,
            snapshot_id: snapshotID, base_revision: state.serverRevision, status: "finished",
            started_at: started, ended_at: ended, active_s: cloud?.activeSeconds ?? Double(record.seconds),
            elapsed_s: cloud?.elapsedSeconds ?? max(0, record.endedAt.timeIntervalSince(record.startedAt)),
            moving_s: cloud == nil ? record.movingSeconds.map(Double.init) : cloud?.movingSeconds,
            distance_m: cloud?.distance ?? record.distanceMeters,
            ascent_m: cloud == nil && record.hasElevation ? record.ascentMeters : cloud?.ascent,
            descent_m: cloud == nil && record.hasElevation ? record.descentMeters : cloud?.descent,
            stats_algorithm_version: cloud?.statsAlgorithmVersion ?? record.statsVersion, track_file_id: state.trackFileID,
            events_complete: cloud?.eventsComplete ?? false, events: cloud?.events,
            waypoint_ids: waypoints.map(\.waypoint_id), attachment_ids: attachments.map(\.id) + retainedMarkerPhotos.map(\.id),
            review: rating
        )
        return ActivityFrozenUpload(
            activityID: activityID, localRevision: state.localRevision, baseRevision: state.serverRevision,
            shell: shell, body: revision,
            sources: sources,
            waypoints: waypoints.filter {
                !retainedWaypoints.contains($0.waypoint_id) || $0.object_revision == 0
            },
            attachments: attachments
        )
    }

    /// The first image of a restored marker is only its UI cover. Keep every
    /// attachment ID and its verified file, including additional marker images.
    func restoredPublicationPhotos(state: HikingActivitySyncState) throws
        -> [(attachment: HikingCloudActivityRevision.Attachment, url: URL)] {
        guard state.serverRevision > 0 else { return [] }
        guard !state.deleted, isCloudVisible(to: state.ownerID),
              let activityID = UUID(uuidString: state.recordID),
              let current = try syncActivityState(recordID: state.recordID),
              !current.deleted, current.ownerID == state.ownerID, current.serverRevision == state.serverRevision
        else { throw HikingOSSFileError.accountChanged }
        guard let cloud = try cachedCloudSnapshot(state: state, activityID: activityID) else { return [] }
        let directory = cloudRevisionFolder(owner: state.ownerID, activity: activityID, revision: cloud.serverRevision)
            .appendingPathComponent("Verified", isDirectory: true)
        return cloud.attachments.compactMap { item in
            guard current.objectRevisions[HikingActivitySyncUploader.objectKey("attachment", item.id)] != nil
            else { return nil }
            return (item, directory.appendingPathComponent(item.fileID.uuidString))
        }
    }

    /// Match exported segment identifiers, including segments with one fix.
    func trackSegmentIDs(recordID: String) throws -> [String] {
        var ids: [String] = []
        try query("""
            SELECT f.segment,s.file_id FROM fix f
            LEFT JOIN hike_segment s ON s.hike=f.hike AND s.segment=f.segment
            WHERE f.hike=? GROUP BY f.segment ORDER BY MIN(f.stamp)
            """, [.text(recordID)]) { row in
            let id = Int(sqlite3_column_int(row, 0))
            ids.append(sqlite3_column_type(row, 1) == SQLITE_NULL ? "segment-\(id)" : Self.text(row, 1))
        }
        return ids
    }

    private func cachedCloudSnapshot(
        state: HikingActivitySyncState, activityID: UUID
    ) throws -> HikingCloudActivityRevision? {
        guard state.serverRevision > 0 else { return nil }
        let activityFolder = cloudRevisionFolder(
            owner: state.ownerID, activity: activityID, revision: Int64(state.serverRevision)
        ).deletingLastPathComponent()
        let folders = (try? FileManager.default.contentsOfDirectory(at: activityFolder, includingPropertiesForKeys: nil)) ?? []
        let version = folders.compactMap { Int($0.lastPathComponent) }
            .filter { $0 <= state.serverRevision }.max()
        if let version {
            let manifest = activityFolder.appendingPathComponent(String(version)).appendingPathComponent("manifest.json")
            let data = try Data(contentsOf: manifest)
            let cached = try JSONDecoder().decode(HikingCloudActivityRevision.self, from: data)
            guard cached.activityID == activityID, cached.serverRevision == Int64(version) else {
                throw HikingActivitySyncError.invalidReceipt
            }
            return cached
        }
        // Without the restored manifest we cannot preserve fields the local editor cannot display.
        if state.origin == "remote" { throw HikingActivitySyncError.conflict }
        return nil
    }

    private func frozenAttachment(
        _ id: UUID, role: String, waypoint: UUID?, order: Int, state: HikingActivitySyncState,
        existing: HikingCloudActivityRevision.Attachment? = nil
    ) -> ActivityFrozenUpload.Attachment {
        ActivityFrozenUpload.Attachment(
            id: id,
            objectRevision: state.objectRevisions[HikingActivitySyncUploader.objectKey("attachment", id), default: 0],
            role: role, waypointID: waypoint, sortOrder: order,
            existingFileID: existing?.fileID, capturedAt: existing?.capturedAt,
            segmentID: existing?.segmentID, offsetMM: existing?.offsetMM
        )
    }
}
