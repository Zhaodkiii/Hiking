import Foundation
import SwiftUI
import XCTest
@testable import HikingApp

nonisolated final class HikingPlanEditorTests: XCTestCase {
    @MainActor func testRouteOutingLayouts() async throws {
        let base = try XCTUnwrap(URL(string: "https://example.invalid"))
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: base,
                                     keychainService: "Hiking.OutingLayoutTests")
        let api = DestinationAPI(baseURL: base, accountID: 1, tokens: auth)
        let route = try JSONDecoder().decode(HikingPublishedRoute.self, from: Data("""
        {"id":"r","versionId":"v","versionNo":1,"title":"羊狮慕环线","difficulty":"moderate","coverage":"complete",
         "distanceM":9200,"destinationId":"p","geometry":{"type":"LineString",
         "coordinates":[[117,31],[117.01,31.015],[117.008,31.021],[117.03,31.045],[117.036,31.028],[117.033,31.017],[117.043,31.006],[117.028,31.003],[117.012,31.004],[117,31]]}}
        """.utf8))
        var fields = HikingPlanDraft.Fields()
        fields.visibility = .publicPlan
        fields.setSchedule()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        for (name, team, expanded) in [("solo", false, false), ("team", true, false), ("settings", true, true),
                                      ("place-solo", false, false), ("place-team", true, true)] {
            let fromPlace = name.hasPrefix("place-")
            let composer = RouteOutingComposer(api: api, route: fromPlace ? nil : route, place: .init(id: "p", name: "羊狮慕"),
                fields: .constant(fields), day: .constant(try XCTUnwrap(fields.startsAt)), expanded: .constant(expanded),
                pending: false, busy: false, message: "", conflict: false, retry: {}, publish: {}, registered: { _ in }, chooseRoute: fromPlace ? {} : nil, team: team)
            let size = CGSize(width: 390, height: expanded ? 666 : 386)
            let host = UIHostingController(rootView: composer.environment(\.colorScheme, .light))
            host.safeAreaRegions = []
            root.addChild(host)
            host.view.frame = CGRect(origin: .zero, size: size)
            root.view.addSubview(host.view)
            host.didMove(toParent: root)
            defer {
                host.willMove(toParent: nil)
                host.view.removeFromSuperview()
                host.removeFromParent()
            }
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
            host.view.layoutIfNeeded()
            XCTAssertLessThanOrEqual(host.sizeThatFits(in: size).width, size.width + 1)
            let frame = UIGraphicsImageRenderer(size: size).image { _ in
                XCTAssertTrue(host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true))
            }
            let attachment = XCTAttachment(image: frame)
            attachment.name = "outing-" + name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    @MainActor func testOutingSheetStartsCompactWithoutRefreshControl() async throws {
        try await verifyCompactSheet(fromPlace: false)
        try await verifyCompactSheet(fromPlace: true)
    }

    @MainActor private func verifyCompactSheet(fromPlace: Bool) async throws {
        let base = try XCTUnwrap(URL(string: "https://example.invalid"))
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: base,
                                     keychainService: "Hiking.OutingLayoutTests")
        let api = DestinationAPI(baseURL: base, accountID: 1, tokens: auth)
        let version = UUID().uuidString
        let route = try JSONDecoder().decode(HikingPublishedRoute.self, from: Data("""
        {"id":"r","versionId":"\(version)","versionNo":1,"title":"Test","difficulty":"moderate",
         "coverage":"complete","distanceM":9200,"destinationId":"p"}
        """.utf8))
        defer { try? HikingPlanDraftStore(baseURL: base, accountID: 1, planID: nil, routeVersionID: version).remove() }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let destination = fromPlace ? UUID().uuidString : "p"
        defer { try? HikingPlanDraftStore(baseURL: base, accountID: 1, planID: nil, destinationID: destination).remove() }
        let root = UIHostingController(rootView: ScrollView { Text("Route") }.refreshable {}
            .modifier(OutingComposerPresentation(api: api, place: .init(id: destination, name: "Test"),
                route: fromPlace ? nil : route, showOuting: .constant(true), plazaDay: .constant(nil))))
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        var heights: [CGFloat] = []
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(20))
            if let view = root.presentedViewController?.view, view.window != nil, view.bounds.height > 0 {
                heights.append(view.bounds.height)
            }
        }
        let sheet = try XCTUnwrap(root.presentedViewController?.view)
        XCTAssertFalse(heights.isEmpty)
        if window.bounds.height > 650 && !window.traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
            XCTAssertLessThan(heights.max() ?? 0, 500, "Sheet heights: \(heights)")
        }
        func scrolls(_ view: UIView) -> [UIScrollView] {
            [view as? UIScrollView].compactMap { $0 } + view.subviews.flatMap { scrolls($0) }
        }
        XCTAssertFalse(scrolls(sheet).isEmpty)
        XCTAssertTrue(scrolls(sheet).allSatisfy { $0.refreshControl == nil })
    }

    @MainActor func testRouteDraftIsolatedFromOtherRoutesAndGenericEditor() throws {
        let base = try XCTUnwrap(URL(string: "https://example.invalid"))
        let version = UUID().uuidString
        let first = HikingPlanDraftStore(baseURL: base, accountID: 123, planID: nil, routeVersionID: version)
        let other = HikingPlanDraftStore(baseURL: base, accountID: 123, planID: nil, routeVersionID: UUID().uuidString)
        let generic = HikingPlanDraftStore(baseURL: base, accountID: 123, planID: nil)
        let place = HikingPlanDraftStore(baseURL: base, accountID: 123, planID: nil, destinationID: version)
        let otherPlace = HikingPlanDraftStore(baseURL: base, accountID: 123, planID: nil, destinationID: UUID().uuidString)
        defer { try? place.remove() }
        let original = try generic.load()
        defer { try? first.remove() }
        var draft = HikingPlanDraft()
        draft.fields.routeVersionID = version
        try first.save(draft)
        XCTAssertEqual(try first.load(), draft)
        XCTAssertNil(try place.load())
        try place.save(HikingPlanDraft())
        XCTAssertNotNil(try place.load())
        XCTAssertNil(try otherPlace.load())
        XCTAssertEqual(try first.load(), draft)
        XCTAssertNil(try other.load())
        XCTAssertEqual(try generic.load(), original)
    }

    @MainActor func testRouteComposerUsesSameDayAndIndependentInvitePermission() throws {
        var fields = HikingPlanDraft.Fields()
        fields.visibility = .publicPlan
        fields.setSchedule()
        let start = try XCTUnwrap(fields.startsAt)
        XCTAssertEqual(OutingClock.clock.string(from: start), "08:00")
        XCTAssertEqual(OutingClock.clock.string(from: try XCTUnwrap(fields.meetAt)), "07:30")
        fields.setOutingTime(start.addingTimeInterval(3600), departure: true)
        XCTAssertEqual(fields.meetAt, start.addingTimeInterval(1800))
        XCTAssertEqual(fields.signupEndsAt, fields.meetAt)
        XCTAssertEqual(fields.endsEta, start.addingTimeInterval(7 * 3600))
        fields.setOutingTime(start, departure: false)
        XCTAssertEqual(fields.signupEndsAt, start)
        let place = OutingPlace(id: "p", name: "羊狮慕")
        for enabled in [false, true] {
            let solo = OutingRequest.routeSolo(place: place, version: nil, date: start, invites: enabled)
            XCTAssertNil(solo.routeId)
            XCTAssertEqual(solo.destinationId, place.id)
            XCTAssertEqual(solo.invites, enabled)
            let request = OutingRequest.routeSolo(place: place, version: "v", date: start, invites: enabled)
            XCTAssertEqual(request.day, OutingClock.wire.string(from: OutingClock.add(1, to: OutingClock.today)))
            XCTAssertEqual(request.destinationId, "p")
            XCTAssertEqual(request.routeId, "v")
            XCTAssertEqual(request.visible, true)
            XCTAssertEqual(request.invites, enabled)
        }
    }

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
