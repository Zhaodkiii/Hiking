import XCTest
@testable import HikingApp

nonisolated final class OutingCalendarTests: XCTestCase {
    @MainActor func testMondayFirstAndBoundaryDays() throws {
        let calendar = OutingClock.calendar
        let day = try XCTUnwrap(OutingClock.wire.date(from: "2027-01-01"))
        let monday = try XCTUnwrap(calendar.dateInterval(of: .weekOfYear, for: day)?.start)
        XCTAssertEqual(OutingClock.wire.string(from: monday), "2026-12-28")
        XCTAssertEqual(OutingClock.wire.string(from: OutingClock.add(6, to: monday)), "2027-01-03")
        XCTAssertEqual(OutingClock.clock.string(from: OutingClock.time("06:30:00")), "06:30")
        let instant = try XCTUnwrap(HikingPlanDate.parse("2026-12-31T16:15:00Z"))
        XCTAssertEqual(OutingClock.wire.string(from: instant), "2027-01-01")
    }

    @MainActor func testAuthenticatedOutings() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let endpoint = env["HIKING_OUTING_TEST_URL"].flatMap(URL.init(string:)),
              let placeID = env["HIKING_OUTING_TEST_PLACE"],
              let a = env["HIKING_OUTING_TEST_A"], let b = env["HIKING_OUTING_TEST_B"] else {
            throw XCTSkip("需要隔离的同行日历服务、地点与两个测试账号")
        }
        func client(_ token: String) async throws -> DestinationAPI {
            let claims = try JWTExpParser.parseClaims(token)
            let provider = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: endpoint,
                                             keychainService: "Hiking.OutingsTest.\(UUID().uuidString)")
            await provider.setTokens(.init(accessToken: token, refreshToken: "", expiresAt: claims.expDate, tokenType: "Bearer"))
            return DestinationAPI(baseURL: endpoint, accountID: claims.accountID, tokens: provider)
        }
        let host = try await client(a)
        let member = try await client(b)
        let place = OutingPlace(id: placeID, name: "测试地点")
        let date = OutingClock.add(3, to: OutingClock.today)
        let day = OutingClock.wire.string(from: date)
        let registration = OutingRequest(destinationId: placeID, day: day, departure: "07:00", note: "测试",
                                         visible: true, invites: true)
        let result = try await member.outing("solo", registration)
        let list = try await host.outingCalendar(place, date)
        let person = try XCTUnwrap(list.people.first)
        XCTAssertEqual(person.id, result.id)
        let contact = try await host.outing("contact", .init(id: person.id))
        let direct: ChatRoom = try await ChatAPI(api: host).post("direct/", body: ChatDirectInput(contactToken: contact.token))
        XCTAssertEqual(direct.type, "direct")
        try await host.outing("invite", .init(id: person.id, revision: person.revision))
        let inbox = try await member.outingInbox()
        let item = try XCTUnwrap(inbox.invitations.first)
        let accepted = try await member.outing("accept", .init(id: item.id))
        let planID = try XCTUnwrap(accepted.planId)
        let team = try await member.plan(planID)
        XCTAssertTrue(team.canStartPersonalRecording)
        let room: ChatRoom = try await ChatAPI(api: member).get("teams/\(planID)/room/")
        XCTAssertEqual(room.team?.members.count, 2)
        let briefing = try await member.planBriefing(planID)
        XCTAssertEqual(briefing.lifecycle, "confirmed")
        let after = try await host.outingCalendar(place, date)
        XCTAssertEqual(after.days.first?.count, 2)
        XCTAssertEqual(after.teams.first?.id, planID)
        XCTAssertTrue(after.people.isEmpty)
        try await member.changePlanApplication(planID, action: "withdraw", itineraryRevision: team.itineraryRevision,
                                               keepSolo: true, key: UUID().uuidString)
        let mine = try await member.outingInbox()
        let solo = try XCTUnwrap(mine.people.first)
        XCTAssertFalse(solo.visible)
        var edit = registration
        edit.id = solo.id
        edit.revision = solo.revision
        edit.day = OutingClock.wire.string(from: OutingClock.add(1, to: date))
        try await member.outing("solo", edit)
        try await member.outing("cancel", .init(id: solo.id, revision: solo.revision+1))
        let published = try await host.outing("team", .init(destinationId: placeID, day: edit.day, departure: "06:30",
                                                            title: "周末徒步", area: "游客中心", capacity: 6, listed: true, review: true))
        let publicID = try XCTUnwrap(published.planId)
        let open = try await member.plan(publicID)
        try await member.applyForPlan(publicID, itineraryRevision: open.itineraryRevision, note: "", key: UUID().uuidString)
        let pending = try await host.planApplications(publicID, status: "pending", cursor: nil)
        let application = try XCTUnwrap(pending.items.first)
        let latest = try await host.plan(publicID)
        try await host.decidePlanApplication(publicID, applicationID: application.id, decision: "approve",
                                             revision: latest.revision, reason: nil, key: UUID().uuidString)
        let approved = try await member.plan(publicID)
        XCTAssertEqual(approved.applicationStatus, "accepted")
        await host.tokens.clearTokens()
        await member.tokens.clearTokens()
    }
}
