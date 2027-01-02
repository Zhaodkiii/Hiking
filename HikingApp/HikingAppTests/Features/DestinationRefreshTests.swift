import XCTest
@testable import HikingApp

nonisolated final class DestinationRefreshTests: XCTestCase {
    private let server = URL(string: "https://destination.invalid")!

    @MainActor func testFavoritesBatchVisibleCardsAndKeepLoginScopesSeparate() async throws {
        let reads = FavoriteReads()
        let login = UUID()
        var calls: [[String]] = []
        let fetch: @MainActor ([String]) async throws -> Set<String> = { routes in
            calls.append(routes)
            return ["a"]
        }
        let tasks = ["a", "b", "a", "c"].map { id in
            Task { @MainActor in
                try await reads.read(.init(server: server, account: 8, generation: login, route: id), fetch: fetch)
            }
        }
        var results: [Bool] = []
        for task in tasks { results.append(try await task.value) }
        XCTAssertEqual(results, [true, false, true, false])
        XCTAssertEqual(calls.map { $0.sorted() }, [["a", "b", "c"]])
        let key = FavoriteReads.Key(server: server, account: 8, generation: login, route: "a")
        reads.store(false, for: key)
        let updated = try await reads.read(key, fetch: fetch)
        XCTAssertFalse(updated)
        XCTAssertEqual(calls.count, 1)
        _ = try await reads.read(.init(server: server, account: 8, generation: UUID(), route: "a"), fetch: fetch)
        XCTAssertEqual(calls.count, 2)
    }

    @MainActor func testToggleWinsOverPendingBatch() async throws {
        let reads = FavoriteReads()
        let key = FavoriteReads.Key(server: server, account: 9, generation: UUID(), route: "a")
        let result = try await reads.read(key) { _ in
            reads.store(true, for: key)
            return []
        }
        XCTAssertTrue(result)
    }

    @MainActor func testSharedCalendarExpiresAndInvalidatesOnMutation() async throws {
        let cache = PlazaCalendar()
        let login = UUID()
        let now = ContinuousClock.now
        func key(_ days: Int, _ generation: UUID) -> PlazaCalendar.Key {
            .init(server: server, account: 8, generation: generation, destination: "lake", day: "2027-01-02", days: days)
        }
        var calls = 0
        let fetch: @MainActor () async throws -> OutingData = {
            calls += 1
            await Task.yield()
            return OutingData(days: [], teams: [], people: [], routes: [])
        }
        let week = key(7, login)
        let first = Task { try await cache.read(week, now: now, fetch: fetch) }
        _ = try await cache.read(week, now: now, fetch: fetch)
        _ = try await first.value
        _ = try await cache.read(week, now: now.advanced(by: .seconds(44)), fetch: fetch)
        XCTAssertEqual(calls, 1)
        _ = try await cache.read(week, now: now.advanced(by: .seconds(45)), fetch: fetch)
        _ = try await cache.read(key(1, login), fetch: fetch)
        _ = try await cache.read(key(7, UUID()), fetch: fetch)
        XCTAssertEqual(calls, 4)
        cache.invalidate()
        _ = try await cache.read(week, fetch: fetch)
        XCTAssertEqual(calls, 5)
    }

    @MainActor func testLateCalendarCannotRestoreOldDataAfterAnEdit() async throws {
        let cache = PlazaCalendar()
        let key = PlazaCalendar.Key(server: server, account: nil, generation: UUID(),
                                    destination: "lake", day: "2027-01-02", days: 7)
        do {
            _ = try await cache.read(key) {
                cache.invalidate()
                return OutingData(days: [], teams: [], people: [], routes: [])
            }
            XCTFail("Invalidated response should be discarded")
        } catch is CancellationError {}
        var fetched = false
        _ = try await cache.read(key) {
            fetched = true
            return OutingData(days: [], teams: [], people: [], routes: [])
        }
        XCTAssertTrue(fetched)
    }
}
