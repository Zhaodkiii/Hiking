import Foundation

nonisolated struct HikingRouteGeometryObject: Codable, Equatable, Sendable {
    let size: Int
    let sha256: String
}

nonisolated struct GeometryGrant: Decodable, Sendable {
    let versionId: UUID?
    let destinationId: UUID?
    let size: Int
    let sha256: String
    let url: URL
    let expiresAt: String

    var expiration: Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(expiresAt))
            ?? (try? Date.ISO8601FormatStyle().parse(expiresAt))
    }
}

/// Signed URLs are memory only. Collect requests that arrive together across
/// screens, without mixing different installations or recording GPS coordinates.
@MainActor
final class HikingGeometryGrants {
    enum Target: Hashable { case route(UUID), boundary(UUID) }
    struct Request: Encodable {
        let versionIds: [UUID]
        let destinationIds: [UUID]
    }
    private struct Response: Decodable { let items: [GeometryGrant] }
    private struct Key: Hashable { let server: URL; let target: Target }
    private struct Pending {
        let id = UUID()
        var readers: [CheckedContinuation<GeometryGrant, Error>]
    }
    typealias Issue = @MainActor (DestinationAPI, Request) async throws -> [GeometryGrant]
    private let issue: Issue
    private var pending: [Key: Pending] = [:]
    private var queue: [URL: [Key]] = [:]
    private var valid: [Key: GeometryGrant] = [:]

    init(issue: Issue? = nil) {
        self.issue = issue ?? { api, request in
            let response: Response = try await api.send("geometry-links/", method: "POST", body: request, timeout: 8)
            return response.items
        }
    }

    func clear() {
        let readers = pending.values.flatMap(\.readers)
        queue.removeAll()
        pending.removeAll()
        valid.removeAll()
        for reader in readers { reader.resume(throwing: CancellationError()) }
    }

    func grant(_ target: Target, expected: HikingRouteGeometryObject, api: DestinationAPI, refresh: Bool) async throws -> GeometryGrant {
        try Task.checkCancellation()
        let key = Key(server: api.baseURL, target: target)
        if !refresh, let item = valid[key], item.sha256 == expected.sha256, item.size == expected.size,
           let expiry = item.expiration, expiry.timeIntervalSinceNow > 30 { return item }
        valid[key] = nil
        let item: GeometryGrant = try await withCheckedThrowingContinuation { reader in
            if pending[key] != nil {
                pending[key]?.readers.append(reader)
                return
            }
            pending[key] = Pending(readers: [reader])
            queue[key.server, default: []].append(key)
            if queue[key.server]?.count == 1 {
                Task {
                    try? await Task.sleep(for: .milliseconds(12))
                    await flush(api)
                }
            }
        }
        guard item.size == expected.size, item.sha256 == expected.sha256 else { throw HikingOSSFileError.badResponse }
        return item
    }

    private func flush(_ api: DestinationAPI) async {
        guard let keys = queue.removeValue(forKey: api.baseURL) else { return }
        let tickets = pending.mapValues(\.id)
        for offset in stride(from: 0, to: keys.count, by: 20) {
            let chunk = keys[offset..<min(keys.count, offset+20)].filter { pending[$0]?.id == tickets[$0] }
            guard !chunk.isEmpty else { continue }
            let request = Request(versionIds: chunk.compactMap { if case .route(let id) = $0.target { id } else { nil } },
                                  destinationIds: chunk.compactMap { if case .boundary(let id) = $0.target { id } else { nil } })
            var result = [Target: GeometryGrant]()
            var failure: Error = HikingOSSFileError.unavailable
            do {
                for grant in try await issue(api, request) {
                    let target: Target
                    switch (grant.versionId, grant.destinationId) {
                    case (let id?, nil): target = .route(id)
                    case (nil, let id?): target = .boundary(id)
                    default: throw HikingOSSFileError.badResponse
                    }
                    guard chunk.contains(where: { $0.target == target }), result[target] == nil,
                          let expiration = grant.expiration, expiration > Date() else { throw HikingOSSFileError.badResponse }
                    _ = try HikingOSSFiles.signedRequest(grant.url, method: "GET")
                    result[target] = grant
                }
            } catch {
                result.removeAll()
                failure = error
            }
            if valid.count >= 128 { valid.removeAll() }
            for key in chunk where pending[key]?.id == tickets[key] {
                guard let group = pending.removeValue(forKey: key) else { continue }
                if let grant = result[key.target] {
                    valid[key] = grant
                    for reader in group.readers { reader.resume(returning: grant) }
                } else {
                    for reader in group.readers { reader.resume(throwing: failure) }
                }
            }
        }
    }
}

/// Share the immutable geometry, never the surrounding route metadata. Two
/// versions with identical bytes can have different titles and permissions.
@MainActor
final class HikingGeometryResources {
    static let shared = HikingGeometryResources()
    private final class Parsed {
        let geometry: HikingGeometry
        init(_ value: HikingGeometry) { geometry = value }
    }
    private struct Flight {
        let id = UUID()
        let task: Task<HikingGeometry, Error>
    }
    private let grants: HikingGeometryGrants
    private let cache: HikingCache
    private let parsed = NSCache<NSString, Parsed>()
    private var active = [String: Flight]()
    private static let transfer = HikingOSSFiles.makeTransferSession()
    typealias Download = @MainActor (URLRequest) async throws -> Data
    private let download: Download

    init(cache: HikingCache = .shared, grants: HikingGeometryGrants = HikingGeometryGrants(),
         download: @escaping Download = fetch) {
        self.cache = cache
        self.grants = grants
        self.download = download
        parsed.totalCostLimit = 32_000_000
        parsed.countLimit = 64
    }

    func reset() {
        parsed.removeAllObjects()
        for flight in active.values { flight.task.cancel() }
        active.removeAll()
        grants.clear()
    }

    func route(_ route: HikingPublishedRoute, api: DestinationAPI) async throws -> HikingPublishedRoute {
        guard let key = HikingOfflineRouteKey(route: route) else { throw DestinationAPIError.response }
        func check() throws {
            try Task.checkCancellation()
            guard !HikingRouteAccess.isBlocked(routeID: key.routeID, server: api.baseURL),
                  !HikingRouteAccess.isBlocked(versionID: key.versionID, server: api.baseURL) else {
                throw DestinationAPIError.http(410, nil)
            }
        }
        try check()
        guard let object = route.geometryObject else { return route }
        let geometry = try await resolve(.route(key.versionID), object, api: api, route: route)
        try check()
        return route.replacingGeometry(geometry)
    }

    func boundary(_ place: HikingDestination, api: DestinationAPI) async throws -> HikingGeometry {
        guard let id = UUID(uuidString: place.id), let descriptor = place.boundaryObject else { throw DestinationAPIError.response }
        return try await resolve(.boundary(id), .init(size: descriptor.size, sha256: descriptor.sha256), api: api)
    }

    private func resolve(_ target: HikingGeometryGrants.Target, _ object: HikingRouteGeometryObject,
                         api: DestinationAPI, route: HikingPublishedRoute? = nil) async throws -> HikingGeometry {
        try Task.checkCancellation()
        guard (1...2_000_000).contains(object.size), HikingOfflineManifest.isDigest(object.sha256) else {
            throw DestinationAPIError.response
        }
        let kind = route == nil ? "boundary" : "track"
        let key = HikingCacheKey(.resource, scope: "public", parts: [
            HikingRouteAccess.namespace(api.baseURL), "geometry", kind, object.sha256, String(object.size)
        ])
        if let hit = parsed.object(forKey: key.id as NSString) { return hit.geometry }
        let local = HikingDiscoveryReader.intent == .localOnly
        let name = key.id + (local ? "-local" : "")
        if let flight = active[name] {
            let geometry = try await flight.task.value
            try Task.checkCancellation()
            return geometry
        }
        let flight = Flight(task: Task {
            let result = try await read(key, object: object, target: target, api: api, route: route, local: local)
            try Task.checkCancellation()
            parsed.setObject(Parsed(result), forKey: key.id as NSString, cost: object.size * 4)
            return result
        })
        active[name] = flight
        defer { if active[name]?.id == flight.id { active[name] = nil } }
        let geometry = try await flight.task.value
        try Task.checkCancellation()
        return geometry
    }

    private func read(_ key: HikingCacheKey, object: HikingRouteGeometryObject, target: HikingGeometryGrants.Target,
                      api: DestinationAPI, route: HikingPublishedRoute?, local: Bool) async throws -> HikingGeometry {
        if let route, let package = HikingOfflineRouteStore.shared.downloaded(route, server: api.baseURL),
           package.id == HikingOfflineRouteKey(route: route),
           let full = try? await HikingOfflineRouteStore.shared.open(package),
           let geometry = full.route.geometry, geometry.hasValidReferenceGeometry { return geometry }
        let generation = await cache.generation(for: key)
        if let entry = await cache.read(key) {
            if let value = try? await Self.decode(entry.data, object, boundary: route == nil) { return value }
            await cache.remove(key)
        }
        guard !local else { throw URLError(.notConnectedToInternet) }
        var renewed = false, retried = false
        while true {
            try Task.checkCancellation()
            do {
                let grant = try await grants.grant(target, expected: object, api: api, refresh: renewed)
                try Task.checkCancellation()
                var request = try HikingOSSFiles.signedRequest(grant.url, method: "GET")
                request.timeoutInterval = 15
                request.cachePolicy = .reloadIgnoringLocalCacheData
                let bytes = try await download(request)
                let geometry = try await Self.decode(bytes, object, boundary: route == nil)
                try Task.checkCancellation()
                let owner: String
                switch target {
                case .route: owner = route?.id ?? ""
                case .boundary(let id): owner = id.uuidString
                }
                await cache.store(bytes, for: key, generation: generation, metadata: ["geometryOwner": owner])
                return geometry
            } catch HikingOSSFileError.ossStatus(403) where !renewed {
                renewed = true
            } catch let error as URLError where !retried && [.timedOut, .networkConnectionLost].contains(error.code) {
                retried = true
                try await Task.sleep(for: .milliseconds(350))
            }
        }
    }

    @concurrent private static func decode(_ bytes: Data, _ object: HikingRouteGeometryObject, boundary: Bool) async throws -> HikingGeometry {
        if boundary {
            return try await HikingBoundaryLoader.decode(bytes, expected: .init(size: object.size, sha256: object.sha256, bounds: nil))
        }
        guard HikingUploadReuse.matches(bytes, sha256: object.sha256, byteCount: object.size),
              let value = try? JSONDecoder().decode(HikingGeometry.self, from: bytes),
              value.hasValidReferenceGeometry else { throw HikingOSSFileError.corruptFile }
        return value
    }

    private static func fetch(_ request: URLRequest) async throws -> Data {
        let (file, response) = try await transfer.download(for: request)
        defer { try? FileManager.default.removeItem(at: file) }
        try HikingOSSFiles.check(response)
        return try await readFile(file)
    }

    @concurrent private static func readFile(_ file: URL) async throws -> Data {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        return try handle.read(upToCount: 2_000_001) ?? Data()
    }
}
