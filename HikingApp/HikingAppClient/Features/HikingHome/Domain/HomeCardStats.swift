import Foundation

nonisolated struct HomeCardID: Codable, Hashable, Sendable {
    let kind: String
    let id: String
}

nonisolated struct HomeCardStats: Decodable, Sendable {
    let kind: String
    let id: String
    var rating: Double?
    var ratingCount: Int
    let liveCount: Int
    var activityCount: Int
    let difficulties: [String]?
    let minDistanceM: Double?
    let maxDistanceM: Double?
    var card: HomeCardID { .init(kind: kind, id: id) }
}

nonisolated struct HomeRatingResult: Decodable {
    let rating: Double
    let ratingCount: Int
    let newActivity: Bool
}

extension DestinationAPI {
    func homeStats(_ cards: [HomeCardID]) async throws -> [HomeCardStats] {
        struct Body: Encodable { let cards: [HomeCardID] }
        struct Result: Decodable { let items: [HomeCardStats] }
        let result: Result = try await send("home-cards/", method: "POST", body: Body(cards: cards),
                                            authenticated: accountID != nil, timeout: 8)
        return result.items
    }

    func rateHomeCard(_ card: HomeCardID, stars: Int) async throws -> HomeRatingResult {
        struct Vote: Encodable { let kind: String; let id: String; let stars: Int }
        return try await send("me/home-rating/", method: "PUT",
            body: Vote(kind: card.kind, id: card.id, stars: stars), authenticated: true)
    }
}

/// Per server and viewer. Re-entering a visible row is the only expiry check; no polling.
@MainActor final class HomeStatsReader {
    static let shared = HomeStatsReader()
    struct Scope: Hashable {
        let server: URL
        let account: Int64?
        init(_ api: DestinationAPI) { server = api.baseURL; account = api.accountID }
    }
    struct Key: Hashable { let scope: Scope; let card: HomeCardID }
    typealias Fetch = @MainActor ([HomeCardID]) async throws -> [HomeCardStats]
    private struct Entry {
        let value: HomeCardStats?
        let until: ContinuousClock.Instant
    }
    private var cache: [Key: Entry] = [:]
    private var pending: [Scope: Set<HomeCardID>] = [:]
    private var waiting: [Key: [UUID: CheckedContinuation<HomeCardStats?, Never>]] = [:]

    func read(_ key: Key, fetch: @escaping Fetch) async -> HomeCardStats? {
        guard !Task.isCancelled else { return nil }
        if let hit = cache[key], hit.until > .now { return hit.value }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let first = waiting[key] == nil
                waiting[key, default: [:]][id] = continuation
                guard first else { return }
                let scheduled = pending[key.scope] != nil
                pending[key.scope, default: []].insert(key.card)
                if !scheduled {
                    Task {
                        try? await Task.sleep(for: .milliseconds(60))
                        await flush(key.scope, fetch: fetch)
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in
                self.waiting[key]?.removeValue(forKey: id)?.resume(returning: nil)
                // Leave dispatched requests joinable even if their first view disappears.
                if self.waiting[key]?.isEmpty == true, self.pending[key.scope]?.remove(key.card) != nil {
                    self.waiting.removeValue(forKey: key)
                }
            }
        }
    }

    private func flush(_ scope: Scope, fetch: Fetch) async {
        var cards = pending.removeValue(forKey: scope) ?? []
        while !cards.isEmpty {
            let batch = Array(cards.prefix(20))
            cards.subtract(batch)
            let rows = try? await fetch(batch)
            for card in batch {
                let key = Key(scope: scope, card: card)
                let value = rows?.first { $0.card == card }
                let ttl = rows == nil ? 30 : (card.kind == "destination" ? 120 : 300)
                if cache.count >= 512 {
                    cache = cache.filter { $0.value.until > .now }
                    if cache.count >= 512, let oldest = cache.min(by: { $0.value.until < $1.value.until }) {
                        cache.removeValue(forKey: oldest.key)
                    }
                }
                cache[key] = Entry(value: value, until: .now.advanced(by: .seconds(ttl)))
                if let waiters = waiting.removeValue(forKey: key) {
                    for waiter in waiters.values { waiter.resume(returning: value) }
                }
            }
        }
    }

    func apply(_ vote: HomeRatingResult, to original: HomeCardStats, scope: Scope) -> HomeCardStats {
        let key = Key(scope: scope, card: original.card)
        var updated = original
        updated.rating = vote.rating
        updated.ratingCount = vote.ratingCount
        if vote.newActivity { updated.activityCount += 1 }
        if let entry = cache[key] {
            cache[key] = Entry(value: updated, until: entry.until)
        }
        return updated
    }
}
