import Foundation

/// Destination and route headers read the same calendar before filtering by route.
@MainActor @Observable
final class PlazaCalendar {
    static let shared = PlazaCalendar()

    struct Key: Hashable {
        let server: URL
        let account: Int64?
        let generation: UUID
        let destination: String
        let day: String
        let days: Int
    }

    private(set) var revision = UUID()
    @ObservationIgnored private var recent: [Key: (data: OutingData, until: ContinuousClock.Instant)] = [:]
    @ObservationIgnored private var pending: [Key: Task<OutingData, Error>] = [:]

    func invalidate() {
        revision = UUID()
        recent.removeAll()
        for task in pending.values { task.cancel() }
        pending.removeAll()
    }

    func calendar(api: DestinationAPI, place: OutingPlace, start: Date, days: Int) async throws -> OutingData {
        let generation = await api.tokens.sessionGeneration()
        let key = Key(server: api.baseURL, account: api.accountID, generation: generation,
                      destination: place.id, day: OutingClock.wire.string(from: start), days: days)
        let data = try await read(key) {
            try await api.outingCalendar(place, start, days: days, plaza: true)
        }
        guard await api.tokens.sessionGeneration() == generation else { throw CancellationError() }
        return data
    }

    func read(_ key: Key, now: ContinuousClock.Instant = .now,
              fetch: @escaping @MainActor () async throws -> OutingData) async throws -> OutingData {
        try Task.checkCancellation()
        if let hit = recent[key], hit.until > now { return hit.data }
        let version = revision
        let task = pending[key] ?? Task { try await fetch() }
        pending[key] = task
        defer { if pending[key] == task { pending[key] = nil } }
        let data = try await task.value
        guard version == revision else { throw CancellationError() }
        if pending[key] == task {
            recent = recent.filter { $0.value.until > now }
            recent[key] = (data, now.advanced(by: .seconds(45)))
        }
        try Task.checkCancellation()
        return data
    }
}
