import Foundation
import MapKit
import XCTest
@testable import HikingApp

nonisolated final class HikingHomeItineraryTests: XCTestCase {
    @MainActor func testHomePriorityKeepsUrgentChangesBeforeMeetupAndDraft() throws {
        let summary = try sample([
            row("报名", status: "scheduled", application: "pending"),
            row("草稿", status: "draft"),
            row("集合", status: "confirmed", application: "accepted", actions: ["briefing"]),
            row("变更", status: "confirmed", application: "reconfirm", attention: "itinerary_changed"),
            row("取消", status: "cancelled", attention: "plan_cancelled"),
        ])
        let cards = HikingHomeItinerary.plans(in: summary, draft: nil, now: try XCTUnwrap(summary.serverTime), isCached: false)

        XCTAssertEqual(cards.map(\.id), ["变更", "取消", "集合", "报名", "草稿"])
        XCTAssertEqual(cards.map(\.status), ["行程待重新确认", "行程已取消", "即将集合", "报名待审核", "计划草稿"])
        XCTAssertEqual(cards.map(\.action), [.detail, .detail, .briefing, .detail, .edit])
    }

    @MainActor func testOfflineSummaryOmitsLiveClaimsAndExpiredAction() throws {
        let summary = try sample([
            row("待确认", status: "confirmed", application: "reconfirm", attention: "itinerary_changed"),
            row("集合", status: "confirmed", application: "accepted", actions: ["briefing"]),
            row("等待", status: "scheduled", application: "accepted"),
            row("报名", status: "scheduled", application: "pending"),
        ])
        let now = try XCTUnwrap(summary.serverTime).addingTimeInterval(7_200)
        let cards = HikingHomeItinerary.plans(in: summary, draft: nil, now: now, isCached: true)

        XCTAssertEqual(cards.map(\.status), ["我的行程", "成行状态待更新", "报名状态待更新"])
        XCTAssertFalse(cards.contains(where: \.isUrgent))
    }

    @MainActor func testHomeDeduplicatesServerAndLocalDraft() throws {
        let local = HikingPlanDraft()
        var remote = row("保存的草稿", status: "draft")
        remote["client_uuid"] = local.clientUUID.uuidString.lowercased()
        let summary = try sample([remote])
        let cards = HikingHomeItinerary.plans(in: summary, draft: local,
                                              now: try XCTUnwrap(summary.serverTime), isCached: false)

        XCTAssertEqual(cards.map(\.id), ["保存的草稿"])
    }

    @MainActor func testOfflineRecordVisibilityDoesNotEnableSync() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let recording = HikingRecordingSession(storeDirectory: directory)
        let store = try XCTUnwrap(recording.store)
        let sync = HikingActivityCloudSync()

        sync.bind(nil, recording: recording, offlineOwner: 55)
        XCTAssertTrue(store.isCloudVisible(to: 55))
        XCTAssertFalse(store.isCloudVisible(to: 56))
        XCTAssertFalse(sync.isEnabled)
        XCTAssertNil(sync.accountID)

        sync.bind(nil, recording: recording)
        XCTAssertFalse(store.isCloudVisible(to: 55))
    }

    @MainActor private func sample(_ items: [[String: Any]]) throws -> HikingHomePlanSummary {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(HikingHomePlanSummary.self, from: JSONSerialization.data(withJSONObject: [
            "server_time": "2026-12-11T03:00:00Z", "items": items,
        ]))
    }

    @MainActor private func row(_ id: String, status: String, application: String? = nil,
                                attention: String? = nil, actions: [String] = []) -> [String: Any] {
        var data: [String: Any] = [
            "id": id, "title": id, "visibility": "public", "lifecycle": status, "join_state": "open",
            "revision": 1, "itinerary_revision": 1, "allowed_actions": actions,
            "action_due_at": "2026-12-11T04:30:00Z",
        ]
        if status != "draft" {
            data["meet_at"] = "2026-12-11T07:00:00Z"
            data["starts_at"] = "2026-12-11T08:00:00Z"
        }
        data["application_status"] = application
        data["home_attention"] = attention
        return data
    }
}

nonisolated final class HikingHomeDistanceTests: XCTestCase {
    @MainActor func testDistanceBandsCoverBoundariesOnce() {
        let values: [(Double, HomeDistance)] = [
            (0, .short), (5000, .short), (5000.1, .medium),
            (10000, .medium), (10000.1, .long)
        ]
        for (meters, band) in values {
            XCTAssertEqual(HomeDistance.allCases.filter { $0.includes(meters) }, [.all, band])
        }
    }
}

nonisolated final class HikingHomeGroupTests: XCTestCase {
    @MainActor func testMissingPlacesDoNotMergeIndependentRoutes() throws {
        let json = """
        [
          {"id":"a","versionId":"1","versionNo":1,"title":"同名","difficulty":"easy","coverage":"complete","distanceM":500},
          {"id":"b","versionId":"2","versionNo":1,"title":"同名","difficulty":"easy","coverage":"complete","distanceM":800,"destinationId":"a"},
          {"id":"c","versionId":"3","versionNo":1,"title":"同名","difficulty":"easy","coverage":"complete","distanceM":900},
          {"id":"d","versionId":"4","versionNo":1,"title":"同名","difficulty":"easy","coverage":"complete","distanceM":1000,"destinationId":"a"}
        ]
        """
        let routes = try JSONDecoder().decode([HikingPublishedRoute].self, from: Data(json.utf8))
        let results = HomeRouteResults(routes: routes, area: nil)
        XCTAssertEqual(results.filtered(.all).map(\.id), ["a", "b", "c", "d"])
        XCTAssertEqual(results.filtered(.short, order: .longest).map(\.id), ["d", "c", "b", "a"])
        XCTAssertNil(routes.first?.homeStart)
    }

    @MainActor func testMapAreaUsesRouteStartAndRespectsDistance() throws {
        let json = """
        [
          {"id":"a","versionId":"1","versionNo":1,"title":"A","difficulty":"easy","coverage":"complete","distanceM":5600,"geometry":{"type":"LineString","coordinates":[[117,31],[117.1,31.1]]}},
          {"id":"b","versionId":"2","versionNo":1,"title":"B","difficulty":"easy","coverage":"complete","distanceM":800,"geometry":{"type":"LineString","coordinates":[[115,27],[115.1,27.1]]}}
        ]
        """
        let routes = try JSONDecoder().decode([HikingPublishedRoute].self, from: Data(json.utf8))
        let point = MKMapPoint(try XCTUnwrap(routes.first?.homeStart))
        let results = HomeRouteResults(routes: routes, area: MKMapRect(origin: point, size: .init(width: 1, height: 1)).insetBy(dx: -20, dy: -20))
        XCTAssertEqual(results.filtered(.medium).map(\.id), ["a"])
        XCTAssertTrue(results.filtered(.short).isEmpty)
        let overview = HomeRouteMarker.make(routes, unitsPerPoint: 100_000, selected: "b")
        XCTAssertEqual(overview.count, 1)
        XCTAssertEqual(overview.first?.count, 2)
        XCTAssertEqual(overview.first?.id, "b")
        XCTAssertEqual(HomeRouteMarker.make(routes, unitsPerPoint: 1, selected: nil).count, 2)
    }
}
