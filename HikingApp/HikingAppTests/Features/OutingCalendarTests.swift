import XCTest
import SwiftUI
@testable import HikingApp

nonisolated final class OutingCalendarTests: XCTestCase {
    @MainActor func testRosterDefaultTab() {
        XCTAssertTrue(OutingRoster.showSingles(teamCount: 0, hasTeam: false, registered: false))
        XCTAssertTrue(OutingRoster.showSingles(teamCount: 2, hasTeam: false, registered: true))
        XCTAssertFalse(OutingRoster.showSingles(teamCount: 2, hasTeam: false, registered: false))
        XCTAssertFalse(OutingRoster.showSingles(teamCount: 0, hasTeam: true, registered: false))
    }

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

    @MainActor func testOnlyActiveCreatedTeamsEnableTab() throws {
        let now = try XCTUnwrap(HikingPlanDate.parse("2027-01-02T08:00:00Z"))
        func plan(_ state: String, role: String = "organizer", visibility: String = "public") throws -> HikingPlan {
            let json = """
            {"id":"\(state)","title":"出发","lifecycle":"\(state)","role":"\(role)","visibility":"\(visibility)",
             "joinState":"open","revision":1,"itineraryRevision":1,"allowedActions":[],"hasRoute":false,
             "routeAvailable":false,"meetAt":"2027-01-02T09:00:00Z","endsEta":"2027-01-02T11:00:00Z"}
            """
            return try JSONDecoder().decode(HikingPlan.self, from: Data(json.utf8))
        }
        let excluded = try [plan("scheduled", role: "member"), plan("confirmed", visibility: "private"),
                            plan("draft"), plan("cancelled"), plan("completed"), plan("expired")]
        XCTAssertTrue(TeamSchedule.activeCreatedTeams(excluded, now: now).isEmpty)
        let owned = try [plan("scheduled"), plan("confirmed", visibility: "invite")]
        XCTAssertEqual(TeamSchedule.activeCreatedTeams(owned, now: now).count, 2)
        XCTAssertEqual(TeamSchedule.activeCreatedTeams(owned, now: now.addingTimeInterval(3600)).map(\.id), ["confirmed"])
        XCTAssertTrue(TeamSchedule.activeCreatedTeams(owned, now: now.addingTimeInterval(10800)).isEmpty)
    }

    @MainActor func testTeamWeekend() throws {
        let now = try XCTUnwrap(OutingClock.wire.date(from: "2026-12-31"))
        let filter = TeamSchedule.filters(weekend: true, now: now)
        XCTAssertEqual(OutingClock.wire.string(from: try XCTUnwrap(filter.from)), "2027-01-02")
        XCTAssertEqual(OutingClock.wire.string(from: try XCTUnwrap(filter.until)), "2027-01-04")
        let sunday = OutingClock.add(3, to: now).addingTimeInterval(36000)
        XCTAssertEqual(TeamSchedule.filters(weekend: true, now: sunday).from, sunday)
        XCTAssertNil(TeamSchedule.filters(weekend: false, now: sunday).until)
    }

    @MainActor func testAuthenticatedOutings() async throws {
        let folder = URL.documentsDirectory.appendingPathComponent("HK27")
        let env = ProcessInfo.processInfo.environment
        var local: [String: Any] = [:]
        #if targetEnvironment(simulator)
        if let data = try? Data(contentsOf: folder.appendingPathComponent("info")) {
            local = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        }
        #endif
        func credential(_ name: String) -> String? {
            try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
        }
        let isolated = !local.isEmpty
        guard let endpoint = (isolated ? "http://127.0.0.1:18947" : env["HIKING_OUTING_TEST_URL"]).flatMap(URL.init(string:)),
              let placeID = isolated ? local["destination"] as? String : env["HIKING_OUTING_TEST_PLACE"],
              let a = isolated ? credential("token") : env["HIKING_OUTING_TEST_A"],
              let b = isolated ? credential("peer-token") : env["HIKING_OUTING_TEST_B"] else {
            throw XCTSkip("需要隔离的同行日历服务、地点与两个测试账号")
        }
        func client(_ token: String) async throws -> DestinationAPI {
            let claims = try JWTExpParser.parseClaims(token)
            let provider = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: endpoint,
                                             keychainService: "Hiking.OutingsTest.\(UUID().uuidString)")
            await provider.setTokens(.init(accessToken: token, refreshToken: "", expiresAt: claims.expDate, tokenType: "Bearer"))
            return DestinationAPI(baseURL: endpoint, accountID: claims.accountID ?? local[token == a ? "account" : "peer_account"] as? Int64, tokens: provider)
        }
        let host = try await client(a)
        let member = try await client(b)
        let place = OutingPlace(id: placeID, name: "武功山")
        let date = OutingClock.add(3, to: OutingClock.today)
        let day = OutingClock.wire.string(from: date)
        // The private conversation remains the only room, even without a departure time.
        let pairDate = OutingClock.add(5, to: OutingClock.today)
        let pairDay = OutingClock.wire.string(from: pairDate)
        let publicTrip = OutingRequest(destinationId: placeID, day: pairDay, visible: true, invites: true)
        let registrationID = try await member.outing("solo", publicTrip)
        let before = try await host.outingCalendar(place, pairDate)
        let target = try XCTUnwrap(before.people.first)
        XCTAssertEqual(target.id, registrationID.id)
        let link = try await host.outing("contact", .init(id: target.id))
        let chat: ChatRoom = try await ChatAPI(api: host).post("direct/", body: ChatDirectInput(contactToken: link.token))
        let context = try await host.outingContext(chat.id, target: target.id)
        XCTAssertEqual(context.target?.id, target.id)
        let sent = try await host.outing("invite", .init(id: target.id, revision: target.revision, roomId: chat.id))
        let received = try await member.outingContext(chat.id, target: nil)
        let card = try XCTUnwrap(received.cards.first)
        XCTAssertTrue(card.incoming)
        XCTAssertEqual(card.id, sent.id)
        XCTAssertNil(card.departure)
        let history: ChatHistory = try await ChatAPI(api: member).get("rooms/\(chat.id)/messages/", query: ["limit": "50"])
        XCTAssertTrue(history.items.contains { $0.id == card.id && $0.outing == true })
        let acceptedPair = try await member.outing("accept", .init(id: card.id))
        XCTAssertEqual(acceptedPair.id, card.id)
        let paired = try await host.outingCalendar(place, pairDate)
        XCTAssertEqual(paired.days.first?.myPair?.roomId, chat.id)
        XCTAssertEqual(paired.days.first?.count, 2)
        XCTAssertTrue(paired.people.isEmpty)
        let inboxPair = try await host.outingInbox()
        XCTAssertTrue(inboxPair.invitations.contains { $0.id == card.id && $0.state == "accepted" })
        try await host.outing("leave", .init(id: card.id))
        try await member.outing("cancel", .init(id: target.id, revision: target.revision))

        let registration = OutingRequest(destinationId: placeID, day: day, departure: "07:00", note: "测试",
                                         visible: true, invites: true)
        let result = try await member.outing("solo", registration)
        let list = try await host.outingCalendar(place, date)
        let person = try XCTUnwrap(list.people.first)
        XCTAssertEqual(person.id, result.id)
        let contact = try await host.outing("contact", .init(id: person.id))
        let direct: ChatRoom = try await ChatAPI(api: host).post("direct/", body: ChatDirectInput(contactToken: contact.token))
        XCTAssertEqual(direct.type, "direct")
        try await member.outing("cancel", .init(id: person.id, revision: person.revision))
        let leaderRuntime = ChatRuntime(api: host, store: try ChatStore(directory: nil))
        let memberRuntime = ChatRuntime(api: member, store: try ChatStore(directory: nil))
        defer { leaderRuntime.stop(); memberRuntime.stop() }
        let owner = TrailTeamSession()
        owner.bind(leaderRuntime, recording: false)
        let applicant = TrailTeamSession()
        applicant.bind(memberRuntime, recording: false)
        let recording = HikingRecordingSession()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil }
        func capture<V: View>(_ name: String, _ view: V) async throws {
            guard isolated else { return }
            window.rootViewController = UIHostingController(rootView: view.environment(memberRuntime)
                .environment(\.destinationAPI, member).environment(\.scenePhase, .active)
                .environmentObject(recording))
            window.makeKeyAndVisible()
            try await Task.sleep(for: .seconds(2))
            let png = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }.pngData()
            try XCTUnwrap(png).write(to: folder.appendingPathComponent(name + ".png"))
        }
        try await capture("form", NavigationStack {
            HikingPlanEditorView(api: member, initialPlace: place, initialDay: date)
        })
        try await capture("team-form", NavigationStack {
            HikingPlanEditorView(api: member, initialPlace: place, initialDay: date, presentedAsSheet: true)
        })
        var draft = HikingPlanDraft()
        draft.fields.destinationID = placeID
        draft.fields.title = "周末徒步队"
        draft.fields.visibility = .publicPlan
        draft.fields.setSchedule(day: date)
        let saved = try await host.createPlan(.init(draft: draft, isCreate: true), key: UUID())
        let published = try await host.publishPlan(saved.id, revision: saved.revision, visibility: "public", key: UUID())
        let created = try await owner.fetch(planID: published.id)
        owner.enter(created)
        let calendar = try await member.outingCalendar(place, date)
        XCTAssertTrue(calendar.teams.contains { $0.id == created.id && !$0.member })
        try await capture("public", NavigationStack { OutingRoster(api: member, place: place, day: date) })
        let guest = DestinationAPI(baseURL: endpoint, accountID: nil, tokens: member.tokens)
        try await capture("team-discover", NavigationStack { HikingTeamsView(api: guest, openRecording: {}) })
        try await capture("team-detail", NavigationStack {
            HikingPlanDetailView(api: member, planID: created.id, onStart: { _, _, _ in }, onSignIn: {})
        })
        try await member.applyForPlan(created.id, itineraryRevision: published.itineraryRevision,
                                      note: "已了解行程", key: UUID().uuidString)
        let waiting = try await member.homePlans()
        XCTAssertEqual(TeamSchedule.upcoming(waiting.items, recordingID: nil, now: .now).first { $0.id == created.id }?.applicationStatus, "pending")
        try await capture("team-waiting", NavigationStack { HikingTeamsView(api: member, openRecording: {}, selectedPlanID: created.id) })
        let applications = try await host.planApplications(created.id, status: "pending", cursor: nil)
        let pending = try XCTUnwrap(applications.items.first)
        XCTAssertTrue(pending.allowedActions?.contains("approve") == true)
        try await capture("team-review", TeamDecisionView(api: host, plan: published, item: pending))
        let updated = try await owner.fetch(planID: created.id)
        let request = try XCTUnwrap(updated.requests.first)
        try await owner.act("approve", targetId: request.id)
        let joined = try await member.outingCalendar(place, date)
        XCTAssertTrue(joined.teams.contains { $0.id == created.id && $0.member })
        XCTAssertEqual(joined.days.first?.count, 2)
        try await capture("roster", NavigationStack { OutingRoster(api: member, place: place, day: date) })
        let accepted = try await member.homePlans()
        XCTAssertEqual(TeamSchedule.upcoming(accepted.items, recordingID: created.id, now: .now).first?.id, created.id)
        try await capture("team-joined", NavigationStack { HikingTeamsView(api: member, openRecording: {}, selectedPlanID: created.id) })
        let memberInfo = try await applicant.fetch(planID: created.id)
        applicant.enter(memberInfo)
        try await capture("details", TeamPanelView(panel: .details, team: applicant, enter: { _ in },
                                                  focus: { _ in }, follow: { _ in }, recordingMode: false))
        let live = recording.liveInteraction
        live.team.bind(memberRuntime)
        try await live.team.list()
        XCTAssertEqual(live.team.items.first { $0.id == created.id }?.roomId, created.roomId)
        try await capture("directory", TeamPanelView(panel: .join, team: live.team, enter: { _ in },
                                                      focus: { _ in }, follow: { _ in }))
        try await live.enterTeam(created.id, runtime: memberRuntime)
        XCTAssertEqual(live.roomID, created.roomId)
        XCTAssertEqual(live.team.team?.members.count, 2)
        let current = try await host.plan(created.id)
        try await host.changePlanState(created.id, action: "close-signup", revision: current.revision,
                                       reason: nil, key: UUID().uuidString)
        let hidden = try await member.outingCalendar(place, date)
        XCTAssertFalse(hidden.teams.contains { $0.id == created.id })
        let retained = try await applicant.fetch(planID: created.id)
        XCTAssertEqual(retained.roomId, created.roomId)
        XCTAssertEqual(retained.members.count, 2)
        live.endSession()
        try await owner.act("end")
        await host.tokens.clearTokens()
        await member.tokens.clearTokens()
    }
}
