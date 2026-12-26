import Foundation

/// Cursor commits follow denial barriers and cache eviction. Replay after interruption is idempotent.
@MainActor
final class HikingCatalogSync {
    static let shared = HikingCatalogSync()

    struct Event: Decodable {
        struct Target: Decodable { let kind: String; let id: UUID }
        let target: Target
        let operation: String
        let visibilityRevision: Int64
    }

    struct Page: Decodable {
        let events: [Event]
        let nextCursor: String
        let hasMore: Bool
        let resetRequired: Bool
    }

    private struct Versions: Encodable { let versionIds: [UUID] }
    private struct Visibility: Decodable { let visibleVersionIds: [UUID] }
    private var running = Set<URL>()
    private var nextCheck = [URL:Date]()
    private var nextCatalogCheck = [URL:Date]()

    // Check room metadata periodically even without a route visibility event.
    func syncLocalCatalog(server: URL, force: Bool = false) async {
        guard !Task.isCancelled, force || nextCatalogCheck[server, default: .distantPast] <= Date() else { return }
        do {
            let changed = try await HikingPublicCatalog.shared.refresh(server: server)
            try Task.checkCancellation()
            nextCatalogCheck[server] = Date().addingTimeInterval(600)
            if changed { NotificationCenter.default.post(name: .hikingDiscoveryChanged, object: false) }
        } catch {
            nextCatalogCheck[server] = nil
        }
    }

    func refresh(api: DestinationAPI) async {
        let server = api.baseURL
        guard nextCheck[server, default:.distantPast] <= Date(),
              running.insert(server).inserted else { return }
        defer { running.remove(server) }
        let key = "hiking.catalog.cursor." + HikingRouteAccess.namespace(server)
        let defaults = UserDefaults.standard
        var cursor = defaults.string(forKey:key)
        let offline = HikingOfflineRouteStore.shared
        var shouldRecheck = cursor == nil || defaults.bool(forKey:key+".recheck")
        do {
            for _ in 0..<10 {
                let page: Page = try await api.send("resource-changes/", method:"GET",
                    query:["cursor":cursor,"limit":"100"], body:nil as String?, timeout:8)
                try Task.checkCancellation()
                guard !page.nextCursor.isEmpty else { throw DestinationAPIError.response }
                if page.resetRequired || page.events.contains(where: { $0.target.kind == "destination" || $0.operation == "restore" }) {
                    shouldRecheck = true
                }
                if shouldRecheck { defaults.set(true, forKey:key+".recheck") }
                try await apply(page, server:server)
                cursor = page.nextCursor
                defaults.set(page.nextCursor, forKey:key)
                if !page.hasMore { break }
            }
            if shouldRecheck {
                let installed = await offline.installedIdentifiers(server:server)
                try Task.checkCancellation()
                for start in stride(from:0, to:installed.count, by:100) {
                    let batch = installed[start..<min(start+100,installed.count)]
                    let ids = batch.map(\.versionID)
                    let response: Visibility = try await api.send("resource-changes/",method:"POST",
                                                                body:Versions(versionIds:ids),timeout:8)
                    try Task.checkCancellation()
                    let visible = Set(response.visibleVersionIds)
                    guard visible.isSubset(of:ids) else { throw DestinationAPIError.response }
                    for package in batch {
                        if visible.contains(package.versionID) {
                            offline.unblock(versionID:package.versionID,server:server)
                        } else {
                            offline.block(versionID:package.versionID,server:server)
                            revoke(package.versionID)
                            try await evictImages(route:package.routeID,server:server)
                        }
                    }
                }
                defaults.removeObject(forKey:key+".recheck")
            }
            nextCheck[server] = Date().addingTimeInterval(30)
        } catch {
            // Retry transient sync failures without blocking an offline start.
            if !Task.isCancelled { nextCheck[server] = Date().addingTimeInterval(10) }
        }
    }

    func apply(_ page: Page, server: URL) async throws {
        guard !page.events.isEmpty || page.resetRequired else { return }
        nextCatalogCheck[server] = nil
        if page.resetRequired || page.events.contains(where: { $0.operation == "deny" && $0.target.kind == "destination" }) {
            await HikingPublicCatalog.shared.clear(server: server)
        }
        var removed = page.resetRequired
        let defaults = UserDefaults.standard
        let namespace = HikingRouteAccess.namespace(server)
        for event in page.events {
            let id = event.target.id
            guard ["route","destination"].contains(event.target.kind),
                  ["deny","invalidate","restore"].contains(event.operation) else { throw DestinationAPIError.response }
            if event.operation == "deny" {
                removed = true
                if event.target.kind == "destination" {
                    NotificationCenter.default.post(name: .hikingDestinationAccessRevoked, object: id)
                }
            }
            guard event.target.kind == "route", event.operation != "invalidate" else { continue }
            let revisionKey = "hiking.catalog.access.\(namespace).\(id)"
            guard event.visibilityRevision > defaults.integer(forKey:revisionKey) else { continue }
            if event.operation == "deny" {
                HikingOfflineRouteStore.shared.block(routeID:id,server:server)
                revoke(id)
                try await evictImages(route:id,server:server)
            } else {
                HikingOfflineRouteStore.shared.unblock(routeID:id,server:server)
            }
            defaults.set(event.visibilityRevision,forKey:revisionKey)
        }
        if removed {
            HikingGeometryResources.shared.reset()
            let revoked = Set(page.events.filter { $0.operation == "deny" }.map { $0.target.id })
            try await HikingCache.shared.invalidate(revoked, category: .resource)
        }
        if page.resetRequired {
            try await invalidate(removed: true)
        } else {
            let targets = Set(page.events.map { $0.target.id })
            let affected = try await HikingCache.shared.invalidateAPI(targets)
            if affected || removed {
                HikingDiscoveryReader.shared.reset()
                NotificationCenter.default.post(name:.hikingDiscoveryChanged,object:removed)
            } else {
                HikingDiscoveryReader.shared.invalidateSearch()
            }
        }
    }

    private func revoke(_ id: UUID) {
        NotificationCenter.default.post(name:.hikingRouteAccessRevoked,object:id)
    }

    private func evictImages(route: UUID, server: URL) async throws {
        let group = HikingCacheKey.digest([server.absoluteString,"route",route.uuidString.lowercased()])
        try await HikingCache.shared.clear(.image,group:group)
        let derived = HikingCacheKey.digest([HikingRouteAccess.namespace(server), "public-route", route.uuidString])
        try await HikingCache.shared.clear(.resource, group: derived)
    }

    func published(server: URL) async {
        // A newly published route cannot occur in the previous page's dependency index.
        try? await invalidate(removed: false)
        Task { await syncLocalCatalog(server: server, force: true) }
    }

    func withdrawn(_ route: UUID, server: URL) async {
        HikingOfflineRouteStore.shared.block(routeID:route,server:server)
        revoke(route)
        Task { await syncLocalCatalog(server: server, force: true) }
        HikingGeometryResources.shared.reset()
        _ = try? await HikingCache.shared.invalidate([route], category: .resource)
        try? await evictImages(route:route,server:server)
        HikingDiscoveryReader.shared.reset()
        _ = try? await HikingCache.shared.invalidateAPI([route])
        NotificationCenter.default.post(name:.hikingDiscoveryChanged,object:true)
    }

    func invalidate(removed: Bool) async throws {
        HikingDiscoveryReader.shared.reset()
        try await HikingCache.shared.clear(.api)
        NotificationCenter.default.post(name:.hikingDiscoveryChanged,object:removed)
    }
}
