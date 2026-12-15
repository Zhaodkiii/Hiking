import Combine
import CryptoKit
import Foundation

@MainActor
final class HikingOfflineRouteStore: ObservableObject {
    static let shared = HikingOfflineRouteStore()

    struct Prepared {
        let manifest: HikingOfflineManifest
        let bytes: Data
        var downloadBytes: Int { manifest.requiredFiles.reduce(0, { $0 + $1.size }) }
    }

    struct Progress {
        let bytes: Int
        let total: Int

        var fraction: Double { total > 0 ? Double(bytes) / Double(total) : 0 }
    }

    private struct Job: Hashable {
        let server: URL
        let key: HikingOfflineRouteKey
    }

    @Published private var active: [Job: Progress] = [:]
    @Published private var storeRevision = 0

    private let workspace: URL
    private let transfer: URLSession
    private let blockSize = 8 * 1024 * 1024

    init(workspace: URL? = nil, transfer: URLSession? = nil) {
        self.workspace = workspace ?? URL.applicationSupportDirectory.appendingPathComponent("HikingOfflineRoutes")
        self.transfer = transfer ?? HikingOSSFiles.makeTransferSession()
    }

    func progress(for route: HikingPublishedRoute, server: URL) -> Progress? {
        HikingOfflineRouteKey(route: route).flatMap { active[Job(server: server, key: $0)] }
    }

    func downloaded(_ route: HikingPublishedRoute, server: URL) -> HikingDownloadedRoute? {
        guard let key = HikingOfflineRouteKey(route: route) else { return nil }
        return try? index(at: directory(key, server: server))
    }

    func packages(server: URL) -> [HikingDownloadedRoute] {
        let routeDirectories = children(serverDirectory(server))
        return routeDirectories.flatMap(children)
            .filter { $0.pathExtension != "partial" }
            .compactMap { try? index(at: $0) }
            .sorted { $0.downloadedAt > $1.downloadedAt }
    }

    func remove(_ package: HikingDownloadedRoute) throws {
        try FileManager.default.removeItem(at: package.directory)
        storeRevision += 1
    }

    func prepare(_ route: HikingPublishedRoute, api: DestinationAPI) async throws -> Prepared {
        guard let key = HikingOfflineRouteKey(route: route) else { throw HikingOfflineRouteError.manifest }
        for attempt in 0...1 {
            let link = try await api.offlineManifest(routeID: route.id, version: key.versionNo)
            guard link.versionId == key.versionID, (1...24 * 1024 * 1024).contains(link.size),
                  HikingOfflineManifest.isDigest(link.sha256) else { throw HikingOfflineRouteError.manifest }
            do {
                let (temporary, response) = try await transfer.download(for: HikingOSSFiles.signedRequest(link.url, method: "GET"))
                defer { try? FileManager.default.removeItem(at: temporary) }
                try HikingOSSFiles.check(response)
                try await verify(temporary, size: link.size, sha256: link.sha256)
                let bytes = try Data(contentsOf: temporary)
                let manifest = try Self.decode(bytes, as: HikingOfflineManifest.self)
                try manifest.validate(for: key)
                return Prepared(manifest: manifest, bytes: bytes)
            } catch HikingOSSFileError.ossStatus(let status) where [401, 403].contains(status) && attempt == 0 {
                continue
            }
        }
        throw HikingOfflineRouteError.response
    }

    func download(_ prepared: Prepared, api: DestinationAPI) async throws {
        let manifest = prepared.manifest
        let route = manifest.route
        guard let key = HikingOfflineRouteKey(route: route) else { throw HikingOfflineRouteError.manifest }
        try manifest.validate(for: key)
        let job = Job(server: api.baseURL, key: key)
        guard active[job] == nil else { return }
        let ready = directory(key, server: api.baseURL)
        active[job] = Progress(bytes: 0, total: prepared.downloadBytes)
        defer { active.removeValue(forKey: job) }
        if let package = try? index(at: ready), (try? await open(package)) != nil { return }

        let staging = ready.appendingPathExtension("partial")
        let stagedManifest = staging.appendingPathComponent("manifest.json")
        if FileManager.default.fileExists(atPath: staging.path),
           (try? Data(contentsOf: stagedManifest)) != prepared.bytes {
            try FileManager.default.removeItem(at: staging)
        }
        try makeDirectory(staging.appendingPathComponent("files"))
        try prepared.bytes.write(to: stagedManifest, options: .atomic)

        var completed = 0
        var missing: [HikingOfflineManifest.File] = []
        for file in manifest.requiredFiles {
            try Task.checkCancellation()
            let target = fileURL(file.id, in: staging)
            if (try? await verify(target, size: file.size, sha256: file.sha256)) != nil {
                completed += file.size
            } else {
                missing.append(file)
            }
        }
        active[job] = Progress(bytes: completed, total: prepared.downloadBytes)
        for start in stride(from: 0, to: missing.count, by: 24) {
            let batch = missing[start..<min(start + 24, missing.count)]
            let links = try await api.offlineFileLinks(routeID: route.id, version: route.versionNo, fileIDs: batch.map(\.id))
            var byID: [UUID: HikingOfflineFileLink] = [:]
            for link in links {
                guard byID.updateValue(link, forKey: link.fileId) == nil else {
                    throw HikingOfflineRouteError.response
                }
            }
            guard links.count == batch.count else { throw HikingOfflineRouteError.response }
            for file in batch {
                try Task.checkCancellation()
                guard let link = byID[file.id], link.size == file.size, link.sha256 == file.sha256 else {
                    throw HikingOfflineRouteError.response
                }
                let target = fileURL(file.id, in: staging)
                let previousBytes = completed
                try await download(file, link: link, route: route, to: target, api: api) { bytes in
                    self.active[job] = Progress(bytes: previousBytes + bytes, total: prepared.downloadBytes)
                }
                completed += file.size
                active[job] = Progress(bytes: completed, total: prepared.downloadBytes)
            }
        }
        _ = try content(at: staging, manifest: manifest)
        try Task.checkCancellation()
        try Self.hash(prepared.bytes).write(to: staging.appendingPathComponent("ready"), atomically: true, encoding: .utf8)
        if FileManager.default.fileExists(atPath: ready.path) {
            _ = try FileManager.default.replaceItemAt(ready, withItemAt: staging)
        } else {
            try FileManager.default.moveItem(at: staging, to: ready)
        }
        storeRevision += 1
    }

    func open(_ package: HikingDownloadedRoute) async throws -> HikingOfflineRouteContent {
        do {
            let manifest = try readManifest(at: package.directory)
            try manifest.validate(for: package.id)
            for file in manifest.requiredFiles {
                try await verify(package.file(file.id), size: file.size, sha256: file.sha256)
            }
            return try content(at: package.directory, manifest: manifest)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw HikingOfflineRouteError.incomplete
        }
    }

    private func download(
        _ file: HikingOfflineManifest.File, link initialLink: HikingOfflineFileLink, route: HikingPublishedRoute,
        to target: URL, api: DestinationAPI,
        progress: (Int) -> Void
    ) async throws {
        let prefix = target.appendingPathExtension("bytes")
        if file.size <= blockSize {
            let (temporary, response, _) = try await fetch(file, using: initialLink, route: route, api: api, range: nil)
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard response.statusCode == 200 else { throw HikingOfflineRouteError.response }
            try await verify(temporary, size: file.size, sha256: file.sha256)
            try move(temporary, to: target)
            return
        }

        var cursor = (try? fileSize(prefix)) ?? 0
        if cursor > file.size || (cursor != file.size && cursor % blockSize != 0) {
            cursor = min(cursor, file.size - 1) / blockSize * blockSize
            let sink = try FileHandle(forWritingTo: prefix)
            defer { try? sink.close() }
            try sink.truncate(atOffset: UInt64(cursor))
        }
        var link = initialLink
        progress(cursor)
        while cursor < file.size {
            try Task.checkCancellation()
            let end = min(cursor + blockSize, file.size) - 1
            let (temporary, response, renewedLink) = try await fetch(file, using: link, route: route, api: api, range: cursor...end)
            link = renewedLink
            defer { try? FileManager.default.removeItem(at: temporary) }
            if response.statusCode == 200 {
                try await verify(temporary, size: file.size, sha256: file.sha256)
                try move(temporary, to: target)
                try? FileManager.default.removeItem(at: prefix)
                return
            }
            guard response.statusCode == 206,
                  response.value(forHTTPHeaderField: "Content-Range") == "bytes \(cursor)-\(end)/\(file.size)",
                  try fileSize(temporary) == end - cursor + 1 else { throw HikingOfflineRouteError.range }
            try append(temporary, to: prefix, startingAt: cursor)
            cursor = end + 1
            progress(cursor)
        }
        do {
            try await verify(prefix, size: file.size, sha256: file.sha256)
        } catch {
            if !Task.isCancelled { try? FileManager.default.removeItem(at: prefix) }
            throw error
        }
        try move(prefix, to: target)
    }

    private func fetch(
        _ file: HikingOfflineManifest.File, using initialLink: HikingOfflineFileLink,
        route: HikingPublishedRoute, api: DestinationAPI, range: ClosedRange<Int>?
    ) async throws -> (URL, HTTPURLResponse, HikingOfflineFileLink) {
        var link = initialLink
        for attempt in 0...1 {
            var request = try HikingOSSFiles.signedRequest(link.url, method: "GET")
            if let range { request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range") }
            let (temp, response) = try await transfer.download(for: request)
            if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                return (temp, http, link)
            }
            try? FileManager.default.removeItem(at: temp)
            if attempt == 0, let http = response as? HTTPURLResponse, [401, 403].contains(http.statusCode) {
                let links = try await api.offlineFileLinks(routeID: route.id, version: route.versionNo, fileIDs: [file.id])
                guard links.count == 1, let refreshed = links.first, refreshed.fileId == file.id,
                      refreshed.size == file.size, refreshed.sha256 == file.sha256 else {
                    throw HikingOfflineRouteError.response
                }
                link = refreshed
                continue
            }
            throw HikingOfflineRouteError.response
        }
        throw HikingOfflineRouteError.response
    }

    private func content(at directory: URL, manifest: HikingOfflineManifest) throws -> HikingOfflineRouteContent {
        guard let track = manifest.files.first(where: { $0.role == "track" }),
              let waypoints = manifest.files.first(where: { $0.role == "waypoints" }) else {
            throw HikingOfflineRouteError.manifest
        }
        let geometry = try HikingRouteGeoJSON.read(fileURL(track.id, in: directory)).geometry
        let points = try Self.decode(Data(contentsOf: fileURL(waypoints.id, in: directory)), as: HikingOfflineWaypoints.self)
        try points.validate(manifest)
        var route = manifest.route.replacingGeometry(geometry)
        route.waypoints = points.waypoints
        route.photos = points.photos
        return HikingOfflineRouteContent(route: route, waypoints: points.waypoints,
                                         photos: route.publicAlbum)
    }

    private func index(at directory: URL) throws -> HikingDownloadedRoute {
        let marker = directory.appendingPathComponent("ready")
        let date = try marker.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let manifest = try readManifest(at: directory)
        guard let key = HikingOfflineRouteKey(route: manifest.route),
              directory.lastPathComponent == key.versionID.uuidString,
              directory.deletingLastPathComponent().lastPathComponent == key.routeID.uuidString,
              let date else { throw HikingOfflineRouteError.incomplete }
        return HikingDownloadedRoute(id: key, route: manifest.route, directory: directory, downloadedAt: date)
    }

    private func readManifest(at directory: URL) throws -> HikingOfflineManifest {
        let path = directory.appendingPathComponent("manifest.json")
        let marker = directory.appendingPathComponent("ready")
        guard try fileSize(path) <= 24 * 1024 * 1024 else { throw HikingOfflineRouteError.incomplete }
        let bytes = try Data(contentsOf: path)
        guard try String(contentsOf: marker, encoding: .utf8) == Self.hash(bytes) else {
            throw HikingOfflineRouteError.incomplete
        }
        return try Self.decode(bytes, as: HikingOfflineManifest.self)
    }

    private static func decode<Value: Decodable>(_ bytes: Data, as type: Value.Type) throws -> Value {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: bytes)
    }

    private func directory(_ key: HikingOfflineRouteKey, server: URL) -> URL {
        serverDirectory(server).appendingPathComponent(key.routeID.uuidString).appendingPathComponent(key.versionID.uuidString)
    }

    private func serverDirectory(_ server: URL) -> URL {
        workspace.appendingPathComponent(Self.hash(Data(server.absoluteString.utf8)))
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func fileURL(_ id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent("files").appendingPathComponent(id.uuidString)
    }

    private func children(_ directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                       options: .skipsHiddenFiles)) ?? []
    }

    private func makeDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var root = workspace
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try root.setResourceValues(options)
    }

    private func fileSize(_ url: URL) throws -> Int {
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            throw HikingOfflineRouteError.incomplete
        }
        return size
    }

    private func verify(_ url: URL, size: Int, sha256: String) async throws {
        guard try fileSize(url) == size else { throw HikingOfflineRouteError.incomplete }
        try await Task.detached(priority: .utility) { try HikingOSSFiles.verify(url, size: size, sha256: sha256) }.value
        try Task.checkCancellation()
    }

    private func move(_ source: URL, to destination: URL) throws {
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: source)
        } else {
            try FileManager.default.moveItem(at: source, to: destination)
        }
    }

    private func append(_ source: URL, to destination: URL, startingAt position: Int) throws {
        if position == 0 { try move(source, to: destination); return }
        let input = try FileHandle(forReadingFrom: source)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? input.close(); try? output.close() }
        do {
            try output.seek(toOffset: UInt64(position))
            while let bytes = try input.read(upToCount: 128 * 1024), !bytes.isEmpty { try output.write(contentsOf: bytes) }
            try output.synchronize()
        } catch {
            try? output.truncate(atOffset: UInt64(position))
            throw error
        }
    }
}
