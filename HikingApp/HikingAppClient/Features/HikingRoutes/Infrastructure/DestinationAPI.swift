import CoreLocation
import Foundation
import SwiftUI

@MainActor
struct DestinationAPI {
    let baseURL: URL
    let accountID: Int64?
    let tokens: AuthTokenProvider
    var cloudAllowed: @MainActor @Sendable () -> Bool = { true }

    private struct Empty: Encodable {}
    private struct Capabilities: Decodable { let allowedActions: [String] }

    func regions(cursor: String? = nil, query: String? = nil) async throws -> HikingPage<HikingRegion> {
        try await get("regions/", query: ["cursor": cursor, "q": query])
    }

    func destinations(query: String = "", region: String = "", cursor: String? = nil,
                      onCache: ((Date?) -> Void)? = nil) async throws -> HikingPage<HikingDestination> {
        return try await get("destinations/", query: ["q": query, "region": region, "cursor": cursor], onCache: onCache)
    }

    func destination(_ id: String, exactBoundary: Bool = false, onCache: ((Date?) -> Void)? = nil) async throws -> HikingDestination {
        var place: HikingDestination
        let local = await HikingLocalSpatial.shared.destination(server: baseURL, id: id)
        if HikingDiscoveryReader.intent == .localOnly, let local {
            place = local
        } else {
            place = try await get("destinations/\(id)/", onCache: onCache)
            if let local, local.id == place.id, local.boundaryObject?.sha256 == place.boundaryObject?.sha256 {
                place.geometry = local.geometry
            }
        }
        if exactBoundary, place.boundaryObject != nil && place.geometry == nil {
            HikingDiscoveryReader.preview?(place, .now)
            place.geometry = try? await HikingBoundaryLoader.shared.load(place, api: self)
            try Task.checkCancellation()
        }
        return place
    }

    func forecast(_ id: String) async throws -> [HikingForecastDay] {
        try await get("destinations/\(id)/forecast/")
    }

    func routes(destination id: String, relation: PlaceRelation? = nil, gallery: Bool = false, difficulty: String = "", maxDistance: Int? = nil, maxDuration: Int? = nil, maxAscent: Int? = nil,
                cursor: String? = nil, onCache: ((Date?) -> Void)? = nil) async throws -> HikingPage<HikingPublishedRoute> {
        return try await get("destinations/\(id)/routes/", query: [
            "gallery": gallery ? "true" : nil, "relation": relation?.rawValue, "difficulty": difficulty, "max_distance_m": maxDistance.map(String.init),
            "max_duration_s": maxDuration.map(String.init), "max_ascent_m": maxAscent.map(String.init), "cursor": cursor
        ], onCache: onCache)
    }

    func window(_ window: HomeWindow, region: String, cursor: String?,
                onCache: @escaping (Date?) -> Void) async throws -> HomeWindowPage {
        var query = window.query
        query["region"] = region
        query["cursor"] = cursor
        let page: HomeWindowPage = try await get("map-window/", query: query, onCache: onCache)
        guard cursor == nil else { return page }
        let details = page.detailQueries(in: window)
        guard !details.isEmpty else { return page }

        // Never render a centroid as a destination, or preview a partial tile as the whole map.
        let places = await HikingDiscoveryReader.$preview.withValue(nil) {
            await withTaskGroup(of: [HikingDestination].self) { group in
                for tile in details {
                    group.addTask { [self] in
                        var params = tile
                        params["region"] = region
                        let result: HomeWindowPage? = try? await get("map-window/", query: params)
                        return result?.destinations ?? []
                    }
                }
                var byID: [String: HikingDestination] = [:]
                for await batch in group {
                    for place in batch { byID[place.id] = place }
                }
                return byID.values.sorted { $0.id < $1.id }
            }
        }
        try Task.checkCancellation()
        guard !places.isEmpty else { throw DestinationAPIError.response }
        return HomeWindowPage(items: [], destinations: window.layer == "places" ? places : [],
                              markers: places, nextCursor: nil, clusters: nil)
    }

    func explore(query: String, region: String, cursor: String?,
                 onCache: @escaping (Date?) -> Void) async throws -> HomeExplorePage {
        return try await get("routes/", query: ["q": query, "region": region, "limit": "20",
                                         "explore": "true",
                                         "cursor": cursor], onCache: onCache)
    }

    func homeRoutes(query: String = "", region: String = "", limit: Int = 8, cursor: String? = nil,
                    onCache: ((Date?) -> Void)? = nil) async throws -> HikingPage<HikingPublishedRoute> {
        return try await get("routes/", query: ["q": query, "region": region, "limit": String(limit), "cursor": cursor], onCache: onCache)
    }

    func nearbyRoutes(center: CLLocationCoordinate2D, difficulty: String = "", maxDistance: Int?, maxDuration: Int?,
                      maxAscent: Int?, cursor: String?, onCache: ((Date?) -> Void)? = nil) async throws -> HikingPage<HikingPublishedRoute> {
        return try await get("routes/nearby/", query: [
            "lon": String(center.longitude), "lat": String(center.latitude), "radius_m": "20000", "difficulty": difficulty,
            "max_distance_m": maxDistance.map(String.init), "max_duration_s": maxDuration.map(String.init),
            "max_ascent_m": maxAscent.map(String.init), "cursor": cursor
        ], onCache: onCache)
    }

    func routeMetadata(routeID: String? = nil, versionID: String? = nil, number: Int? = nil,
                               onCache: ((Date?) -> Void)? = nil) async throws -> HikingPublishedRoute {
        let path: String
        if let versionID, let id = UUID(uuidString: versionID) {
            guard !HikingRouteAccess.isBlocked(versionID: id, server: baseURL) else { throw DestinationAPIError.http(410, nil) }
            path = "route-versions/\(versionID)/"
        } else if let routeID, let id = UUID(uuidString: routeID) {
            guard !HikingRouteAccess.isBlocked(routeID: id, server: baseURL) else { throw DestinationAPIError.http(410, nil) }
            path = "routes/\(routeID)/" + (number.map { "versions/\($0)/" } ?? "")
        } else {
            throw DestinationAPIError.response
        }
        try Task.checkCancellation()
        let route: HikingPublishedRoute = try await get(path, onCache: onCache)
        guard let key = HikingOfflineRouteKey(route: route),
              routeID == nil || routeID?.lowercased() == route.id.lowercased(),
              versionID == nil || versionID?.lowercased() == route.versionId.lowercased(),
              number == nil || number == key.versionNo else { throw DestinationAPIError.response }
        guard !HikingRouteAccess.isBlocked(routeID: key.routeID, server: baseURL),
              !HikingRouteAccess.isBlocked(versionID: key.versionID, server: baseURL) else {
            throw DestinationAPIError.http(410, nil)
        }
        return route
    }

    func routeGeometry(_ route: HikingPublishedRoute) async throws -> HikingPublishedRoute {
        try await HikingGeometryResources.shared.route(route, api: self)
    }

    func routePreview(versionID: String) async -> HikingPublishedRoute? {
        return try? await routeMetadata(versionID: versionID)
    }

    func routePreview(routeID: String) async -> HikingPublishedRoute? {
        return try? await routeMetadata(routeID: routeID)
    }

    func routeVersion(_ id: String, onCache: ((Date?) -> Void)? = nil) async throws -> HikingPublishedRoute {
        try await routeGeometry(routeMetadata(versionID: id, onCache: onCache))
    }

    func routeVersion(routeID: String, number: Int) async throws -> HikingPublishedRoute {
        try await routeGeometry(routeMetadata(routeID: routeID, number: number))
    }

    // A pinned version can remain installed after it leaves the current public catalog.
    func routeForFollowing(versionID: String) async throws -> HikingPublishedRoute {
        guard let id = UUID(uuidString: versionID) else { throw DestinationAPIError.response }
        let preview = await HikingDiscoveryReader.$intent.withValue(.localOnly) {
            await routePreview(versionID: versionID)
        }
        try Task.checkCancellation()
        let route: HikingPublishedRoute
        if let preview, preview.geometryObject != nil {
            route = try await routeGeometry(preview)
        } else if let package = HikingOfflineRouteStore.shared.packages(server: baseURL).first(where: { $0.id.versionID == id }),
                  let content = try? await HikingOfflineRouteStore.shared.open(package) {
            route = try await routeGeometry(content.route)
        } else {
            route = try await routeVersion(versionID)
        }
        try Task.checkCancellation()
        guard UUID(uuidString: route.versionId) == id, route.geometryObject == nil,
              route.geometry?.hasValidReferenceGeometry == true else { throw DestinationAPIError.response }
        return route
    }

    func candidates(segments: [[CLLocationCoordinate2D]]) async throws -> HikingDestinationCandidates {
        let coordinates = segments.map { $0.map { [$0.longitude, $0.latitude] } }
        if coordinates.allSatisfy({ $0.isEmpty }) { return .init(items: [], suggestedDestinationId: nil) }
        let spatial = HikingLocalSpatial.shared
        if await spatial.tokens(server: baseURL) == nil {
            guard HikingDiscoveryReader.intent != .localOnly else { throw URLError(.notConnectedToInternet) }
            try await HikingPublicCatalog.shared.ensurePlaces(server: baseURL)
        }
        guard let needed = await spatial.pending(server: baseURL, segments: coordinates) else {
            throw DestinationAPIError.response
        }
        try await HikingBoundaryLoader.shared.prepare(needed, api: self)
        try Task.checkCancellation()
        guard let local = await spatial.candidates(server: baseURL, segments: coordinates) else {
            throw DestinationAPIError.response
        }
        return local
    }

    func submit(_ fields: HikingDestinationFields) async throws -> HikingDestinationProposal {
        try await send("destinations/", method: "POST", body: fields, authenticated: true)
    }

    func capabilities() async throws -> [String] {
        let value: Capabilities = try await get("hiking-capabilities/", admin: true)
        return value.allowedActions
    }

    func managementRegions(cursor: String? = nil) async throws -> HikingPage<HikingRegion> {
        try await get("hiking-regions/", query: ["cursor": cursor], admin: true)
    }

    func manageDestinations(query: String = "", region: String = "", status: String = "", hasBoundary: Bool? = nil,
                            cursor: String? = nil) async throws -> HikingPage<HikingDestination> {
        try await get("destinations/", query: ["q": query, "region": region, "status": status, "cursor": cursor,
                                               "has_boundary": hasBoundary.map { $0 ? "true" : "false" }], admin: true)
    }

    func manageDestination(_ id: String) async throws -> HikingDestination {
        try await get("destinations/\(id)/", admin: true)
    }

    func create(_ fields: HikingDestinationFields) async throws -> HikingDestination {
        try await send("destinations/", method: "POST", body: fields, admin: true)
    }

    func saveProfile(_ fields: HikingDestinationFields, id: String, expectedRevision: Int) async throws -> HikingDestination {
        struct Body: Encodable {
            let expectedRevision: Int
            let fields: HikingDestinationFields
            func encode(to encoder: Encoder) throws {
                try fields.encode(to: encoder)
                var container = encoder.container(keyedBy: Keys.self)
                try container.encode(expectedRevision, forKey: .expectedRevision)
            }
            enum Keys: String, CodingKey { case expectedRevision }
        }
        return try await send("destinations/\(id)/draft/", method: "PATCH",
                              body: Body(expectedRevision: expectedRevision, fields: fields), admin: true)
    }

    func saveBoundary(_ fields: HikingDestinationFields, id: String, revision: Int) async throws -> HikingDestination {
        struct Body: Encodable {
            let draftRevision: Int
            let geometry: HikingGeometry?
            let quality: String
            let sourceKind: String
            let sourceRef: String?
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(draftRevision, forKey: .draftRevision)
                try c.encode(geometry, forKey: .geometry)
                try c.encode(quality, forKey: .quality)
                try c.encode(sourceKind, forKey: .sourceKind)
                try c.encodeIfPresent(sourceRef, forKey: .sourceRef)
            }
            enum CodingKeys: String, CodingKey { case draftRevision, geometry, quality, sourceKind, sourceRef }
        }
        let body = Body(draftRevision: revision, geometry: fields.geometry, quality: fields.quality ?? "approximate",
                        sourceKind: fields.sourceKind ?? "manual", sourceRef: fields.sourceRef)
        return try await send("destinations/\(id)/boundary-draft/", method: "PUT", body: body, admin: true)
    }

    func preview(_ id: String, revision: Int) async throws -> HikingBoundaryPreview {
        struct Body: Encodable { let draftRevision: Int }
        return try await send("destinations/\(id)/preview/", method: "POST",
                              body: Body(draftRevision: revision), admin: true)
    }

    func publish(_ id: String, preview: HikingBoundaryPreview, reason: String, key: String) async throws -> HikingDestination {
        struct Body: Encodable { let previewId: String; let draftRevision: Int; let baseRevision: Int; let reason: String }
        let body = Body(previewId: preview.previewId, draftRevision: preview.draftRevision,
                        baseRevision: preview.baseRevision, reason: reason)
        return try await send("destinations/\(id)/publish/", method: "POST", body: body, admin: true, key: key)
    }

    func adminRoutes(_ id: String, group: String, status: String = "", cursor: String? = nil) async throws -> HikingPage<HikingPublishedRoute> {
        try await get("destinations/\(id)/routes/", query: ["group": group, "status": status, "cursor": cursor], admin: true)
    }

    func history(_ id: String, cursor: String? = nil) async throws -> HikingPage<HikingBoundaryHistory> {
        try await get("destinations/\(id)/boundary-history/", query: ["cursor": cursor], admin: true)
    }

    func restore(_ id: String, version: String, revision: Int, reason: String) async throws -> HikingDestination {
        struct Body: Encodable { let boundaryRevisionId: String; let expectedRevision: Int; let reason: String }
        return try await send("destinations/\(id)/restore-draft/", method: "POST",
                              body: Body(boundaryRevisionId: version, expectedRevision: revision, reason: reason), admin: true)
    }

    func changeVisibility(_ destination: HikingDestination, mergeInto target: String?, reason: String) async throws -> HikingDestination {
        struct Body: Encodable { let expectedRevision: Int; let reason: String; let targetDestinationId: String? }
        let action = target == nil ? "hide" : "merge"
        return try await send("destinations/\(destination.id)/\(action)/", method: "POST",
                              body: Body(expectedRevision: destination.revision, reason: reason, targetDestinationId: target), admin: true)
    }

    func publishRoute(_ input: HikingManagedRouteInput, key: String) async throws -> HikingPublishedRoute {
        try await send("routes/", method: "POST", body: input, admin: true, key: key)
    }

    func reassign(_ route: HikingPublishedRoute, destination: String, reason: String) async throws -> HikingPublishedRoute {
        struct Body: Encodable { let destinationId: String; let versionId: String; let reason: String }
        return try await send("routes/\(route.id)/reassign/", method: "POST",
                              body: Body(destinationId: destination, versionId: route.versionId, reason: reason), admin: true)
    }

    private func get<Value: Decodable>(_ path: String, query: [String: String?] = [:], admin: Bool = false,
                                       onCache: ((Date?) -> Void)? = nil) async throws -> Value {
        try await send(path, method: "GET", query: query, body: nil as Empty?, admin: admin, onCache: onCache)
    }

    func send<Body: Encodable, Value: Decodable>(_ path: String, method: String, query: [String: String?] = [:],
        body: Body?, admin: Bool = false, authenticated: Bool = false, key: String = UUID().uuidString,
        noContent: Value? = nil, timeout: TimeInterval = 15,
        avatar: Bool = false, ifMatch: String? = nil,
        onCache: ((Date?) -> Void)? = nil) async throws -> Value {
        let requestID = UUID()
        let diagnose = path.hasPrefix("map-chat/") && path != "map-chat/client-diagnostics/"
        if HikingDiscoveryReader.intent == .localOnly,
           admin || authenticated || avatar || method != "GET" ||
            DiscoveryPolicy(path: path, search: (query["q"] ?? nil)?.isEmpty == false) == nil {
            if diagnose { ChatDiagnostics.shared.record(.localOnly, api: self, id: requestID) }
            throw URLError(.notConnectedToInternet)
        }
        let prefix = avatar ? "api/v1/accounts/me/avatar/" : admin ? "api/admin/v1/" : "api/v1/hiking/"
        let cleanURL = baseURL.appending(path: prefix + path)
        guard var components = URLComponents(url: cleanURL, resolvingAgainstBaseURL: false) else {
            throw DestinationAPIError.response
        }
        let items = query.compactMap { name, value in
            value.flatMap { $0.isEmpty ? nil : URLQueryItem(name: name, value: $0) }
        }
        if !items.isEmpty { components.queryItems = items.sorted { $0.name < $1.name } }
        guard let url = components.url else { throw DestinationAPIError.response }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue(requestID.uuidString, forHTTPHeaderField: "X-Request-ID")
        if path.hasPrefix("map-chat/") {
            if method != "GET" { request.setValue(key, forHTTPHeaderField: "Idempotency-Key") }
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            request.httpBody = try encoder.encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(key, forHTTPHeaderField: "Idempotency-Key")
        }

        if method == "GET", path == "route-publications/by-key/" {
            request.setValue(key, forHTTPHeaderField: "Idempotency-Key")
        }
        if let ifMatch { request.setValue(ifMatch, forHTTPHeaderField: "If-Match") }
        if avatar && method != "GET" { request.setValue(key, forHTTPHeaderField: "Idempotency-Key") }
        let needsToken = avatar || admin || authenticated
        let generation = needsToken ? await tokens.sessionGeneration() : nil
        if diagnose && !cloudAllowed() {
            ChatDiagnostics.shared.record(.cloudWait, api: self, id: requestID)
            throw URLError(.notConnectedToInternet)
        }
        if needsToken { request.setValue(try await authorization(generation), forHTTPHeaderField: "Authorization") }
        let anonymousRead = !needsToken && method == "GET"
        let policy = DiscoveryPolicy(path: path, search: items.contains { $0.name == "q" })
        if anonymousRead, let policy {
            return try await HikingDiscoveryReader.shared.read(request, policy: policy, owner: accountID,
                                                               onCache: onCache, decode: decode)
        }
        func transmit(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            do {
                let response = try await URLSessionNetworkTransport().send(request)
                return (response.data, response.httpResponse)
            } catch SupportNetworkError.transport(let error) {
                if diagnose && error.code != .cancelled {
                    ChatDiagnostics.shared.record(.network, api: self, code: error.code.rawValue, id: requestID)
                }
                throw error
            }
        }
        var (data, raw) = try await transmit(request)
        if let generation, raw.statusCode == 401 {
            try await tokens.handleUnauthorized(data: data, generation: generation,
                header: request.value(forHTTPHeaderField: "Authorization"), canRetry: true)
            request.setValue(try await authorization(generation), forHTTPHeaderField: "Authorization")
            (data, raw) = try await transmit(request)
            if raw.statusCode == 401 {
                try await tokens.handleUnauthorized(data: data, generation: generation, header: nil, canRetry: false)
            }
        }
        if needsToken { _ = try await authorization(generation) }
        let response = raw
        guard (200..<300).contains(response.statusCode) else {
            let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let details = envelope?["data"] as? [String: Any]
            if let message = details?["message"] as? String,
               envelope?["msg"] as? String == "INVALID_GEOMETRY" {
                let edges = (details?["edges"] as? [[String: Int]] ?? []).compactMap { edge in
                    edge["ring_index"] == 0 ? edge["edge_index"] : nil
                }
                throw DestinationAPIError.geometry(message, edges)
            }
            let text: String?
            if let message = envelope?["msg"] as? String {
                text = message
            } else if let fields = envelope?["msg"] as? [String: [String]] {
                text = fields.keys.sorted().flatMap { fields[$0] ?? [] }.joined(separator: " ")
            } else {
                text = nil
            }
            if diagnose {
                ChatDiagnostics.shared.record(text == "SESSION_CONFLICT" ? .conflict : .service,
                    api: self, code: response.statusCode, id: requestID)
            }
            throw DestinationAPIError.http(response.statusCode, text)
        }
        if response.statusCode == 204, let noContent { return noContent }
        do { return try decode(data) }
        catch {
            if diagnose { ChatDiagnostics.shared.record(.response, api: self, id: requestID) }
            throw error
        }
    }

    private func decode<Value: Decodable>(_ data: Data) throws -> Value {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let result = try decoder.decode(BackendWrappedResponse<Value>.self, from: data)
        guard result.code == 0 else { throw DestinationAPIError.response }
        return result.data
    }

    func authorization(_ generation: UUID?) async throws -> String {
        guard cloudAllowed() else { throw URLError(.notConnectedToInternet) }
        guard let accountID else { throw DestinationAPIError.signIn }
        let header = try await tokens.authorizationHeaderValue(for: generation)
        guard let access = header.split(separator: " ").last,
              try JWTExpParser.parseClaims(String(access)).accountID == accountID else {
            throw DestinationAPIError.signIn
        }
        return header
    }
}

extension DestinationAPI {
    func favorites(cursor: String? = nil) async throws -> HikingPage<HikingRouteFavorite> {
        try await send("me/favorites/", method: "GET", query: ["cursor": cursor],
                       body: nil as Empty?, authenticated: true)
    }

    private func favoriteKey(_ routeID: String) async throws -> FavoriteReads.Key {
        guard let accountID else { throw DestinationAPIError.signIn }
        return .init(server: baseURL, account: accountID, generation: await tokens.sessionGeneration(),
                     route: routeID.lowercased())
    }

    func isFavorite(_ routeID: String) async throws -> Bool {
        let key = try await favoriteKey(routeID)
        let value = try await FavoriteReads.shared.read(key) { routes in
            guard await tokens.sessionGeneration() == key.generation else { throw CancellationError() }
            return try await favoriteIDs(routes)
        }
        try Task.checkCancellation()
        guard await tokens.sessionGeneration() == key.generation else { throw CancellationError() }
        return value
    }

    private func favoriteIDs(_ routes: [String]) async throws -> Set<String> {
        struct Batch: Encodable { let routeIds: [String] }
        struct Result: Decodable { let favoriteIds: [String] }
        struct Status: Decodable { let isFavorite: Bool }
        if routes.count > 1 {
            do {
                let result: Result = try await send("me/favorites/statuses/", method: "POST",
                                                    body: Batch(routeIds: routes), authenticated: true)
                return Set(result.favoriteIds.map { $0.lowercased() })
            } catch DestinationAPIError.http(let status, _) where status == 404 || status == 405 {
                // Older servers only support the per-route read.
            }
        }
        var saved = Set<String>()
        for route in routes {
            let status: Status = try await send("me/favorites/\(route)/", method: "GET",
                                                body: nil as Empty?, authenticated: true)
            if status.isFavorite { saved.insert(route) }
        }
        return saved
    }

    func setFavorite(_ favorite: Bool, routeID: String) async throws {
        let key = try await favoriteKey(routeID)
        let _: EmptyResult = try await send("me/favorites/\(routeID)/", method: favorite ? "PUT" : "DELETE",
                                            body: Empty(), authenticated: true, noContent: EmptyResult())
        guard await tokens.sessionGeneration() == key.generation else { throw CancellationError() }
        FavoriteReads.shared.store(favorite, for: key)
        NotificationCenter.default.post(name: .routeFavoriteChanged, object: key)
    }

    func offlineManifest(routeID: String, version: Int) async throws -> HikingOfflineManifestLink {
        try await get("routes/\(routeID)/versions/\(version)/offline-manifest/")
    }

    func offlineFileLinks(versionID: String, fileIDs: [UUID]) async throws -> [HikingOfflineFileLink] {
        guard let version = UUID(uuidString: versionID), (1...50).contains(fileIDs.count),
              Set(fileIDs).count == fileIDs.count else { throw DestinationAPIError.response }
        struct Body: Encodable { let fileIds: [UUID] }
        struct Result: Decodable { let files: [HikingOfflineFileLink] }
        let result: Result = try await send("route-versions/\(version.uuidString.lowercased())/file-links/", method: "POST",
                                            body: Body(fileIds: fileIDs))
        return result.files
    }

    private struct EmptyResult: Decodable {}
}

enum DestinationAPIError: LocalizedError {
    case signIn, response, http(Int, String?), geometry(String, [Int])
    var errorDescription: String? {
        switch self {
        case .signIn: L10n.ui("请登录后重试。")
        case .response: L10n.ui("无法读取服务器返回的数据。")
        case .geometry(let message, _): message
        case .http(401, _), .http(403, _): L10n.ui("当前账户没有此操作权限，请重新核对账户。")
        case .http(409, let text):
            text.map { L10n.ui("资料或线路已更新。{1}", "\($0)") } ?? L10n.ui("资料已更新，请重新读取后再操作。")
        case .http(let status, let text): text ?? L10n.ui("暂时无法完成操作（{1}）。", "\(status)")
        }
    }
}

private struct DestinationAPIKey: EnvironmentKey {
    static let defaultValue: DestinationAPI? = nil
}

extension EnvironmentValues {
    var destinationAPI: DestinationAPI? {
        get { self[DestinationAPIKey.self] }
        set { self[DestinationAPIKey.self] = newValue }
    }
}

/// Several independent SwiftUI cards can present the same route at once.
@MainActor
final class FavoriteReads {
    static let shared = FavoriteReads()
    struct Key: Hashable {
        let server: URL
        let account: Int64
        let generation: UUID
        let route: String
    }
    private struct Scope: Hashable {
        let server: URL
        let account: Int64
        let generation: UUID
    }

    private final class Batch {
        var routes: [String] = []
        var task: Task<Set<String>, Error>?
    }

    private var pending: [Key: Task<Set<String>, Error>] = [:]
    private var collecting: [Scope: Batch] = [:]
    private var recent: [Key: (value: Bool, until: ContinuousClock.Instant)] = [:]

    func read(_ key: Key, fetch: @escaping @MainActor ([String]) async throws -> Set<String>) async throws -> Bool {
        if let hit = recent[key], hit.until > .now { return hit.value }
        let task = pending[key] ?? enqueue(key, fetch: fetch)
        pending[key] = task
        defer { if pending[key] == task { pending[key] = nil } }
        let saved = try await task.value
        let value = saved.contains(key.route)
        // A completed toggle wins over an older read still in flight.
        if pending[key] == task { store(value, for: key) }
        return recent[key]?.value ?? value
    }

    private func enqueue(_ key: Key, fetch: @escaping @MainActor ([String]) async throws -> Set<String>) -> Task<Set<String>, Error> {
        let scope = Scope(server: key.server, account: key.account, generation: key.generation)
        let batch = collecting[scope] ?? Batch()
        batch.routes.append(key.route)
        if batch.routes.count == 50 { collecting[scope] = nil }
        if let task = batch.task { return task }
        collecting[scope] = batch
        let task = Task {
            // Collect the cards mounted together in one frame.
            try await Task.sleep(for: .milliseconds(16))
            if self.collecting[scope] === batch { self.collecting[scope] = nil }
            return try await fetch(batch.routes)
        }
        batch.task = task
        return task
    }

    func store(_ value: Bool, for key: Key) {
        pending[key] = nil
        recent = recent.filter { $0.value.until > .now }
        recent[key] = (value, .now.advanced(by: .seconds(30)))
    }
}

extension Notification.Name {
    static let routeFavoriteChanged = Notification.Name("hiking.routeFavoriteChanged")
}
