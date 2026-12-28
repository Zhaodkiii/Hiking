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

    nonisolated struct Waypoint: Codable, Identifiable, Sendable {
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
            if distance < 1_000 { return L10n.ui("距起点 ") + String(format: "%.0f m", distance) }
            return L10n.ui("距起点 ") + String(format: "%.2f km", distance / 1_000)
        }

        var location: CLLocationCoordinate2D? { HikingGeometry.coordinate([lon, lat]) }

        struct Photo: Codable, Identifiable {
            var id: UUID { thumbnailFileId }
            let fileId: UUID
            let thumbnailFileId: UUID
            var thumbnailSha256: String? = nil
            var thumbnailSize: Int? = nil
            var displaySha256: String? = nil
            var displaySize: Int? = nil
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

nonisolated enum HikingOfflineRouteError: LocalizedError {
    case space(Int64), inUse, hasBaseMap, unavailable, paused, busy, locked
    case manifest, response, range, incomplete, unmanaged

    var errorDescription: String? {
        switch self {
        case .space(let missing): L10n.ui("本机空间不足，还需约 {1}。已下载内容会保留。", "\(missing.formatted(.byteCount(style: .file)))")
        case .inUse: L10n.ui("正在使用这条参考线路，请先结束跟线或切换线路。")
        case .hasBaseMap: L10n.ui("请先单独移除此版本的离线底图，再移除线路。")
        case .unavailable: L10n.ui("这份参考内容已不可用。")
        case .paused: L10n.ui("下载已暂停，已完成的分块会保留。")
        case .busy: L10n.ui("已有下载任务，请稍后再试。")
        case .locked: L10n.ui("解锁后可继续读取本机文件。")
        case .manifest: L10n.ui("线路包格式无效，请重新下载。")
        case .response: L10n.ui("线路文件暂时无法下载，请重试。")
        case .range: L10n.ui("下载分片校验失败，请重试。")
        case .unmanaged: L10n.ui("目录中存在无法确认归属的文件。已保留原内容，请检查后再操作。")
        case .incomplete: L10n.ui("该版本的本机文件已缺失或损坏，请检查并修复。")
        }
    }
}

extension HikingPublishedRoute {
    func publicImageKey(server: URL, file: UUID, large: Bool) -> HikingCacheKey {
        HikingCacheKey(.image, scope: "public", parts: [
            server.absoluteString, "route", id.lowercased(), versionId.lowercased(),
            file.uuidString, large ? "display" : "thumb"
        ])
    }

    /// Marker photos and unattached shots share a single, version-scoped album.
    var publicAlbum: [HikingOfflineWaypoints.Waypoint.Photo] {
        var seen = Set<UUID>()
        let all = (waypoints ?? []).flatMap(\.photos) + (photos ?? [])
        return all.filter { seen.insert($0.fileId).inserted }
            .sorted { ($0.sortOrder ?? .max) < ($1.sortOrder ?? .max) }
    }
}
