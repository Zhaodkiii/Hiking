import CoreLocation
import Foundation
import CryptoKit

private struct PublicationEmpty: Codable {}

/// Local-only GPX confirmations survive relaunch. No pre-publication upload,
/// and the original GPX (including any private points) never leaves the phone.
private struct SavedRoutePreview: Codable {
    let preview: HikingRoutePublicationPreview
    let input: HikingRoutePublicationInput
    let previous: HikingRoutePublicationDraft.Published?
}

private struct RouteFileBatch: Encodable {
    let routeId, versionId: String
    let files: [RouteClientPackage.File]
}

private nonisolated struct RouteFileGrant: Decodable, Sendable {
    let fileId: UUID
    let url: URL
    let headers: [String: String]
    let token: String
}

private struct RouteFileGrants: Decodable {
    let items: [RouteFileGrant]
}

extension DestinationAPI {
    func allOwnedRoutes() async throws -> [HikingOwnedRoute] {
        var results: [HikingOwnedRoute] = []
        var cursor: String?
        var seen = Set<String>()
        repeat {
            let page = try await ownedRoutes(cursor: cursor)
            try Task.checkCancellation()
            results += page.items
            cursor = page.nextCursor
            if let cursor, !seen.insert(cursor).inserted { throw HikingGPXDocument.SourceError.invalid }
        } while cursor != nil
        return results
    }

    func ownedRoutes(cursor: String? = nil, activity: String? = nil, route: String? = nil) async throws -> HikingPage<HikingOwnedRoute> {
        try await send("me/routes/", method: "GET", query: ["cursor": cursor, "activity_id":activity, "route_id":route],
                       body: nil as PublicationEmpty?, authenticated: true)
    }

    private func localRoutes() throws -> URL {
        guard let accountID else { throw DestinationAPIError.signIn }
        let server = HikingImageDecoder.digest(Data(baseURL.absoluteString.utf8))
        return HikingFiles.account(accountID).appending(path: "RoutePublication/\(server)", directoryHint: .isDirectory)
    }

    func packageFolder(_ key: UUID) throws -> URL {
        RouteClientPackage.directory(try localRoutes(), key)
    }

    private func previews() throws -> URL {
        try localRoutes().appending(path: "Previews", directoryHint: .isDirectory)
    }

    private func previewURL(_ id: UUID) throws -> URL {
        try previews().appending(path: id.uuidString + ".json")
    }

    func savedPublicationPreviews() async throws -> HikingPage<HikingRoutePublicationPreview> {
        let directory = try previews()
        guard FileManager.default.fileExists(atPath: directory.path) else { return .init(items: [], nextCursor: nil) }
        let entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let items = entries.compactMap { file -> HikingRoutePublicationPreview? in
            guard file.pathExtension == "json", let data = try? Data(contentsOf: file),
                  let value = try? JSONDecoder().decode(SavedRoutePreview.self, from: data) else { return nil }
            return value.preview
        }
        return .init(items: items.sorted { $0.expiresAt > $1.expiresAt }, nextCursor: nil)
    }

    func publicationPreview(id: UUID) async throws -> HikingRoutePublicationPreview {
        try JSONDecoder().decode(SavedRoutePreview.self, from: Data(contentsOf: previewURL(id))).preview
    }

    func publicationPreview(input: HikingRoutePublicationInput, destinationID: String,
                            published: HikingRoutePublicationDraft.Published?, replacing: UUID? = nil,
                            key: UUID = UUID()) async throws -> HikingRoutePublicationPreview {
        guard let text = input.gpx, let destination = UUID(uuidString: destinationID) else { throw DestinationAPIError.response }
        let source = try await RouteGPXSource.prepare(text, input: input)
        let value = HikingRoutePublicationPreview(
            previewId: key, expiresAt: Date().addingTimeInterval(30 * 86400).ISO8601Format(),
            geometry: .preview(source.lines), distanceM: source.length,
            waypoints: source.markers.map { .init(id: UUID(), name: $0.name.isEmpty ? "航点" : $0.name,
                                                   lon: $0.lon, lat: $0.lat, category: "mappin", description: $0.note) },
            photos: [], title: input.title.trimmingCharacters(in: .whitespacesAndNewlines),
            destinationId: destination, warnings: [], destinationName: input.destinationName,
            sourceActivityId: nil)
        try RouteClientPackage.create(previews())
        let saved = SavedRoutePreview(preview: value, input: input, previous: published)
        try JSONEncoder().encode(saved).write(to: previewURL(value.id), options: [.atomic, .completeFileProtection])
        if let replacing { try? FileManager.default.removeItem(at: previewURL(replacing)) }
        return value
    }

    func publishGPX(_ submission: HikingRoutePublicationDraft.Submission) async throws -> HikingPublishedRoute {
        let key = submission.key, url = try previewURL(submission.previewID), folder = try packageFolder(key)
        let package: RouteClientPackage
        if let pending = try await RouteClientPackage.read(folder, key: key) {
            package = pending
        } else {
            guard FileManager.default.fileExists(atPath: url.path) else { return try await publicationReceipt(key) }
            let saved = try JSONDecoder().decode(SavedRoutePreview.self, from: Data(contentsOf: url))
            guard let text = saved.input.gpx, saved.preview.id == submission.previewID else { throw DestinationAPIError.response }
            let samples = try await RouteGPXSource.samples(text)
            package = try await .build(key: key, folder: folder, input: saved.input, preview: saved.preview,
                                       previous: saved.previous, revision: nil, samples: samples, photos: [:])
        }
        let route = try await commitRoute(package)
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: folder)
        await HikingCatalogSync.shared.published(server: baseURL)
        return route
    }

    func publicationReceipt(_ key: UUID) async throws -> HikingPublishedRoute {
        try await send("route-publications/by-key/", method: "GET", body: nil as PublicationEmpty?,
                       authenticated: true, key: key.uuidString)
    }

    func makePrivateByKey(_ key: UUID) async throws {
        let _: PublicationEmpty = try await send("route-publications/private-by-key/", method: "POST",
            body: PublicationEmpty(), authenticated: true, key: key.uuidString, noContent: PublicationEmpty())
        await HikingCatalogSync.shared.published(server: baseURL)
    }

    func setActivityVisibility(_ route: HikingRoutePublicationDraft.Published, activity: UUID,
                               isPublic: Bool, key: UUID) async throws {
        struct Request: Encodable { let expectedVersionId, activityId, visibility: String }
        let _: PublicationEmpty = try await send("routes/\(route.routeID)/visibility/", method: "POST",
            body: Request(expectedVersionId: route.versionID, activityId: activity.uuidString,
                          visibility: isPublic ? "public" : "private"),
            authenticated: true, key: key.uuidString, noContent: PublicationEmpty())
        if !isPublic, let id = UUID(uuidString: route.routeID) {
            await HikingCatalogSync.shared.withdrawn(id, server: baseURL)
        } else {
            if let id = UUID(uuidString: route.routeID) {
                HikingOfflineRouteStore.shared.unblock(routeID: id, server: baseURL)
            }
            await HikingCatalogSync.shared.published(server: baseURL)
        }
    }

    func cancelPublication(key: UUID) async throws {
        let _: PublicationEmpty = try await send("route-publications/cancel-by-key/", method: "POST",
            body: PublicationEmpty(), authenticated: true, key: key.uuidString, noContent: PublicationEmpty())
    }

    func commitRoute(_ package: RouteClientPackage, active: () -> Bool = { true },
                     progress: (Int, Int) -> Void = { _, _ in }) async throws -> HikingPublishedRoute {
        var work = package
        let folder = try packageFolder(work.key)
        if work.submitted {
            do { return try await publicationReceipt(work.key) }
            catch DestinationAPIError.http(404, _) {}
        }
        let expiry = Date().addingTimeInterval(-6 * 86400)
        let missing = work.files.filter { file in
            guard let proof = work.grants[file.fileId] else { return true }
            return !proof.uploaded || proof.created < expiry
        }
        var completed = work.files.count - missing.count
        progress(completed, work.files.count)
        for start in stride(from: 0, to: missing.count, by: 50) {
            try Task.checkCancellation()
            guard active() else { throw CancellationError() }
            let batch = Array(missing[start..<min(start + 50, missing.count)])
            let body = RouteFileBatch(routeId: work.route.routeId, versionId: work.route.versionId, files: batch)
            let reply: RouteFileGrants = try await send("route-file-uploads/", method: "POST", body: body, authenticated: true)
            let index = Dictionary(grouping: reply.items, by: { $0.fileId.uuidString.lowercased() })
            guard index.count == batch.count, reply.items.count == batch.count else { throw DestinationAPIError.response }
            let uploads = try batch.map { file -> RouteObjectUpload in
                guard let grant = index[file.fileId]?.first else { throw DestinationAPIError.response }
                let prior = work.grants[file.fileId]
                work.grants[file.fileId] = .init(token: grant.token, created: Date(), uploaded: prior?.uploaded == true)
                return .init(file: file, grant: grant, url: folder.appending(path: file.fileId),
                             retry: prior != nil, skip: prior?.uploaded == true)
            }
            try work.checkpoint(folder)
            for i in stride(from: 0, to: uploads.count, by: 2) {
                try Task.checkCancellation()
                guard active() else { throw CancellationError() }
                async let a: Void = uploads[i].put()
                let other = i + 1 < uploads.count ? uploads[i + 1] : nil
                async let b: Void? = other?.put()
                _ = try await (a, b)
                for part in [uploads[i], other].compactMap({ $0 }) {
                    work.grants[part.file.fileId]?.uploaded = true
                    completed += 1
                }
                try work.checkpoint(folder)
                progress(completed, work.files.count)
            }
        }
        guard active() else { throw CancellationError() }
        try Task.checkCancellation()
        work.route.files = try work.files.map { file in
            guard let authorization = work.grants[file.fileId], authorization.uploaded else {
                throw HikingOSSFileError.badResponse
            }
            return authorization.token
        }
        work.submitted = true
        try work.checkpoint(folder)
        let result: HikingPublishedRoute = try await send("route-publications/", method: "POST",
            body: work.route, authenticated: true, key: work.key.uuidString, timeout: 30)
        guard result.id.lowercased() == work.route.routeId, result.versionId.lowercased() == work.route.versionId,
              result.versionNo == work.route.versionNo else { throw DestinationAPIError.response }
        if let account = accountID, HikingCacheConfiguration.uploadReuseEnabled {
            let thumbs = work.files.filter { $0.role == "thumbnail" }.suffix(40)
            for file in thumbs {
                if let data = await Self.readPublicThumbnail(file, folder: folder) {
                    HikingPreviewThumbnails.remember(data, server: baseURL, account: account, digest: file.sha256)
                }
            }
        }
        return result
    }

    @concurrent private static func readPublicThumbnail(_ file: RouteClientPackage.File, folder: URL) async -> Data? {
        guard !Task.isCancelled, let data = try? Data(contentsOf: folder.appending(path: file.fileId)),
              data.count == file.size else { return nil }
        return data
    }

    func withdrawPublishedRoute(_ route: HikingRoutePublicationDraft.Published, key: UUID) async throws {
        struct Request: Encodable { let expectedVersionId: String }
        let _: PublicationEmpty = try await send(
            "routes/\(route.routeID)/withdraw/", method: "POST", body: Request(expectedVersionId: route.versionID),
            authenticated: true, key: key.uuidString, noContent: PublicationEmpty()
        )
        if let id = UUID(uuidString: route.routeID) {
            await HikingCatalogSync.shared.withdrawn(id, server: baseURL)
        }
    }
}

private nonisolated struct RouteObjectUpload: Sendable {
    let file: RouteClientPackage.File
    let grant: RouteFileGrant
    let url: URL
    let retry, skip: Bool

    func put() async throws {
        let request = try HikingDirectUpload.request(url: grant.url, headers: grant.headers, mime: file.mime, size: file.size)
        guard request.value(forHTTPHeaderField: "Content-MD5") == file.contentMd5 else { throw HikingOSSFileError.badResponse }
        guard !skip else { return }
        do { _ = try await HikingDirectUpload.put(request, file: url, size: file.size) }
        catch HikingOSSFileError.ossStatus(409) where retry {
            // The immutable object key includes version, file identity and digest.
            // A prior PUT may have completed during process termination.
        }
    }
}

nonisolated struct RouteGPXSource {
    let lines: [[CLLocationCoordinate2D]]
    let length: Double
    let markers: [HikingGPXPoint]

    @concurrent static func samples(_ text: String) async throws -> [[HikingGPXPoint]] {
        let parsed = try HikingGPXDocument.parse(text)
        let tracks = parsed.tracks.isEmpty ? parsed.routes : parsed.tracks
        guard tracks.reduce(0, { $0 + $1.points.count }) <= 500_000 else { throw HikingGPXDocument.SourceError.tooManyPoints }
        return tracks.map(\.points)
    }

    @concurrent static func prepare(_ text: String, input: HikingRoutePublicationInput) async throws -> Self {
        let parsed = try HikingGPXDocument.parse(text)
        let tracks = parsed.tracks.isEmpty ? parsed.routes : parsed.tracks
        guard tracks.reduce(0, { $0 + $1.points.count }) <= 500_000 else { throw HikingGPXDocument.SourceError.tooManyPoints }
        let source = PublicationPath(tracks.map { $0.points.map(\.coordinate) })
        let start = input.trimStartM ?? 0, end = input.trimEndM ?? 0
        let lines = source.cropped(start: start, end: end)
        guard !lines.isEmpty, lines.count <= 1024 else { throw HikingGPXDocument.SourceError.noTrack }
        var visible = [HikingGPXPoint]()
        if input.includeGPXWaypoints == true {
            guard parsed.markers.count <= 1000 else { throw HikingGPXDocument.SourceError.tooManyPoints }
            let publicPath = PublicationPath(lines)
            for marker in parsed.markers {
                try Task.checkCancellation()
                let distance = publicPath.distance(to: marker.coordinate)
                if distance <= 150 && (start + end == 0 || distance <= source.distance(to: marker.coordinate) + 0.5) {
                    visible.append(marker)
                }
            }
        }
        return .init(lines: lines, length: source.length - Double(start + end), markers: visible)
    }
}
