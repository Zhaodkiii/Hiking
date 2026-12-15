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
        state: HikingActivitySyncState, activityID: UUID, directory: URL, track: URL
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
        let waypoints: [ActivityFrozenUpload.Waypoint] = try markers.enumerated().map { index, marker in
            guard let markerID = UUID(uuidString: marker.id) else { throw HikingOSSFileError.unavailable }
            let objectRevision = state.objectRevisions[HikingActivitySyncUploader.objectKey("waypoint", markerID), default: 0]
            let body = HikingActivityWaypointUpload(
                snapshot_id: snapshotID, object_revision: objectRevision, category: marker.symbol,
                geometry_kind: "point", name: marker.title, description: marker.note,
                lon: marker.coordinate.longitude, lat: marker.coordinate.latitude,
                location_source: "legacy_unknown", observed_at: timestamp.string(from: marker.createdAt), sequence: index
            )
            return ActivityFrozenUpload.Waypoint(id: markerID, key: UUID(), body: body)
        }
        let markerIDs = Set(waypoints.map(\.id))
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
        for (marker, frozen) in zip(markers, waypoints) where marker.photoURL != nil && !photoMarkers.contains(frozen.id) {
            attachments.append(frozenAttachment(frozen.id, role: "waypoint_photo", waypoint: frozen.id, order: 0, state: state))
        }
        let ready = try photoTransfers(owner: state.ownerID, activity: id).reduce(into: [UUID: UUID]()) {
            if let fileID = $1.remoteID { $0[$1.id] = fileID }
        }
        for index in attachments.indices {
            if let fileID = ready[attachments[index].id] { attachments[index].existingFileID = fileID }
        }
        let uploadIDs = Set(attachments.filter { $0.existingFileID == nil }.map(\.id))
        let sources = try backupSources(
            recordID: id, trackURL: track, includeTrack: state.trackFileID == nil && record.pointCount > 0, excluding: Set(ready.keys)
        ).filter { $0.purpose == "activity_track" || uploadIDs.contains($0.fileID) }.map { source in
            let destination = directory.appendingPathComponent(source.fileID.uuidString)
            try FileManager.default.copyItem(at: source.url, to: destination)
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
            waypoint_ids: waypoints.map(\.id), attachment_ids: attachments.map(\.id) + retainedMarkerPhotos.map(\.id),
            review: rating
        )
        return ActivityFrozenUpload(
            activityID: activityID, localRevision: state.localRevision, baseRevision: state.serverRevision,
            commitKey: UUID(), existingTrackFile: state.trackFileID, shell: shell, body: revision,
            sources: sources,
            waypoints: waypoints.filter {
                !retainedWaypoints.contains($0.id) || $0.body.object_revision == 0
            },
            attachments: attachments
        )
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
            id: id, key: UUID(),
            objectRevision: state.objectRevisions[HikingActivitySyncUploader.objectKey("attachment", id), default: 0],
            role: role, waypointID: waypoint, sortOrder: order,
            existingFileID: existing?.fileID, capturedAt: existing?.capturedAt
        )
    }
}
