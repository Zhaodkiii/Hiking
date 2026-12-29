import Foundation
import CoreLocation

/// Only public, versioned records are transferred. Chat previews and membership
/// never enter this snapshot. A failed batch leaves the previous snapshot usable.
actor HikingPublicCatalog {
    static let shared = HikingPublicCatalog()
    nonisolated struct Manifest: Decodable, Sendable {
        struct Place: Decodable, Sendable { let id: String; let token: String }
        struct Route: Decodable, Sendable { let id: String; let versionId: String }
        let destinations: [Place]
        let routes: [Route]
    }
    private nonisolated struct Response<T: Decodable>: Decodable { let code: Int; let data: T }
    private nonisolated struct Batch<T: Decodable & Sendable>: Decodable, Sendable { let items: [T] }
    typealias Transport = @Sendable (URLRequest) async throws -> Data
    private let fetch: Transport
    private let cache: HikingCache
    private let spatial: HikingLocalSpatial
    private struct Index {
        let items: [HikingPublishedRoute]
        let byRoute: [String: Int]
        let byVersion: [String: Int]

        init(_ items: [HikingPublishedRoute]) {
            self.items = items
            byRoute = Dictionary(items.indices.map { (items[$0].id.lowercased(), $0) }, uniquingKeysWith: min)
            byVersion = Dictionary(items.indices.map { (items[$0].versionId.lowercased(), $0) }, uniquingKeysWith: min)
        }
    }
    private var routes = [URL: Index]()
    private var active = [URL: Task<Bool, Error>]()
    private var placeSync = [URL: Task<(Manifest, Bool), Error>]()
    private var checkedPlaces = [URL:Date]()
    private var epoch = UUID()

    init(cache: HikingCache = .shared, spatial: HikingLocalSpatial = .shared, fetch: Transport? = nil) {
        self.cache = cache
        self.spatial = spatial
        self.fetch = fetch ?? { request in
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            return data
        }
    }

    private nonisolated static func key(_ server: URL) -> HikingCacheKey {
        HikingCacheKey(.resource, scope: "public", parts: [HikingRouteAccess.namespace(server), "catalog", "routes-v1"])
    }

    private func load(_ server: URL) async -> [HikingPublishedRoute]? {
        if let current = routes[server] { return current.items }
        let start = epoch
        guard let entry = await cache.read(Self.key(server)), start == epoch,
              let items = try? JSONDecoder().decode([HikingPublishedRoute].self, from: entry.data) else { return nil }
        if routes[server] == nil { routes[server] = Index(items) }
        return routes[server]?.items
    }

    func clear(server: URL? = nil) async {
        checkedPlaces.removeAll()
        epoch = UUID()
        for task in active.values { task.cancel() }
        active.removeAll()
        for task in placeSync.values { task.cancel() }
        placeSync.removeAll()
        if let server {
            routes.removeValue(forKey: server)
            await cache.remove(Self.key(server))
            await spatial.clear(server: server)
        } else {
            routes.removeAll()
            await spatial.clearAll()
        }
    }

    func refresh(server: URL) async throws -> Bool {
        if let task = active[server] { return try await task.value }
        let start = epoch
        let task = Task(priority: .utility) { try await self.sync(server) }
        active[server] = task
        defer { if epoch == start { active[server] = nil } }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
    }

    private nonisolated static func get<T: Decodable & Sendable>(_ server: URL, field: String? = nil,
            ids: [String] = [], fetch: Transport) async throws -> T {
        try Task.checkCancellation()
        var url = server.appending(path: "api/v1/hiking/spatial-catalog/")
        if let field { url.append(queryItems: [.init(name: field, value: ids.joined(separator: ","))]) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data = try await fetch(request)
        try Task.checkCancellation()
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let result = try decoder.decode(Response<T>.self, from: data)
        guard result.code == 0 else { throw URLError(.badServerResponse) }
        return result.data
    }

    private func batches<T: Decodable & Sendable>(_ server: URL, _ field: String, _ ids: [String]) async throws -> [T] {
        let fetch = self.fetch
        return try await withThrowingTaskGroup(of: [T].self) { group in
            var result: [T] = []
            for start in stride(from: 0, to: ids.count, by: 20) {
                if start >= 40, let page = try await group.next() { result += page }
                let chunk = Array(ids[start..<min(ids.count, start+20)])
                group.addTask {
                    let batch: Batch<T> = try await Self.get(server, field: field, ids: chunk, fetch: fetch)
                    return batch.items
                }
            }
            for try await page in group { result += page }
            return result
        }
    }

    func ensurePlaces(server: URL) async throws {
        if checkedPlaces[server, default: .distantPast] > Date(), await spatial.tokens(server: server) != nil { return }
        _ = try await syncPlaces(server, placesOnly: true)
        checkedPlaces[server] = Date().addingTimeInterval(600)
    }

    func expirePlaces(server: URL) {
        UserDefaults.standard.set(UUID().uuidString, forKey: "home.window.revision")
        checkedPlaces[server] = nil
    }

    private func syncPlaces(_ server: URL, placesOnly: Bool = false) async throws -> (Manifest, Bool) {
        if let task = placeSync[server] { return try await task.value }
        let start = epoch
        let task = Task(priority: .utility) { try await self.updatePlaces(server, placesOnly: placesOnly) }
        placeSync[server] = task
        defer { if start == epoch { placeSync[server] = nil } }
        return try await task.value
    }

    private func updatePlaces(_ server: URL, placesOnly: Bool) async throws -> (Manifest, Bool) {
        let manifest: Manifest = try await Self.get(server, field: placesOnly ? "places_only" : nil, ids: ["1"], fetch: fetch)
        var tokens = [String: String]()
        for place in manifest.destinations {
            guard UUID(uuidString: place.id) != nil, !place.token.isEmpty,
                  tokens.updateValue(place.token, forKey: place.id) == nil else { throw URLError(.badServerResponse) }
        }
        let previous = await spatial.tokens(server: server)
        if previous != tokens {
            let ids = tokens.keys.filter { tokens[$0] != previous?[$0] }
            let updates: [HikingDestination] = try await batches(server, "destinations", ids)
            try Task.checkCancellation()
            try await spatial.apply(server: server, manifest: tokens, updates: updates)
        }
        return (manifest, previous != tokens)
    }

    private func sync(_ server: URL) async throws -> Bool {
        let (manifest, placesChanged) = try await syncPlaces(server)
        try Task.checkCancellation()
        let key = Self.key(server)
        let generation = await cache.generation(for: key)
        let old = await load(server)
        var items = [String: HikingPublishedRoute]()
        for route in old ?? [] { items[route.id] = route }
        var versions = [String: String]()
        for route in manifest.routes {
            guard UUID(uuidString: route.id) != nil, UUID(uuidString: route.versionId) != nil,
                  versions.updateValue(route.versionId, forKey: route.id) == nil else { throw URLError(.badServerResponse) }
        }
        let ids = versions.keys.filter { items[$0]?.versionId != versions[$0] }
        let changed = old == nil || !ids.isEmpty || items.count != versions.count
        guard changed else { return placesChanged }
        let updates: [HikingPublishedRoute] = try await batches(server, "routes", ids)
        guard Set(updates.map(\.id)) == Set(ids), ids.count == updates.count else { throw URLError(.badServerResponse) }
        for item in updates {
            guard versions[item.id] == item.versionId else { throw URLError(.badServerResponse) }
            items[item.id] = item
        }
        let snapshot = manifest.routes.compactMap { items[$0.id] }
        try Task.checkCancellation()
        let encoded = try JSONEncoder().encode(snapshot)
        await cache.store(encoded, for: key, generation: generation)
        try Task.checkCancellation()
        routes[server] = Index(snapshot)
        return true
    }
}

nonisolated enum LocalPage {
    static func accepts(_ cursor: String?) -> Bool { cursor == nil || cursor?.hasPrefix("local:") == true }

    static func page<T: Decodable>(_ items: [T], cursor: String?, limit: Int = 20) -> HikingPage<T> {
        let offset = min(items.count, max(0, Int(cursor?.dropFirst(6) ?? "") ?? 0))
        let end = min(offset + min(max(limit, 1), 100), items.count)
        return HikingPage(items: Array(items[offset..<end]), nextCursor: end < items.count ? "local:\(end)" : nil)
    }
}

extension HikingPublicCatalog {
    func preview(server: URL, versionID: String? = nil, routeID: String? = nil) async -> HikingPublishedRoute? {
        _ = await load(server)
        guard let index = routes[server],
              let offset = versionID.flatMap({ index.byVersion[$0.lowercased()] })
                ?? routeID.flatMap({ index.byRoute[$0.lowercased()] }) else { return nil }
        var route = index.items[offset]
        guard let id = UUID(uuidString: route.id), let version = UUID(uuidString: route.versionId),
              !HikingRouteAccess.isBlocked(routeID: id, server: server),
              !HikingRouteAccess.isBlocked(versionID: version, server: server) else { return nil }
        if let placeID = route.destinationId {
            guard let place = await spatial.destination(server: server, id: placeID) else { return nil }
            route.destinationName = place.name
        }
        return route
    }

    func browse(server: URL, query: String = "", region: String = "", cursor: String?, limit: Int, includePlaces: Bool = false,
                center: CLLocationCoordinate2D? = nil, difficulty: String = "", maxDistance: Int? = nil,
                maxDuration: Int? = nil, maxAscent: Int? = nil, destination: String? = nil) async -> HomeExplorePage? {
        guard LocalPage.accepts(cursor), let snapshot = await load(server),
              let places = await spatial.destinations(server: server) else { return nil }
        let index = Dictionary(uniqueKeysWithValues: places.map { ($0.id, $0) })
        let ns = HikingRouteAccess.namespace(server)
        let defaults = UserDefaults.standard
        let keywords = query.trimmingCharacters(in: .whitespacesAndNewlines)
        func matches(_ place: HikingDestination) -> Bool {
            keywords.isEmpty || place.name.localizedCaseInsensitiveContains(keywords)
                || place.aliases.contains { $0.localizedCaseInsensitiveContains(keywords) }
        }
        var hits = [HikingPublishedRoute]()
        for var route in snapshot {
            guard difficulty.isEmpty || route.difficulty == difficulty,
                  destination == nil || destination == route.destinationId,
                  maxDistance.map({ route.distanceM <= Double($0) }) ?? true,
                  maxDuration.map({ (route.estimatedDurationS ?? Int.max) <= $0 }) ?? true,
                  maxAscent.map({ (route.ascentM ?? .infinity) <= Double($0) }) ?? true else { continue }
            let place = route.destinationId.flatMap { index[$0] }
            guard route.destinationId == nil || place != nil, region.isEmpty || place?.regionCode == region,
                  keywords.isEmpty || route.title.localizedCaseInsensitiveContains(keywords) || place.map(matches) == true else { continue }
            if let center {
                guard let start = route.geometry?.startCoordinate else { continue }
                let distance = Self.distance(center, start)
                guard distance <= 20_000 else { continue }
                route.startDistanceM = distance
            }
            guard let id = UUID(uuidString: route.id), let version = UUID(uuidString: route.versionId),
                  !defaults.bool(forKey: HikingRouteAccess.key(routeID: id, namespace: ns)),
                  !defaults.bool(forKey: HikingRouteAccess.key(versionID: version, namespace: ns)) else { continue }
            route.destinationName = place?.name
            hits.append(route)
        }
        if center != nil { hits.sort { ($0.startDistanceM ?? 0) < ($1.startDistanceM ?? 0) } }
        let page = LocalPage.page(hits, cursor: cursor, limit: limit)
        guard includePlaces else {
            return HomeExplorePage(items: page.items, destinations: [], nextCursor: page.nextCursor)
        }
        let standalone = places.filter {
            $0.publishedRouteCount == 0 && (region.isEmpty || $0.regionCode == region) && matches($0)
        }
        let extra = LocalPage.page(standalone, cursor: cursor, limit: limit)
        let parents = Set(page.items.compactMap(\.destinationId))
        return HomeExplorePage(items: page.items, destinations: places.filter { parents.contains($0.id) } + extra.items,
                               nextCursor: page.nextCursor ?? extra.nextCursor)
    }

    // Same WGS84 spherical distance and radius as hiking_routes.geometry.
    private static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let rad = Double.pi / 180
        let x = sin((a.latitude - b.latitude) * rad / 2)
        let y = sin((a.longitude - b.longitude) * rad / 2)
        let h = x*x + cos(a.latitude * rad) * cos(b.latitude * rad) * y*y
        return 12_742_017.6 * asin(sqrt(min(1, h)))
    }
}
