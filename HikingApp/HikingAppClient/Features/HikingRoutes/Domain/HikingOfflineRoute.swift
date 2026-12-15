import CoreLocation
import Foundation

struct HikingRouteFavorite: Decodable, Identifiable {
    var id: String { routeId }
    let routeId: String
    let route: HikingPublishedRoute?
    let available: Bool
}

struct HikingOfflineRouteKey: Hashable, Codable {
    let routeID: UUID
    let versionID: UUID
    let versionNo: Int

    init?(route: HikingPublishedRoute) {
        guard let routeID = UUID(uuidString: route.id), let versionID = UUID(uuidString: route.versionId),
              route.versionNo > 0 else { return nil }
        self.routeID = routeID
        self.versionID = versionID
        versionNo = route.versionNo
    }
}

struct HikingOfflineManifestLink: Decodable {
    let manifestFileId: UUID
    let url: URL
    let expiresAt: String
    let size: Int
    let sha256: String
    let versionId: UUID
}

struct HikingOfflineFileLink: Decodable {
    let fileId: UUID
    let url: URL
    let expiresAt: String
    let size: Int
    let sha256: String
}

struct HikingOfflineManifest: Codable {
    let schemaVersion: Int
    let routeId: UUID
    let versionId: UUID
    let versionNo: Int
    let bbox: [Double]
    let totalBytes: Int
    let route: HikingPublishedRoute
    let files: [File]

    struct File: Codable, Identifiable {
        var id: UUID { fileId }
        let fileId: UUID
        let role: String
        let path: String
        let size: Int
        let sha256: String
        let required: Bool

        var isValid: Bool {
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            return size > 0 && size <= 64 * 1024 * 1024 && HikingOfflineManifest.isDigest(sha256)
                && !parts.isEmpty && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
                && !path.contains("\\") && !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        }
    }

    var requiredFiles: [File] { files.filter(\.required) }

    func validate(for key: HikingOfflineRouteKey) throws {
        guard schemaVersion == 1, routeId == key.routeID, versionId == key.versionID, versionNo == key.versionNo,
              HikingOfflineRouteKey(route: route) == key, bbox.count == 4,
              HikingGeometry.coordinate(Array(bbox.prefix(2))) != nil,
              HikingGeometry.coordinate(Array(bbox.suffix(2))) != nil,
              bbox[1] <= bbox[3],
              (2...2002).contains(files.count), files.allSatisfy(\.isValid),
              Set(files.map(\.id)).count == files.count, Set(files.map(\.path)).count == files.count,
              (0...8 * 1024 * 1024 * 1024).contains(totalBytes),
              files.reduce(0, { $0 + $1.size }) == totalBytes,
              let track = files.first(where: { $0.role == "track" }),
              track.required, track.size <= 2_000_000,
              let waypoints = files.first(where: { $0.role == "waypoints" }),
              waypoints.required, waypoints.size <= 24 * 1024 * 1024,
              files.filter({ $0.role == "track" || $0.role == "waypoints" }).count == 2 else {
            throw HikingOfflineRouteError.manifest
        }
    }

    static func isDigest(_ digest: String) -> Bool {
        digest.utf8.count == 64 && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

struct HikingOfflineWaypoints: Decodable {
    let routeId: UUID
    let versionNo: Int
    let waypoints: [Waypoint]
    let photos: [Waypoint.Photo]?

    struct Waypoint: Codable, Identifiable {
        let id: UUID
        let name: String
        let lon: Double
        let lat: Double
        let category: String
        let description: String?
        let photos: [Photo]
        var distanceFromStartM: Double?

        var mileage: String? {
            guard let distance = distanceFromStartM, distance.isFinite, distance >= 0 else { return nil }
            if distance < 1_000 { return "距起点 " + String(format: "%.0f m", distance) }
            return "距起点 " + String(format: "%.2f km", distance / 1_000)
        }

        var location: CLLocationCoordinate2D? { HikingGeometry.coordinate([lon, lat]) }

        struct Photo: Codable, Identifiable {
            var id: UUID { thumbnailFileId }
            let fileId: UUID
            let thumbnailFileId: UUID
            var sortOrder: Int? = nil
        }
    }

    func validate(_ manifest: HikingOfflineManifest) throws {
        let thumbnails = Set(manifest.requiredFiles.filter { $0.role == "thumbnail" }.map(\.fileId))
        let displays = Set(manifest.files.filter { $0.role == "photo" && !$0.required }.map(\.fileId))
        let all = waypoints.flatMap(\.photos) + (photos ?? [])
        guard routeId == manifest.routeId, versionNo == manifest.versionNo,
              Set(waypoints.map(\.id)).count == waypoints.count,
              waypoints.allSatisfy({ $0.location != nil }),
              all.count <= 1000, all.count == thumbnails.count, all.count == displays.count,
              Set(all.map(\.thumbnailFileId)) == thumbnails, Set(all.map(\.fileId)) == displays,
              manifest.files.count == 2 + 2 * all.count
        else { throw HikingOfflineRouteError.manifest }
    }
}

struct HikingDownloadedRoute: Identifiable {
    let id: HikingOfflineRouteKey
    let route: HikingPublishedRoute
    let directory: URL
    let downloadedAt: Date

    func file(_ id: UUID) -> URL {
        directory.appendingPathComponent("files").appendingPathComponent(id.uuidString)
    }
}

struct HikingOfflineRouteContent {
    let route: HikingPublishedRoute
    let waypoints: [HikingOfflineWaypoints.Waypoint]
    let photos: [HikingOfflineWaypoints.Waypoint.Photo]
}

enum HikingOfflineRouteError: LocalizedError {
    case manifest, response, range, incomplete

    var errorDescription: String? {
        switch self {
        case .manifest: "线路包格式无效，请重新下载。"
        case .response: "线路文件暂时无法下载，请重试。"
        case .range: "下载分片校验失败，请重试。"
        case .incomplete: "该版本的本机文件已缺失或损坏，请重新下载。"
        }
    }
}

extension HikingPublishedRoute {
    /// Marker photos and unattached shots share a single, version-scoped album.
    var publicAlbum: [HikingOfflineWaypoints.Waypoint.Photo] {
        var seen = Set<UUID>()
        let all = (waypoints ?? []).flatMap(\.photos) + (photos ?? [])
        return all.filter { seen.insert($0.fileId).inserted }
            .sorted { ($0.sortOrder ?? .max) < ($1.sortOrder ?? .max) }
    }
}
