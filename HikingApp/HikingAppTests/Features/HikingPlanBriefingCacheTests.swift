import Foundation
import XCTest
@testable import HikingApp

nonisolated final class HikingPlanBriefingCacheTests: XCTestCase {
    @MainActor func testBriefingCacheIsAccountAndServerScopedAndExpires() throws {
        let workspace = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let server = try XCTUnwrap(URL(string: "https://hiking.example"))
        let otherServer = try XCTUnwrap(URL(string: "https://hiking-preview.example"))
        let first = HikingPlanBriefingCache(server: server, accountID: 1, workspace: workspace)
        let second = HikingPlanBriefingCache(server: server, accountID: 2, workspace: workspace)
        let preview = HikingPlanBriefingCache(server: otherServer, accountID: 1, workspace: workspace)
        let fixture = """
        {
            "plan_id": "563E6C56-67F3-4DDB-BDFC-0935C667D751",
            "revision": 4,
            "itinerary_revision": 2, "route_available": false, "has_route": false,
            "meeting": {"address": "北门集合点","lon": 114.18,"lat": 27.46},
            "restricted_diff": {"meeting": {"from": {"address": "南门"}, "to": {"address": "北门集合点"}}}
        }
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let briefing = try decoder.decode(HikingPlanMemberBriefing.self, from: Data(fixture.utf8))
        let now = Date.now
        try first.save(briefing, title: "武功山徒步", startAllowed: true, now: now)
        try preview.save(briefing, title: "预览组队", startAllowed: false, now: now)

        let stored = first.load(briefing.planId.lowercased(), now: now)
        XCTAssertEqual(stored?.briefing.meeting?.address, "北门集合点")
        XCTAssertEqual(stored?.briefing.restrictedDiff?.meeting?.from?.address, "南门")
        XCTAssertEqual(stored?.startAllowed, true)
        XCTAssertNil(second.load(briefing.planId, now: now))
        XCTAssertEqual(preview.load(briefing.planId, now: now)?.title, "预览组队")

        XCTAssertNil(first.load(briefing.planId, now: now.addingTimeInterval(12 * 3600 + 1)))
        XCTAssertNil(first.load(briefing.planId, now: now))
        XCTAssertEqual(preview.load(briefing.planId, now: now)?.startAllowed, false)
        preview.clear()
        XCTAssertNil(preview.load(briefing.planId, now: now))
    }
}
