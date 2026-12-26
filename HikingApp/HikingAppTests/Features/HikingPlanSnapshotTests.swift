import Foundation
import XCTest
@testable import HikingApp

nonisolated final class HikingPlanSnapshotTests: XCTestCase {
    @MainActor private func fixture(_ revision: Int) throws -> HikingPlan {
        let json = """
        {"id":"98bc6a65-ccf3-4e20-82a5-6b7ff735ac21","title":"出发","lifecycle":"scheduled",
        "joinState":"open","revision":\(revision),"itineraryRevision":1,"visibility":"public",
        "allowedActions":["apply"],"hasRoute":false,"routeAvailable":false,"startsAt":"2027-01-02T09:00:00Z","routePreviewLines":[[[117,31],[117.1,31]]]}
        """
        return try JSONDecoder().decode(HikingPlan.self, from: Data(json.utf8))
    }

    @MainActor func testPreviewPrecedesNetworkAndIsScopedAndRevocable() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try XCTUnwrap(URL(string: "https://example.org"))
        let snapshot = HikingPlanSnapshot(server: server, accountID: 1, key: ["mine", "joined"], workspace: root)
        let other = HikingPlanSnapshot(server: server, accountID: 2, key: ["mine", "joined"], workspace: root)
        let first = try fixture(1)
        let second = try fixture(2)
        _ = try await snapshot.refresh(preview: { _ in XCTFail() }, request: { first }, items: { [$0] })
        _ = try await other.refresh(preview: { _ in XCTFail() }, request: { first }, items: { [$0] })
        var displayed = false
        let refreshed = try await snapshot.refresh { saved in
            XCTAssertEqual(saved.items.first?.revision, 1)
            XCTAssertEqual(saved.items.first?.routePreviewLines, first.routePreviewLines)
            XCTAssertEqual(saved.items.first?.startsAt, first.startsAt)
            displayed = true
        } request: {
            XCTAssertTrue(displayed)
            return second
        } items: { [$0] }
        XCTAssertEqual(refreshed.revision, 2)
        await snapshot.clear()
        _ = try await snapshot.refresh(preview: { _ in XCTFail() }, request: { second }, items: { [$0] })
        var otherRevision: Int?
        _ = try await other.refresh(preview: { otherRevision = $0.items.first?.revision },
                                    request: { second }, items: { [$0] })
        XCTAssertEqual(otherRevision, 1)
        await snapshot.clear()
        await other.clear()
    }

    @MainActor func testInFlightReadCannotRepopulateAfterMutation() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try XCTUnwrap(URL(string: "https://example.org"))
        let snapshot = HikingPlanSnapshot(server: server, accountID: 5, key: ["mine"], workspace: root)
        let item = try fixture(1)
        do {
            _ = try await snapshot.refresh(preview: { _ in XCTFail() }, request: {
                await snapshot.clear()
                return item
            }, items: { [$0] })
            XCTFail("Invalidated refresh returned stale data")
        } catch is CancellationError {}
        _ = try await snapshot.refresh(preview: { _ in XCTFail() }, request: { item }, items: { [$0] })
        await snapshot.clear()
    }
}

extension HikingPlanSnapshotTests {
    @MainActor func testPlanBindsOnlyPinnedAndAvailablePreview() throws {
        let id = UUID().uuidString
        let version = UUID().uuidString
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func plan(available: Bool) throws -> HikingPlan {
            let json = """
            {"id":"\(UUID())","title":"徒步","lifecycle":"scheduled","join_state":"open","visibility":"public",
             "allowed_actions":[],"revision":1,"itinerary_revision":1,
             "route_id":"\(id)","route_version_id":"\(version)","has_route":true,"route_available":\(available),
             "route_preview_lines":[[[117,31],[117.01,31]]]}
            """
            return try decoder.decode(HikingPlan.self, from: Data(json.utf8))
        }
        func preview(_ versionID: String) throws -> HikingPublishedRoute {
            let json = """
            {"id":"\(id)","version_id":"\(versionID)","version_no":1,"title":"山路",
             "distance_m":900,"coverage":"complete","difficulty":"easy"}
            """
            return try decoder.decode(HikingPublishedRoute.self, from: Data(json.utf8))
        }
        let current = try plan(available: true)
        XCTAssertNil(current.matchingPreview(nil))
        XCTAssertEqual(current.routePreviewLines?.first?.count, 2)
        XCTAssertEqual(try current.matchingPreview(preview(version))?.versionId, version)
        XCTAssertNil(try current.matchingPreview(preview(UUID().uuidString)))
        XCTAssertNil(try plan(available: false).matchingPreview(preview(version)))
    }
}

extension HikingPlanSnapshotTests {
    @MainActor func testUnavailableReferenceCannotBeMistakenForAnUnplannedRoute() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func read(hasRoute: Bool) throws -> HikingPlan {
            let json = """
            {"id":"\(UUID())","title":"徒步","lifecycle":"confirmed","join_state":"open","visibility":"public",
             "allowed_actions":["briefing"],"revision":1,"itinerary_revision":1,
             "has_route":\(hasRoute),"route_version_id":null,"route_available":false}
            """
            return try decoder.decode(HikingPlan.self, from: Data(json.utf8))
        }
        let withdrawn = try read(hasRoute: true)
        XCTAssertTrue(withdrawn.routeUnavailable)
        XCTAssertFalse(withdrawn.canStartPersonalRecording)
        let unplanned = try read(hasRoute: false)
        XCTAssertFalse(unplanned.routeUnavailable)
        XCTAssertTrue(unplanned.canStartPersonalRecording)
    }
}
