import Foundation
import XCTest
@testable import HikingApp

nonisolated final class HikingPlanEditorTests: XCTestCase {
    @MainActor func testTeamNeedsOnlyDestinationAndDay() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for visibility in [HikingPlanVisibility.invite, .publicPlan] {
            var fields = HikingPlanDraft.Fields()
            fields.visibility = visibility
            fields.destinationID = UUID().uuidString
            fields.destinationName = "雨崩"
            fields.setSchedule(day: now.addingTimeInterval(86400), now: now)
            fields.fillTeamTitle()
            XCTAssertEqual(fields.title, (L10n.usesChinese ? "雨崩徒步计划" : "雨崩 Hiking Trip"))
            XCTAssertTrue(fields.itineraryErrors.isEmpty)
            XCTAssertTrue(fields.recruitmentErrors.isEmpty)
            XCTAssertFalse(fields.repairTeamSchedule(now: now))
        }
    }

    @MainActor func testBrokenTeamDraftRepairsDatesAndPreservesCustomName() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var fields = HikingPlanDraft.Fields()
        fields.visibility = .invite
        fields.title = "周末小分队"
        fields.destinationName = "雨崩"
        fields.destinationID = UUID().uuidString
        fields.setSchedule(day: now, now: now)
        fields.endsEta = now.addingTimeInterval(-86400)
        fields.fillTeamTitle()
        XCTAssertTrue(fields.repairTeamSchedule(now: now))
        XCTAssertEqual(fields.title, "周末小分队")
        XCTAssertTrue(fields.itineraryErrors.isEmpty)
        XCTAssertTrue((fields.signupEndsAt ?? .distantPast) > now)
    }

    @MainActor func testGuestDraftAndAccountDraftsStaySeparate() throws {
        let server = try XCTUnwrap(URL(string: "https://\(UUID().uuidString).example.test"))
        let guest = HikingPlanDraftStore(baseURL: server, accountID: nil, planID: nil)
        let account = HikingPlanDraftStore(baseURL: server, accountID: 1, planID: nil)
        let otherAccount = HikingPlanDraftStore(baseURL: server, accountID: 2, planID: nil)
        defer {
            try? guest.remove()
            try? account.remove()
        }
        var draft = HikingPlanDraft()
        draft.fields.publicMeetArea = "游客中心"
        try guest.save(draft)
        XCTAssertEqual(try guest.load(), draft)
        XCTAssertNil(try account.load())

        let accountDraft = HikingPlanDraft()
        try account.save(accountDraft)
        XCTAssertEqual(try account.load(), accountDraft)
        XCTAssertEqual(try guest.load(), draft)
        XCTAssertNil(try otherAccount.load())
    }

    @MainActor func testDraftPostsLocalOffsetAndExactMinorUnits() throws {
        var draft = HikingPlanDraft()
        draft.fields.visibility = .publicPlan
        draft.fields.startsAt = try XCTUnwrap(HikingPlanDate.parse("2027-01-16T00:00:00Z"))
        draft.fields.costLow = "120.05"
        draft.fields.costHigh = "200"
        draft.fields.routeVersionID = "6be59a8d-1da5-43e9-9efe-90cf6819c1bc"
        let fields = try payload(.init(draft: draft, isCreate: true))

        XCTAssertEqual(fields["starts_at"] as? String, "2027-01-16T08:00:00+08:00")
        XCTAssertEqual(fields["cost_low_minor"] as? Int, 12_005)
        XCTAssertEqual(fields["cost_high_minor"] as? Int, 20_000)
        XCTAssertEqual(fields["route_version_id"] as? String, draft.fields.routeVersionID)
        XCTAssertEqual(UUID(uuidString: try XCTUnwrap(fields["client_uuid"] as? String)), draft.clientUUID)
        XCTAssertNil(fields["revision"])
    }

    @MainActor func testClearingCoordinatesPreservesAddressAndSendsExplicitNulls() throws {
        var draft = HikingPlanDraft()
        draft.revision = 7
        draft.fields.meeting.address = "游客服务中心"
        let wire = try payload(.init(draft: draft, isCreate: false))
        let meeting = try XCTUnwrap(wire["meeting"] as? [String: Any])

        XCTAssertEqual(wire["revision"] as? Int, 7)
        XCTAssertEqual(meeting["address"] as? String, "游客服务中心")
        XCTAssertTrue(meeting["lon"] is NSNull)
        XCTAssertTrue(meeting["lat"] is NSNull)
        XCTAssertNil(wire["client_uuid"])
    }

    @MainActor func testSparsePlanDateDecodeSupportsBackendTimestampsAndDrafts() throws {
        let json = """
        {
          "id":"c80e754d-dc64-48bd-b4d7-8ec3e74ccf4e",
          "title":"","visibility":"private","lifecycle":"draft","join_state":"locked",
          "revision":1,"itinerary_revision":1,"starts_at":null,"route_available":false,"has_route":false,
          "server_time":"2027-01-16T08:00:00.123456+08:00","allowed_actions":["edit","publish"]
        }
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let plan = try decoder.decode(HikingPlan.self, from: Data(json.utf8))

        XCTAssertNil(plan.startsAt)
        XCTAssertNil(plan.actionDueAt)
        let expected = try XCTUnwrap(HikingPlanDate.parse("2027-01-16T00:00:00Z"))
        XCTAssertEqual(try XCTUnwrap(plan.serverTime).timeIntervalSince(expected), 0.123, accuracy: 0.001)
    }

    @MainActor func testPrivateTripCanMoveItsMeetingBeforeAnUnusedSignupDeadline() throws {
        var fields = HikingPlanDraft.Fields()
        fields.destinationID = UUID().uuidString
        fields.setSchedule()
        let meeting = try XCTUnwrap(fields.meetAt)
        fields.signupEndsAt = meeting.addingTimeInterval(900)
        XCTAssertTrue(fields.itineraryErrors.isEmpty)
        fields.visibility = .publicPlan
        XCTAssertTrue(fields.itineraryErrors.contains((L10n.usesChinese ? "报名截止时间应早于或等于集合时间。" : "Applications must close by meetup time.")))
    }

    @MainActor private func payload(_ request: HikingPlanEditRequest) throws -> [String: Any] {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(request)) as? [String: Any])
    }
}
