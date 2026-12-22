import CoreLocation
import SwiftUI
import MapKit
import XCTest
@testable import HikingApp

nonisolated final class RecordingChannelTests: XCTestCase {
    nonisolated private final class FixSource: CLLocationManager {
        override var authorizationStatus: CLAuthorizationStatus { .authorizedWhenInUse }
        override var accuracyAuthorization: CLAccuracyAuthorization { .fullAccuracy }
        override func startUpdatingLocation() {}
        override func stopUpdatingLocation() {}
    }

    @MainActor func testAutomaticEntryRespectsManualExitAndClose() {
        let live = RecordingLiveSession()
        XCTAssertTrue(live.canAutoEnter)
        live.closeMapInteraction()
        XCTAssertTrue(live.canAutoEnter)
        live.choosing = true
        XCTAssertFalse(live.canAutoEnter)
        live.leave()
        XCTAssertFalse(live.canAutoEnter)
        live.endSession()
        XCTAssertTrue(live.canAutoEnter)
        live.disableInteraction()
        live.closeMapInteraction()
        XCTAssertFalse(live.canAutoEnter)
    }

    func testAutomaticPlaceRequiresOpenRoomInsideBoundary() {
        func place(_ match: String, _ state: String) -> ChatDiscovery {
            ChatDiscovery(roomId: match + state, destinationId: "d", title: "山", region: "", state: state, match: match)
        }
        var page = ChatDiscoveryPage(items: [place("nearby", "open"), place("inside", "read_only")], serverTime: "")
        XCTAssertNil(page.insidePlace)
        page.items.append(place("inside", "open"))
        XCTAssertEqual(page.insidePlace?.id, "insideopen")
    }

    func testInviteParsing() throws {
        let code = "012345"
        let link = TeamInviteLink.string(code)
        XCTAssertEqual(TeamInviteLink.extract("邀请你加入晨光小队\n" + link + "\n队伍码 012345"), code)
        XCTAssertEqual(TeamInviteLink.extract("hiking-team:012345"), code)
        for denied in ["hiking://team/123456?join=1", "hiking://team/abc123", "https://team/123456",
                       "hiking://user@team/123456", link + " " + link] {
            XCTAssertNil(TeamInviteLink.extract(denied))
        }
    }

    @MainActor func testCommentsStartExpandedAndReopenAfterEnabling() {
        let live = RecordingLiveSession()
        XCTAssertTrue(live.commentsEnabled && live.expandedComments)
        live.expandedComments = false
        live.commentsEnabled = false
        live.commentsEnabled = true
        XCTAssertTrue(live.expandedComments)
        live.expandedComments = false
        live.disableInteraction()
        XCTAssertTrue(live.expandedComments)
    }

    @MainActor func testClosingInteractionDoesNotEndRecording() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = HikingRecordingSession(locationManager: FixSource(), storeDirectory: directory)
        session.start()
        let id = try XCTUnwrap(session.store?.unfinished()?.id)
        let live = session.liveInteraction
        live.sharing.start()
        live.inputOpen = true
        live.present(.team(.join))
        live.disableInteraction()
        XCTAssertNil(live.sharing.request)
        XCTAssertNil(live.sheet)
        XCTAssertFalse(live.inputOpen)
        XCTAssertFalse(live.team.sharing)
        XCTAssertTrue(live.explicitlyOff)
        XCTAssertEqual(session.phase, .recording)
        XCTAssertEqual(try session.store?.unfinished()?.id, id)
        session.pause()
        XCTAssertNotNil(session.finish())
        XCTAssertFalse(live.explicitlyOff)
    }

    @MainActor func testRecordingSheetKeepsItsHostUntilDismissed() {
        let live = RecordingLiveSession()
        live.previewInvite = "123456"
        live.present(.team(.join))
        live.attachSheet(to: .drawer)
        live.attachSheet(to: .map)
        XCTAssertEqual(live.sheetPresentation?.host, .drawer)
        XCTAssertFalse(live.coversRecordingDrawer)

        live.dismissTeamSheet()
        live.present(.routes)
        XCTAssertEqual(live.sheet?.id, RecordingSheet.team(.join).id)
        XCTAssertTrue(live.sheetPresentation?.isDismissing == true)
        XCTAssertEqual(live.previewInvite, "123456")
        XCTAssertNil(live.sheetDidDismiss(from: .map))
        XCTAssertEqual(live.sheetDidDismiss(from: .drawer)?.id, RecordingSheet.team(.join).id)
        XCTAssertNil(live.previewInvite)

        live.present(.routes)
        live.dismissTeamSheet()
        XCTAssertEqual(live.sheet?.id, RecordingSheet.routes.id)
    }

    #if targetEnvironment(simulator)
    // Opt-in smoke test: only local, disposable Django fixtures in the simulator sandbox.
    @MainActor func testLocalRecordingTeamFlow() async throws {
        struct Fixture: Decodable { let account, nearby_account: Int64; let nearby_plan, plan, room, destination, place, route: String }
        let folder = URL.documentsDirectory.appendingPathComponent("HK27")
        let source = folder.appendingPathComponent("info")
        guard FileManager.default.fileExists(atPath: source.path) else { throw XCTSkip("需要隔离的 HK27 本地服务和测试账号") }
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: source))
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:18947"))
        let tokens = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: url, keychainService: "HK27.test")
        let access = try String(contentsOf: folder.appendingPathComponent("token"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        await tokens.setTokens(.init(accessToken: access, refreshToken: "", expiresAt: Date().addingTimeInterval(1800), tokenType: "Bearer"))
        let api = DestinationAPI(baseURL: url, accountID: fixture.account, tokens: tokens)
        let chat = ChatRuntime(api: api, store: try ChatStore(directory: nil))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = FixSource()
        let record = HikingRecordingSession(locationManager: manager, storeDirectory: directory)
        record.start()
        let activity = try XCTUnwrap(record.store?.unfinished()?.id)
        let live = record.liveInteraction
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: HikingRecordingView(session: record, onClose: {})
            // A standalone UIKit hosting window does not inherit the app's SwiftUI Scene.
            .environment(\.scenePhase, scene.activationState == .foregroundActive ? .active : .inactive)
            .environmentObject(record).environment(chat).environment(\.destinationAPI, api))
        window.makeKeyAndVisible()
        defer { live.endSession(); chat.stop(); window.isHidden = true; window.rootViewController = nil }
        var weakFix = true
        func fix() {
            let loc = CLLocation(coordinate: .init(latitude: 27.450, longitude: 114.140), altitude: 1327,
                                 horizontalAccuracy: weakFix ? 300 : 6, verticalAccuracy: 5, timestamp: .now)
            record.locationManager(manager, didUpdateLocations: [loc])
        }
        func snap(_ name: String, _ delay: Int = 2100) async throws {
            fix()
            try await Task.sleep(for: .milliseconds(delay))
            let png = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }.pngData()
            try XCTUnwrap(png).write(to: folder.appendingPathComponent(name + ".png"))
            try await Task.sleep(for: .milliseconds(550))
        }
        // Weak GPS does not center MapKit. Simulate panning to the fixture area.
        try await Task.sleep(for: .seconds(1))
        let nearbyMap = try XCTUnwrap(canvas(window))
        nearbyMap.setRegion(MKCoordinateRegion(center: .init(latitude: 27.45, longitude: 114.14),
                                             latitudinalMeters: 5000, longitudinalMeters: 5000), animated: false)
        try await snap("start", 4300)
        XCTAssertEqual(live.roomID, fixture.room)
        XCTAssertTrue(live.activeTeam)
        XCTAssertNil(record.reliableRecordingFix(at: .now))
        XCTAssertTrue(live.team.nearbyStatus.contains("地图中心"))
        XCTAssertFalse(live.team.sharing)
        let publicTeam = try XCTUnwrap(live.team.nearby.first { $0.id == fixture.nearby_plan })
        let marker = try XCTUnwrap(nearbyMap.annotations.compactMap { $0 as? NearbyTeamPin }.first)
        XCTAssertTrue(marker.teams.contains(publicTeam))
        let markerView = try XCTUnwrap(nearbyMap.view(for: marker))
        try await snap("discovery", 900)
        XCTAssertTrue(nearbyMap.bounds.contains(nearbyMap.convert(marker.coordinate, toPointTo: nearbyMap)))
        XCTAssertFalse(markerView.isHidden)
        nearbyMap.delegate?.mapView?(nearbyMap, didSelect: markerView)
        try await snap("nearby")
        XCTAssertNil(record.reliableRecordingFix(at: .now))
        XCTAssertNotNil(live.nearbySelection)
        live.nearbySelection = nil
        try await Task.sleep(for: .milliseconds(550))
        let applied = try await live.team.joinFromMap(planID: publicTeam.id, action: "apply")
        XCTAssertEqual(applied.status, "pending")
        let withdrawn = try await live.team.joinFromMap(planID: publicTeam.id, action: "withdraw")
        XCTAssertEqual(withdrawn.status, "available")
        _ = try await live.team.joinFromMap(planID: publicTeam.id, action: "apply")
        let guideTokens = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: url, keychainService: "HK29.test")
        let guideAccess = try String(contentsOf: folder.appendingPathComponent("nearby-token"), encoding: .utf8)
        await guideTokens.setTokens(.init(accessToken: guideAccess.trimmingCharacters(in: .whitespacesAndNewlines),
                                         refreshToken: "", expiresAt: Date().addingTimeInterval(1800), tokenType: "Bearer"))
        let guide = ChatRuntime(api: DestinationAPI(baseURL: url, accountID: fixture.nearby_account, tokens: guideTokens),
                                store: try ChatStore(directory: nil))
        let leader = TrailTeamSession()
        leader.bind(guide, recording: false)
        leader.enter(try await leader.fetch(planID: publicTeam.id))
        try await leader.act("approve", targetId: XCTUnwrap(leader.team?.requests.first?.id))
        let approved = try await live.team.joinFromMap(planID: publicTeam.id, action: "status")
        XCTAssertEqual(approved.status, "member")
        weakFix = false
        XCTAssertFalse(live.team.sharing)
        leader.close()
        guide.stop()
        try await snap("automatic-place", 4500)
        XCTAssertEqual(live.roomID, fixture.place)
        XCTAssertEqual(live.team.team?.id, fixture.plan)
        XCTAssertFalse(live.team.sharing)
        XCTAssertNil(live.sharing.request)
        live.present(.team(.join))
        try await snap("join")
        live.dismissTeamSheet()
        try await Task.sleep(for: .milliseconds(600))
        var draft = HikingPlanDraft()
        draft.fields.title = "晨光小队"
        draft.fields.destinationID = fixture.destination
        draft.fields.visibility = .invite
        draft.fields.setSchedule()
        let saved = try await api.createPlan(.init(draft: draft, isCreate: true), key: UUID())
        let temporary = try await api.publishPlan(saved.id, revision: saved.revision, visibility: "invite", key: UUID())
        try await live.enterTeam(temporary.id, runtime: chat)
        XCTAssertTrue(live.team.team?.isLeader == true)
        fix()
        try await live.team.startSharing()
        try await Task.sleep(for: .seconds(1))
        try await live.team.setMapVisible(true)
        XCTAssertTrue(live.team.team?.mapVisible == true)
        live.present(.team(.details))
        try await snap("visible")
        live.dismissTeamSheet()
        live.team.stopSharing()
        try await Task.sleep(for: .milliseconds(900))
        let stopped = try await live.team.fetch(planID: temporary.id)
        XCTAssertFalse(stopped.mapVisible == true)
        live.present(.team(.invite))
        try await snap("invite")
        live.dismissTeamSheet()
        try await Task.sleep(for: .milliseconds(700))
        let route = try await api.routeVersion(fixture.route)
        XCTAssertTrue(record.selectPublishedReference(route))
        live.present(.team(.route))
        try await snap("leader")
        live.dismissTeamSheet()
        try await Task.sleep(for: .milliseconds(700))
        try await live.team.act("publish", routeVersionId: fixture.route)
        XCTAssertEqual(live.team.team?.routeVersionId, fixture.route)
        try await live.team.act("end")
        XCTAssertEqual(record.mapReferenceID, fixture.route)
        try record.applySavedReference(nil)
        try await Task.sleep(for: .milliseconds(600))
        try await live.enterTeam(fixture.plan, runtime: chat)
        XCTAssertEqual(live.roomID, fixture.room)
        XCTAssertTrue(live.activeTeam)
        XCTAssertTrue(live.team.team?.isLeader == false)
        live.present(.team(.route))
        try await snap("route", 2200)
        live.dismissTeamSheet()
        try await live.followTeamRoute(fixture.route, recording: record, api: api)
        XCTAssertTrue(live.team.team?.adoptedByMe == true)
        fix()
        try await live.team.startSharing()
        let reply = ChatSend(clientMessageId: UUID().uuidString.lowercased(), kind: "text", body: "我到路口了")
        try await chat.send(reply)
        XCTAssertTrue(live.commentsEnabled && live.expandedComments)
        try await snap("team", 1900)
        XCTAssertTrue(live.team.sharing)
        XCTAssertFalse(live.people.isEmpty)
        func canvas(_ view: UIView) -> MKMapView? {
            if let map = view as? TrailMapCanvas { return map }
            for child in view.subviews {
                if let map = canvas(child) { return map }
            }
            return nil
        }
        let map = try XCTUnwrap(canvas(window))
        let pins = map.annotations.compactMap { $0 as? LivePersonPin }
        XCTAssertEqual(pins.count, live.people.count)
        XCTAssertFalse(pins.isEmpty)
        XCTAssertTrue(pins.contains { map.bounds.contains(map.convert($0.coordinate, toPointTo: map)) })
        live.focus(try XCTUnwrap(live.people.first?.author.id))
        try await snap("focus")
        live.focusedMember = nil
        live.present(.team(.details))
        try await snap("people")
        live.dismissTeamSheet()
        try await Task.sleep(for: .milliseconds(600))
        live.inputOpen = true
        try await snap("composer")
        live.inputOpen = false
        let text = ChatSend(clientMessageId: UUID().uuidString.lowercased(), kind: "text", body: "收到，路口见")
        try await chat.send(text)
        for _ in 0..<50 {
            if chat.messages.contains(where: { $0.clientMessageId == text.id && $0.publishSeq != "0" }) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(chat.messages.contains { $0.clientMessageId == text.id && $0.publishSeq != "0" })
        live.showingChat = true
        try await snap("chat", 3200)
        live.showingChat = false
        try await Task.sleep(for: .milliseconds(800))
        let place = ChatDiscovery(roomId: fixture.place, destinationId: fixture.destination, title: "武功山",
                                  region: "江西", state: "open", match: "inside")
        try await live.enter(place, runtime: chat)
        XCTAssertTrue(live.commentsEnabled && live.expandedComments)
        try await snap("place")
        XCTAssertTrue(live.team.sharing)
        XCTAssertFalse(live.activeTeam)
        XCTAssertFalse(live.team.positions.isEmpty)
        XCTAssertTrue(Set(live.team.positions.map(\.id)).isSubset(of: Set(live.people.map(\.id))))
        try record.applySavedReference(nil)
        try await live.followTeamRoute(fixture.route, recording: record, api: api)
        XCTAssertEqual(record.mapReferenceID, fixture.route)
        XCTAssertEqual(live.roomID, fixture.place)
        XCTAssertFalse(chat.messages.contains { $0.clientMessageId == text.id })
        XCTAssertNil(live.sharing.request)
        live.disableInteraction()
        try await snap("off")
        XCTAssertFalse(live.team.sharing)
        XCTAssertNil(live.roomID)
        XCTAssertTrue(live.people.isEmpty)
        XCTAssertFalse(map.annotations.contains { $0 is LivePersonPin })
        XCTAssertEqual(record.mapReferenceID, fixture.route)
        XCTAssertEqual(try record.store?.unfinished()?.id, activity)
        record.pause()
        XCTAssertNotNil(record.finish())
        await tokens.clearTokens()
    }
    #endif
}
