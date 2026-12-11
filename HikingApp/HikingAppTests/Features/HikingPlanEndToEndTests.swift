import CoreLocation
import Foundation
import XCTest
@testable import HikingApp

/// Opt-in integration on a dedicated Django fixture with two authenticated accounts.
nonisolated final class HikingPlanEndToEndTests: XCTestCase {
    private nonisolated final class LocationSource: CLLocationManager {
        override var authorizationStatus: CLAuthorizationStatus { .authorizedWhenInUse }
        override func startUpdatingLocation() {}
        override func stopUpdatingLocation() {}
    }

    @MainActor func testCreateApplyApproveAndRecordWithPinnedVersion() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let endpoint = env["HIKING_PLANS_E2E_URL"].flatMap(URL.init(string:)),
              let hostToken = env["HIKING_PLANS_E2E_ORGANIZER"],
              let memberToken = env["HIKING_PLANS_E2E_MEMBER"],
              let routeVersion = env["HIKING_PLANS_E2E_VERSION"]
        else { throw XCTSkip("需要配置隔离的同行验收服务与两个账号。") }

        let organizer = try await authorized(endpoint, token: hostToken)
        let member = try await authorized(endpoint, token: memberToken)
        let visitor = DestinationAPI(baseURL: endpoint, accountID: nil, tokens: organizer.tokens)
        let route = try await visitor.routeVersion(routeVersion)
        let place = try XCTUnwrap(route.destinationId)
        let meeting = Date.now.addingTimeInterval(3 * 86_400)
        var draft = HikingPlanDraft()
        draft.fields.title = "武功山模拟器验收计划"
        draft.fields.destinationID = place
        draft.fields.selectRoute(route)
        draft.fields.visibility = .publicPlan
        draft.fields.meetAt = meeting
        draft.fields.startsAt = meeting.addingTimeInterval(30 * 60)
        draft.fields.endsEta = meeting.addingTimeInterval(8 * 3600)
        draft.fields.signupEndsAt = meeting.addingTimeInterval(-86_400)
        draft.fields.minPeople = 2
        draft.fields.maxPeople = 2
        draft.fields.publicMeetArea = "游客中心附近"
        draft.fields.equipment = "徒步鞋"
        draft.fields.requirements = "带饮水"
        draft.fields.meeting = .init(lon: 114.17, lat: 27.45, address: "具体集合点仅成员可见")

        let key = UUID()
        let created = try await organizer.createPlan(.init(draft: draft, isCreate: true), key: key)
        let replay = try await organizer.createPlan(.init(draft: draft, isCreate: true), key: key)
        XCTAssertEqual(created.id, replay.id)
        let published = try await organizer.publishPlan(created.id, revision: created.revision, visibility: "public", key: UUID())
        XCTAssertEqual(published.lifecycle, "scheduled")
        let publicDetail = try await visitor.plan(published.id)
        XCTAssertNil(publicDetail.meeting)
        XCTAssertEqual(publicDetail.routeVersionId, route.versionId)
        try await member.applyForPlan(published.id, itineraryRevision: publicDetail.itineraryRevision,
                                      note: "模拟器报名", key: UUID().uuidString)
        do {
            _ = try await member.planBriefing(published.id)
            XCTFail("待审用户不能读取成员集合点。")
        } catch DestinationAPIError.http(404, _) {}

        let pending = try await organizer.planApplications(published.id, status: "pending", cursor: nil)
        let application = try XCTUnwrap(pending.items.first)
        let current = try await organizer.plan(published.id)
        try await organizer.decidePlanApplication(published.id, applicationID: application.id, decision: "approve",
                                                  revision: current.revision, reason: nil, key: UUID().uuidString)
        let approved = try await organizer.plan(published.id)
        try await organizer.changePlanState(published.id, action: "confirm", revision: approved.revision,
                                            reason: nil, key: UUID().uuidString)
        let briefing = try await member.planBriefing(published.id)
        XCTAssertEqual(briefing.meeting?.address, "具体集合点仅成员可见")
        XCTAssertEqual(briefing.lifecycle, "confirmed")

        let storeLocation = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: storeLocation) }
        let session = HikingRecordingSession(locationManager: LocationSource(), storeDirectory: storeLocation)
        let planID = try XCTUnwrap(UUID(uuidString: briefing.planId))
        let versionID = try XCTUnwrap(briefing.routeVersionId.flatMap(UUID.init(uuidString:)))
        let context = HikingPlanRecordingContext(planID: planID, versionID: versionID)
        XCTAssertTrue(session.prepareForPlan(context, route: route))
        session.start()
        session.pause()
        let reopened = HikingRecordingSession(locationManager: LocationSource(), storeDirectory: storeLocation)
        XCTAssertEqual(reopened.publishedReference?.versionId, route.versionId)
        let finished = try XCTUnwrap(reopened.finish())
        XCTAssertEqual(try reopened.store?.readPlanContext(for: finished.id), context)
        let last = try await organizer.plan(published.id)
        try await organizer.changePlanState(published.id, action: "cancel", revision: last.revision,
                                            reason: "完成验收", key: UUID().uuidString)
        let cancelled = try await member.plan(published.id)
        XCTAssertEqual(cancelled.lifecycle, "cancelled")
        await organizer.tokens.clearTokens()
        await member.tokens.clearTokens()
    }

    @MainActor private func authorized(_ endpoint: URL, token: String) async throws -> DestinationAPI {
        let claims = try JWTExpParser.parseClaims(token)
        let provider = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: endpoint,
                                         keychainService: "Hiking.PlansAcceptance.\(UUID().uuidString)")
        await provider.setTokens(.init(accessToken: token, refreshToken: "", expiresAt: claims.expDate, tokenType: "Bearer"))
        return DestinationAPI(baseURL: endpoint, accountID: claims.accountID, tokens: provider)
    }
}
