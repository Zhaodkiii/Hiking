import CryptoKit
import CoreLocation
import Foundation

struct HikingLocalPublication {
    let source: UUID
    let path: PublicationPath
    let points: [HikingWaypoint]
    let photos: [HikingPublicationPhotoChoice]
    let revision: Int?
    let remoteRevision: Int

}

extension HikingLocalPublication {
    init(record: HikingSavedRecord, session: HikingRecordingSession, lines: [[CLLocationCoordinate2D]],
         state: HikingActivitySyncState?) throws {
        guard let id = UUID(uuidString: record.id), let store = session.store else { throw HikingOSSFileError.unavailable }
        source = id
        path = PublicationPath(lines, segmentIDs: try store.trackSegmentIDs(recordID: record.id))
        revision = state?.localRevision
        remoteRevision = state?.serverRevision ?? 0
        points = try store.waypoints(for: record.id)
        let cloud = try state.map { try store.restoredPublicationPhotos(state: $0) } ?? []
        let byMarker = Dictionary(grouping: cloud, by: { $0.attachment.waypointID })
        let album = Dictionary(cloud.map { ($0.attachment.id, $0.attachment) }, uniquingKeysWith: { first, _ in first })
        let captures = try store.photoCaptures(hike: record.id)
        var images: [HikingPublicationPhotoChoice] = []
        for point in points {
            guard let marker = UUID(uuidString: point.id) else { throw HikingOSSFileError.unavailable }
            if let restored = byMarker[marker] {
                for photo in restored.sorted(by: { $0.attachment.sortOrder < $1.attachment.sortOrder }) {
                    images.append(.init(id: photo.attachment.id, waypointID: marker, title: point.title, localURL: photo.url))
                }
            } else if let url = point.photoURL {
                images.append(.init(id: marker, waypointID: marker, title: point.title, localURL: url,
                                    segmentID: captures[marker]?.position?.segmentID,
                                    offsetMM: captures[marker]?.position?.offsetMM))
            }
        }
        for photo in try store.album(for: record.id).photoIDs {
            let url = session.photoURL(photo, for: record, thumbnail: true)
                ?? session.photoURL(photo, for: record)
            images.append(.init(id: photo, waypointID: nil, title: "活动照片", localURL: url,
                                segmentID: captures[photo]?.position?.segmentID ?? album[photo]?.segmentID,
                                offsetMM: captures[photo]?.position?.offsetMM ?? album[photo]?.offsetMM))
        }
        photos = Self.uniquePhotos(images)
    }

    // A reference from the album must never resurrect an attachment of a hidden marker.
    static func uniquePhotos(_ items: [HikingPublicationPhotoChoice]) -> [HikingPublicationPhotoChoice] {
        let attached = Set(items.filter { $0.waypointID != nil }.map(\.id))
        var seen = Set<UUID>()
        return items.filter { ($0.waypointID != nil || !attached.contains($0.id)) && seen.insert($0.id).inserted }
    }

    /// Hash the full recorded path, not the downsampled map overlay. This catches
    /// a second device replacing the track while a local publication waits.
    static func digest(_ lines: [[CLLocationCoordinate2D]]) -> String {
        var bytes = Data()
        for line in lines {
            withUnsafeBytes(of: Int64(line.count).bigEndian) { bytes.append(contentsOf: $0) }
            for p in line {
                withUnsafeBytes(of: p.latitude.bitPattern.bigEndian) { bytes.append(contentsOf: $0) }
                withUnsafeBytes(of: p.longitude.bitPattern.bigEndian) { bytes.append(contentsOf: $0) }
            }
        }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    func unlocatedPhotos(for input: HikingRoutePublicationInput,
                         activity: HikingCloudActivityRevision? = nil) -> [HikingPublicationPhotoChoice] {
        guard (input.trimStartM ?? 0) > 0 || (input.trimEndM ?? 0) > 0 else { return [] }
        if let activity {
            let urls = Dictionary(photos.map { ($0.id, $0.localURL) }, uniquingKeysWith: { first, _ in first })
            return activity.attachments.compactMap { item in
                guard item.waypointID == nil, item.segmentID == nil || item.offsetMM == nil else { return nil }
                return .init(id: item.id, waypointID: nil, title: "无定位照片", localURL: urls[item.id] ?? nil)
            }
        }
        return photos.filter { $0.waypointID == nil && ($0.segmentID == nil || $0.offsetMM == nil) }
    }

    func preview(_ input: HikingRoutePublicationInput) throws -> HikingRoutePublicationPreview {
        // Offline previews can freeze the content before a destination is known.
        let dest = input.destinationId.flatMap(UUID.init(uuidString:))
        guard input.destinationId == nil || dest != nil else { throw DestinationAPIError.response }
        let start = input.trimStartM ?? 0
        let end = input.trimEndM ?? 0
        guard points.count <= 1_000, photos.count <= 1_000 else {
            throw DestinationAPIError.http(422, "ACTIVITY_CONTENT_LIMIT")
        }
        let kept = path.cropped(start: start, end: end)
        guard !kept.isEmpty else { throw DestinationAPIError.http(422, "TRIM_REMOVES_ROUTE") }
        let visible = PublicationPath(kept)
        let markers: [HikingRoutePublicationPreview.Waypoint] = points.compactMap { marker in
            guard let id = UUID(uuidString: marker.id) else { return nil }
            let meters = visible.distance(to: marker.coordinate)
            guard meters <= 150, start + end == 0 || meters <= path.distance(to: marker.coordinate) + 0.5 else {
                return nil
            }
            return .init(id: id, name: marker.title.trimmingCharacters(in: .whitespacesAndNewlines), lon: marker.coordinate.longitude, lat: marker.coordinate.latitude,
                         category: marker.symbol, description: marker.note.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if start + end == 0, points.count != markers.count {
            throw DestinationAPIError.http(422, "INVALID_ROUTE_WAYPOINT")
        }
        let ids = Set(markers.map(\.id))
        let unknown = unlocatedPhotos(for: input).map { $0.id.uuidString.lowercased() }.sorted()
        let confirmed = input.confirmedUnlocatedPhotoIds ?? []
        guard confirmed.sorted() == unknown else {
            throw DestinationAPIError.http(422, confirmed.isEmpty ? "ROUTE_PHOTO_POSITION_REQUIRED" : "ROUTE_PHOTO_CONFIRMATION_MISMATCH")
        }
        let images = try photos.compactMap { item -> HikingRoutePublicationPreview.Photo? in
            if let point = item.waypointID {
                guard ids.contains(point) else { return nil }
            } else if start + end > 0, item.segmentID != nil && item.offsetMM != nil {
                guard let segment = item.segmentID, let offset = item.offsetMM,
                      let included = path.includes(segment: segment, offsetMM: offset, start: start, end: end) else {
                    throw DestinationAPIError.http(422, "ROUTE_PHOTO_POSITION_REQUIRED")
                }
                guard included else { return nil }
            }
            return .init(id: item.id, waypointId: item.waypointID)
        }
        let omitted = points.count - markers.count
        var warnings = omitted == 0 && images.count == photos.count ? [] : ["已隐藏轨迹范围外的 \(omitted) 个标记点和 \(photos.count - images.count) 张照片。"]
        if !unknown.isEmpty { warnings.append("已确认随线路公开 \(unknown.count) 张无定位照片。") }
        return .init(previewId: UUID(), expiresAt: "", geometry: .preview(kept),
                     distanceM: path.length - Double(start + end), waypoints: markers,
                     photos: images, title: input.title, destinationId: dest, warnings: warnings,
                     destinationName: input.destinationName, sourceActivityId: source, sourceRevision: nil)
    }
}
