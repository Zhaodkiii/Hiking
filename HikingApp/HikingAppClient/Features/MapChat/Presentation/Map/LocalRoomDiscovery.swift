import Foundation

extension DestinationAPI {
    /// Local queries keep coordinates on device. Only visible IDs go to the
    /// account-specific preview endpoint. Opening a room still checks live access.
    func discoverRooms(_ query: [String: String], automatic: Bool = false,
                       preview: ((ChatDiscoveryPage) -> Void)? = nil) async throws -> ChatDiscoveryPage {
        let cursor = query["cursor"]
        guard LocalPage.accepts(cursor) else { throw DestinationAPIError.http(409, nil) }
        let spatial = HikingLocalSpatial.shared
        let online = HikingDiscoveryReader.intent != .localOnly && cloudAllowed()
        if online {
            try await HikingPublicCatalog.shared.ensurePlaces(server: baseURL)
        } else if await spatial.tokens(server: baseURL) == nil {
            throw URLError(.notConnectedToInternet)
        }
        try Task.checkCancellation()
        func page(_ matches: [ChatDiscovery]) -> ChatDiscoveryPage {
            let local = LocalPage.page(matches, cursor: cursor)
            return ChatDiscoveryPage(items: local.items, nextCursor: local.nextCursor, serverTime: Date.now.ISO8601Format())
        }
        guard let rooms = await spatial.rooms(server: baseURL, query: query) else {
            throw DestinationAPIError.response
        }
        var local = page(rooms)
        if let pending = await spatial.pending(server: baseURL, query: query), !pending.isEmpty {
            if !local.items.isEmpty { preview?(local) }
            // A missing boundary may still be on disk. Without it a place can
            // appear nearby, but never qualifies for automatic entry.
            _ = await HikingDiscoveryReader.$intent.withValue(online ? HikingDiscoveryReader.intent : .localOnly) {
                try? await HikingBoundaryLoader.shared.prepare(pending, api: self)
            }
            try Task.checkCancellation()
            if let precise = await spatial.rooms(server: baseURL, query: query) { local = page(precise) }
        }
        guard online, !automatic, !local.items.isEmpty, accountID != nil else { return local }
        preview?(local)
        do {
            let latest: ChatDiscoveryPage = try await send("spatial-catalog/rooms/", method: "GET",
                query: ["ids": local.items.map(\.roomId).joined(separator: ",")],
                body: nil as String?, authenticated: true, timeout: 6)
            try Task.checkCancellation()
            return local.mergingAvailability(latest)
        } catch {
            try Task.checkCancellation()
            if case DestinationAPIError.http(let status, _) = error, [401, 403].contains(status) { throw error }
            return local
        }
    }
}

extension ChatDiscoveryPage {
    nonisolated func mergingAvailability(_ response: ChatDiscoveryPage) -> ChatDiscoveryPage {
        let live = Dictionary(response.items.map { ($0.roomId, $0) }, uniquingKeysWith: { _, latest in latest })
        let merged = items.compactMap { place -> ChatDiscovery? in
            guard var current = live[place.roomId], current.destinationId == place.destinationId else { return nil }
            current.match = place.match == "inside" && current.boundaryRevision != place.boundaryRevision
                ? "nearby" : place.match
            current.distanceM = place.distanceM
            return current
        }
        return ChatDiscoveryPage(items: merged, nextCursor: nextCursor, serverTime: response.serverTime)
    }
}
