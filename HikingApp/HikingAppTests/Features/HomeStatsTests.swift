import SwiftUI
import XCTest
@testable import HikingApp

nonisolated final class HomeStatsTests: XCTestCase {
    @MainActor private func api(account: Int64? = nil) -> DestinationAPI {
        let base = URL(string: "https://example.invalid")!
        let tokens = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: base,
                                       keychainService: "Hiking.HomeStatsTests")
        return DestinationAPI(baseURL: base, accountID: account, tokens: tokens)
    }

    @MainActor func testCoalescingScopeAndNegativeCache() async {
        let reader = HomeStatsReader()
        let scope = HomeStatsReader.Scope(api())
        let a = HomeStatsReader.Key(scope: scope, card: .init(kind: "destination", id: "a"))
        let b = HomeStatsReader.Key(scope: scope, card: .init(kind: "route", id: "b"))
        var batches: [[HomeCardID]] = []
        let fetch: HomeStatsReader.Fetch = { cards in
            batches.append(cards)
            try await Task.sleep(for: .milliseconds(100))
            return [HomeCardStats(kind: "destination", id: "a", rating: nil, ratingCount: 0,
                                  liveCount: 0, activityCount: 0, difficulties: nil,
                                  minDistanceM: nil, maxDistanceM: nil)]
        }
        let first = Task { await reader.read(a, fetch: fetch) }
        let second = Task { await reader.read(b, fetch: fetch) }
        try? await Task.sleep(for: .milliseconds(90))
        let duplicate = await reader.read(a, fetch: fetch)
        let value = await first.value
        let absent = await second.value
        XCTAssertEqual(value?.liveCount, 0)
        XCTAssertEqual(duplicate?.card, a.card)
        XCTAssertNil(absent)
        _ = await reader.read(b, fetch: fetch)
        _ = await reader.read(a, fetch: fetch)
        XCTAssertEqual(batches.map(Set.init), [Set([a.card, b.card])])
        let other = HomeStatsReader.Key(scope: .init(api(account: 2)), card: a.card)
        _ = await reader.read(other, fetch: fetch)
        if let value {
            _ = reader.apply(.init(rating: 4, ratingCount: 1, newActivity: false), to: value, scope: scope)
        }
        let updated = await reader.read(a, fetch: fetch)
        XCTAssertEqual(updated?.rating, 4)
        XCTAssertEqual(batches.count, 2)
    }

    @MainActor func testCancelledPendingReadDoesNotSend() async throws {
        let reader = HomeStatsReader()
        let key = HomeStatsReader.Key(scope: .init(api()), card: .init(kind: "route", id: "a"))
        let request = Task { await reader.read(key) { _ in XCTFail("disappeared"); return [] } }
        await Task.yield()
        request.cancel()
        _ = await request.value
        try await Task.sleep(for: .milliseconds(120))
    }

    @MainActor func testFailureBackoff() async {
        let reader = HomeStatsReader()
        let key = HomeStatsReader.Key(scope: .init(api()), card: .init(kind: "route", id: "a"))
        var attempts = 0
        for _ in 0..<3 {
            _ = await reader.read(key) { _ in
                attempts += 1
                throw URLError(.timedOut)
            }
        }
        XCTAssertEqual(attempts, 1)
    }

    @MainActor func testMountedOffscreenAndHiddenCardsDoNotRequest() async throws {
        let api = api()
        let cards = (0..<8).map { _ in HomeCardID(kind: "destination", id: UUID().uuidString) }
        var batches: [[HomeCardID]] = []
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        func panel(_ stop: HomePanelStop, enabled: Bool) -> some View {
            HikingHomePanel(stop: .constant(stop)) { _ in Color.clear } header: {
                Text("搜索").frame(height: 70)
            } results: {
                VStack(spacing: 0) {
                    ForEach(cards, id: \.self) { card in
                        Color.green.frame(height: 420)
                            .modifier(HomeStatsVisibility(api: api, card: card, enabled: true,
                                stats: .constant(nil), fetch: { batch in batches.append(batch); return [] }))
                    }
                }.environment(\.homeStatsEnabled, enabled)
            }
        }
        let host = UIHostingController(rootView: panel(.list, enabled: false))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(batches.isEmpty)
        host.rootView = panel(.list, enabled: true)
        try await Task.sleep(for: .milliseconds(90))
        host.rootView = panel(.list, enabled: false)
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertTrue(batches.isEmpty)
        host.rootView = panel(.preview, enabled: true)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(batches.count, 1)
        XCTAssertEqual(batches.first, [cards[0]])
        host.rootView = panel(.list, enabled: true)
        try await Task.sleep(for: .milliseconds(700))
        let loaded = batches.flatMap { $0 }
        XCTAssertEqual(loaded.count, Set(loaded).count)
        XCTAssertTrue(loaded.contains(cards[1]))
        XCTAssertFalse(loaded.contains(cards[7]))
        host.rootView = panel(.preview, enabled: true)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(batches.flatMap { $0 }, loaded)
    }
}
