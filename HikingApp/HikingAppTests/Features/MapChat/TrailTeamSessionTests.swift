import CoreLocation
import SwiftUI
import XCTest
@testable import HikingApp

nonisolated final class TrailTeamSessionTests: XCTestCase {
    private let info = Data("""
        {"plan_id":"p","room_id":"r","my_id":"me","title":"小队","role":"leader","lifecycle":"active",
        "expires_at":"2099-01-01T00:00:00Z","member_revision":2,"itinerary_revision":4,"route_revision":3,
        "members":[{"id":"me","role":"leader","name":"我"},{"id":"b","role":"member","name":"阿远"}],
        "requests":[],"adopted_by_me":false,"adopted_count":0,"recruiting":false,"max_people":20,
        "route_title":"金顶","route_version_id":"v3","route_id":"route"}
        """.utf8)

    @MainActor private func runtime(_ exchange: @escaping ChatAPI.Exchange) throws -> ChatRuntime {
        let url = try XCTUnwrap(URL(string: "https://team.invalid"))
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: url,
                                     keychainService: "Hiking.TeamTests.\(UUID())")
        return ChatRuntime(api: DestinationAPI(baseURL: url, accountID: 1, tokens: auth), exchange: exchange, store: try ChatStore(directory: nil))
    }

    nonisolated private final class FixSource: CLLocationManager {
        override var authorizationStatus: CLAuthorizationStatus { .authorizedAlways }
        override var accuracyAuthorization: CLAccuracyAuthorization { .fullAccuracy }
        override func startUpdatingLocation() {}
        override func stopUpdatingLocation() {}
    }

    @MainActor func testRememberedChannelRestoresTeamAndPlaceForSameActivity() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let record = HikingRecordingSession(locationManager: FixSource(), storeDirectory: directory)
        record.start()
        let time = Date().ISO8601Format()
        let teamRoom = ChatRoom(roomId: "r", title: "小队", type: "team",
            state: "open", revision: 1, timezone: "Asia/Shanghai", capabilities: ["read", "send"],
            visibilityRevision: 1, serverTime: time,
            team: ChatPlanInfo(planId: "p", membershipEpoch: 1, members: []))
        let placeRoom = ChatRoom(roomId: "place", title: "公园", type: "destination",
            state: "open", revision: 1, timezone: "Asia/Shanghai", capabilities: ["read", "send"],
            visibilityRevision: 1, serverTime: time, destinationId: "park")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let teamData = try encoder.encode(teamRoom)
        let placeData = try encoder.encode(placeRoom)
        let history = try encoder.encode(ChatHistory(items: [], watermark: "0", visibilityRevision: 1, serverTime: time))
        let directoryData = Data("{\"items\":[\(String(decoding: info, as: UTF8.self))]}".utf8)
        let client = try runtime { method, path, _, _, _ in
            if path == "plan-live/" { return directoryData }
            if path == "plan-live/p/" { return self.info }
            if path.hasSuffix("/messages/") { return history }
            if path == "rooms/r/" { return teamData }
            if path == "rooms/place/" { return placeData }
            throw URLError(.notConnectedToInternet)
        }
        let first = record.liveInteraction
        first.bindChannelMemory(recording: record, account: 1)
        defer { first.endSession(); client.stop(); record.pause() }
        try await first.enterTeam("p", runtime: client)
        record.pause()
        let reopened = RecordingLiveSession()
        client.transportOffline = true
        defer { ChatDiagnostics.shared.clear(client.destinationAPI) }
        let restore = Task { await reopened.autoEnter(recording: record, runtime: client) }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(reopened.joined)
        XCTAssertNil(reopened.notice)
        client.transportOffline = false
        await restore.value
        XCTAssertNil(reopened.notice)
        XCTAssertTrue(reopened.activeTeam)
        XCTAssertEqual(reopened.team.team?.id, "p")
        let place = ChatDiscovery(roomId: "place", destinationId: "park", title: "公园", region: "", state: "open", match: "inside")
        try await reopened.enter(place, runtime: client)
        let reopenedPlace = RecordingLiveSession()
        await reopenedPlace.autoEnter(recording: record, runtime: client)
        XCTAssertTrue(reopenedPlace.inPlace)
        XCTAssertEqual(reopenedPlace.roomID, "place")
        XCTAssertEqual(reopenedPlace.team.team?.id, "p")
    }

    @MainActor func testDefaultSharingRequestsLeaderCardVisibility() async throws {
        let model = TrailTeamSession()
        var startPayload: [String: Any]?
        let client = try runtime { method, path, _, body, _ in
            if method == "DELETE" { return Data(#"{"ok":true}"#.utf8) }
            if path == "teams/p/live/" {
                startPayload = try body.map { try JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? nil
                return Data(#"{"session_id":"s","generation":7,"lease_until":"2099-01-01T00:00:00Z","interval_seconds":60}"#.utf8)
            }
            return self.info
        }
        model.bind(client)
        model.enter(try await model.fetch(planID: "p"))
        try await model.startSharing(defaultMapVisibility: true)
        XCTAssertEqual(startPayload?["map_visible"] as? Bool, true)
        XCTAssertEqual(startPayload?["takeover"] as? Bool, false)
        XCTAssertTrue(model.sharing)
        XCTAssertEqual(model.team?.mapEnabled, true)
        XCTAssertFalse(model.mapLocationReady)
        model.stopSharing()
    }

    @MainActor private final class HostPhase: ObservableObject {
        @Published var value: ScenePhase = .active
    }

    private struct SharingHostFixture: View {
        let record: HikingRecordingSession
        let runtime: ChatRuntime
        @ObservedObject var phase: HostPhase

        var body: some View {
            Color.clear
                .modifier(RecordingTeamHost(live: record.liveInteraction))
                .environmentObject(record)
                .environment(runtime)
                .environment(\.scenePhase, phase.value)
        }
    }

    @MainActor func testDiagnosticsSurviveFailureAndDrainOnReconnect() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = ChatDiagnostics(defaults: defaults)
        var attempts = 0
        let client = try runtime { _, path, _, body, _ in
            XCTAssertEqual(path, "client-diagnostics/")
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: [[String: Any]]])
            let event = try XCTUnwrap(json["events"]?.first)
            XCTAssertEqual(Set(event.keys), ["kind", "code", "request_id", "timestamp"])
            XCTAssertEqual(event["code"] as? Int, -1009)
            attempts += 1
            if attempts == 1 { throw URLError(.networkConnectionLost) }
            return Data(#"{"ok":true}"#.utf8)
        }
        defer { client.stop() }
        for _ in 0..<3 { queue.record(.network, api: client.destinationAPI, code: -1009) }
        do { try await queue.flush(client.api); XCTFail("expected failure") }
        catch URLError.networkConnectionLost {}
        let restored = ChatDiagnostics(defaults: defaults)
        XCTAssertEqual(restored.pending(client.destinationAPI).count, 1)
        try await restored.flush(client.api)
        XCTAssertTrue(restored.pending(client.destinationAPI).isEmpty)
        XCTAssertEqual(attempts, 2)
    }

    @MainActor func testEnteringTeamStartsSharingAndBackgroundFixUploads() async throws {
        try await exerciseSharing(conflict: false)
    }

    @MainActor func testConflictPresentedByDrawerAndTakeoverPreservesDetent() async throws {
        try await exerciseSharing(conflict: true)
    }

    @MainActor private func exerciseSharing(conflict: Bool) async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let manager = FixSource()
        let record = HikingRecordingSession(locationManager: manager, storeDirectory: directory, initialOwner: 1)
        record.start()
        let time = Date().ISO8601Format()
        let teamRoom = ChatRoom(roomId: "r", title: "小队", type: "team",
            state: "open", revision: 1, timezone: "Asia/Shanghai", capabilities: ["read", "send"],
            visibilityRevision: 1, serverTime: time,
            team: ChatPlanInfo(planId: "p", membershipEpoch: 1, members: []))
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let roomData = try encoder.encode(teamRoom)
        let history = try encoder.encode(ChatHistory(items: [], watermark: "0", visibilityRevision: 1, serverTime: time))
        var starts = 0
        var uploads = 0
        var requestsVisibility = false
        let client = try runtime { method, path, _, body, _ in
            if path == "teams/p/live/" && method == "POST" {
                starts += 1
                if let body, let payload = try JSONSerialization.jsonObject(with: body) as? [String: Any] {
                    requestsVisibility = payload["map_visible"] as? Bool == true
                    if conflict {
                        if starts == 1 { throw URLError(.notConnectedToInternet) }
                        if starts == 2 { throw DestinationAPIError.http(409, "SESSION_CONFLICT") }
                        XCTAssertEqual(payload["takeover"] as? Bool, true)
                    }
                }
                return Data(#"{"session_id":"s","generation":7,"lease_until":"2099-01-01T00:00:00Z","interval_seconds":60}"#.utf8)
            }
            if path == "teams/p/live/s/" && method == "PUT" {
                uploads += 1
                return Data(#"{"accepted":true,"expires_at":"2099-01-01T00:00:00Z","lease_until":"2099-01-01T00:00:00Z"}"#.utf8)
            }
            if method == "DELETE" { return Data(#"{"ok":true}"#.utf8) }
            if path == "plan-live/p/" { return self.info }
            if path == "rooms/r/" { return roomData }
            if path.hasSuffix("/messages/") { return history }
            throw URLError(.notConnectedToInternet)
        }
        let live = record.liveInteraction
        let api = client.destinationAPI
        let backend = HikingOSSBackend(baseURL: api.baseURL, accountID: 1, tokens: api.tokens)
        record.broadcast.context = HikingOSSContext(accountID: 1,
            files: HikingOSSFiles(api: backend, sourceAccount: { 1 }), api: backend, sourceAccount: { 1 })
        live.bindChannelMemory(recording: record, account: 1)
        try await live.enterTeam("p", runtime: client)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let phase = HostPhase()
        if conflict {
            window.rootViewController = UIHostingController(rootView: HikingRecordingView(session: record, onClose: {})
                .environment(\.scenePhase, .active).environmentObject(record).environment(client)
                .environment(\.destinationAPI, client.destinationAPI))
        } else {
            window.rootViewController = UIHostingController(rootView: SharingHostFixture(record: record, runtime: client, phase: phase))
        }
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            live.endSession()
            client.stop()
            record.pause()
            try? FileManager.default.removeItem(at: directory)
        }
        if conflict {
            let root = try XCTUnwrap(window.rootViewController)
            for _ in 0..<100 where root.presentedViewController == nil || root.presentedViewController?.isBeingPresented == true {
                try await Task.sleep(for: .milliseconds(20))
            }
            let drawer = try XCTUnwrap(root.presentedViewController)
            let height = drawer.view.bounds.height
            for _ in 0..<200 where drawer.presentedViewController == nil || drawer.presentedViewController?.isBeingPresented == true {
                try await Task.sleep(for: .milliseconds(30))
            }
            XCTAssertEqual(starts, 2)
            XCTAssertNil(live.notice)
            XCTAssertEqual(live.takeoverTeam, "p")
            let alert = try XCTUnwrap(drawer.presentedViewController as? UIAlertController)
            XCTAssertEqual(alert.actions.count, 2)
            // Isolate takeover dismissal from the separate replay consent alert after sharing starts.
            try XCTUnwrap(record.recordingCrew).decline()
            live.takeoverTeam = nil
            await live.startTeamSharing("p", recording: record, runtime: client, takeover: true)
            for _ in 0..<100 where drawer.presentedViewController != nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertNil(drawer.presentedViewController)
            XCTAssertTrue(root.presentedViewController === drawer)
            XCTAssertEqual(drawer.view.bounds.height, height, accuracy: 1)
            XCTAssertTrue(live.team.sharing)
            XCTAssertEqual(starts, 3)
            XCTAssertTrue(record.broadcast.isTeam)
            return
        }
        for _ in 0..<150 where !live.team.sharing { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(live.team.sharing)
        XCTAssertTrue(requestsVisibility)
        XCTAssertTrue(record.broadcast.isTeam)
        XCTAssertFalse(record.broadcast.isPublic)
        let store = try XCTUnwrap(record.store)
        XCTAssertTrue(try store.publicationSyncIDs(owner: 1).isEmpty)
        try record.broadcast.setTeamSharing(false, recording: record)
        XCTAssertTrue(live.team.sharing)
        XCTAssertFalse(record.broadcast.isTeam)
        record.broadcast.restoreTeamSharing(record)
        XCTAssertFalse(record.broadcast.isTeam, "A reconnect must respect a manual opt-out")
        try record.broadcast.setTeamSharing(true, recording: record)
        XCTAssertTrue(record.broadcast.isTeam)
        XCTAssertFalse(record.broadcast.isPublic)
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(uploads, 0)

        phase.value = .background
        try await Task.sleep(for: .milliseconds(100))
        let fix = CLLocation(coordinate: .init(latitude: 27, longitude: 114), altitude: 120,
                             horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: .now)
        record.locationManager(manager, didUpdateLocations: [fix])
        for _ in 0..<150 where uploads == 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(live.team.sharing)
        XCTAssertEqual(uploads, 1)
        XCTAssertTrue(live.team.mapLocationReady)

        live.team.stopSharing()
        XCTAssertFalse(record.broadcast.isTeam)
        phase.value = .active
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(starts, 1, "Foreground entry must respect a manually disabled share")
        XCTAssertFalse(live.team.sharing)
    }

    @MainActor func testMapVisibilityWaitsForAcceptedFixAndDoesNotMentionRecruitment() async throws {
        let model = TrailTeamSession()
        var attempts = 0
        let client = try runtime { method, path, _, body, _ in
            if method == "DELETE" { return Data(#"{"ok":true}"#.utf8) }
            if method == "PUT" {
                return Data(#"{"accepted":true,"expires_at":"2099-01-01T00:00:00Z","lease_until":"2099-01-01T00:00:00Z"}"#.utf8)
            }
            if path == "teams/p/live/" {
                return Data(#"{"session_id":"s","generation":7,"lease_until":"2099-01-01T00:00:00Z","interval_seconds":10}"#.utf8)
            }
            if let body, let payload = try JSONSerialization.jsonObject(with: body) as? [String: Any],
               payload["action"] as? String == "map_visibility" {
                attempts += 1
                if attempts == 1 { throw DestinationAPIError.http(400, "INVALID_ARGUMENT") }
                throw DestinationAPIError.http(409, "SHARING_DISABLED")
            }
            return self.info
        }
        model.bind(client)
        model.enter(try await model.fetch(planID: "p"))
        try await model.startSharing()
        XCTAssertTrue(model.sharing)
        XCTAssertFalse(model.mapLocationReady)
        do { try await model.setMapVisible(true); XCTFail() }
        catch { XCTAssertTrue(error.localizedDescription.contains((L10n.usesChinese ? "等待位置上传" : "Waiting for location upload"))) }
        XCTAssertEqual(attempts, 0)
        model.updateLocation(CLLocation(coordinate: .init(latitude: 27, longitude: 114), altitude: 0,
                                       horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date()))
        for _ in 0..<50 where !model.mapLocationReady { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.mapLocationReady)
        for expected in (L10n.usesChinese ? ["服务端", "位置暂未同步"] : ["server version", "Location not synced"]) {
            do { try await model.setMapVisible(true); XCTFail() }
            catch { XCTAssertTrue(error.localizedDescription.contains(expected)) }
        }
        XCTAssertEqual(attempts, 2)
        XCTAssertFalse(model.mapLocationReady)
        model.stopSharing()
    }

    @MainActor func testThousandPinsAssembleAtomicallyAndMergeDeltas() throws {
        var buffer = PositionBuffer<ChatTeamPoint>()
        func pin(_ i: Int, latitude: Double = 27) -> ChatTeamPoint {
            ChatTeamPoint(sessionId: String(i), author: .init(id: String(i), name: "队员"),
                          point: .init(lon: 114, lat: latitude), sampledAt: "", expiresAt: "", accuracyM: 5)
        }
        for chunk in 0..<10 {
            let rows = (0..<100).map { pin(100 * chunk + $0) }
            let frame = ChatFrame(type: "team.positions", reset: chunk == 0, more: chunk < 9)
            let result = buffer.apply(frame, items: rows)
            if chunk < 9 { XCTAssertNil(result) } else { XCTAssertEqual(result?.count, 1000) }
        }
        let delta = ChatFrame(type: "team.positions", reset: false, more: false, removed: ["17"])
        let updated = try XCTUnwrap(buffer.apply(delta, items: [pin(18, latitude: 28)]))
        XCTAssertEqual(updated.count, 999)
        XCTAssertNil(updated.first { $0.id == "17" })
        XCTAssertEqual(updated.first { $0.id == "18" }?.point.lat, 28)
        let reset = ChatFrame(type: "team.positions", reset: true, more: false)
        XCTAssertEqual(buffer.apply(reset, items: [])?.count, 0)
    }

    @MainActor func testOneMinuteCadenceWithLegacyServerAndFreshFixes() {
        let service = LocationSharingService()
        let lease = ChatSession(sessionId: "s", generation: 1, leaseUntil: "", intervalSeconds: 10)
        let start = Date()
        func update(_ seconds: Double, accuracy: Double = 6) -> CLLocation? {
            let time = start.addingTimeInterval(seconds)
            service.observe(CLLocation(coordinate: .init(latitude: 27, longitude: 114), altitude: 0,
                                       horizontalAccuracy: accuracy, verticalAccuracy: 5, timestamp: time))
            return service.takeSample(for: lease, at: time)
        }
        XCTAssertNotNil(update(0))
        XCTAssertNil(update(10))
        XCTAssertNil(update(59))
        XCTAssertNotNil(update(60))
        XCTAssertNil(update(120, accuracy: 150))
        XCTAssertNotNil(update(121))
        XCTAssertNil(service.takeSample(for: lease, at: start.addingTimeInterval(190)))
    }

    @MainActor func testTeamPinsWithoutActiveChatAndOutOfOrderRemoval() throws {
        let live = RecordingLiveSession()
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        live.team.enter(try decoder.decode(PlanLiveSnapshot.self, from: info))
        let now = Date()
        func snapshot(_ seconds: Double, _ ids: [String], revision: Int = 2) -> ChatPositions {
            let rows = ids.map { id in
                ChatTeamPoint(sessionId: "pin-" + id, author: .init(id: id, name: id),
                    point: .init(lon: 114, lat: 27), sampledAt: now.ISO8601Format(),
                    expiresAt: now.addingTimeInterval(120).ISO8601Format(), accuracyM: 5)
            }
            return ChatPositions(items: rows, memberRevision: revision,
                                 serverTime: now.addingTimeInterval(seconds).ISO8601Format())
        }
        live.updateDiscoveryFix(CLLocation(latitude: 27, longitude: 114))
        live.team.receivePositions(snapshot(0, ["me", "b", "unknown"]))
        XCTAssertFalse(live.activeTeam)
        XCTAssertEqual(live.people.map(\.id), ["pin-b"])
        live.selection.show(live.people)
        live.showingPeople = true
        XCTAssertTrue(live.showingPeople)
        XCTAssertTrue(live.selection.selection.first?.team?.isMember == true)
        XCTAssertTrue(live.selection.selection.first?.teamOnly == true)
        XCTAssertNil(live.sheet)
        live.focus("b")
        XCTAssertNotNil(live.focusedMember)
        live.team.receivePositions(snapshot(2, []))
        live.team.receivePositions(snapshot(1, ["b"]))
        XCTAssertTrue(live.people.isEmpty)
        live.team.receivePositions(snapshot(3, ["b"], revision: 3))
        XCTAssertTrue(live.people.isEmpty)
        live.disableInteraction()
        live.team.receivePositions(snapshot(4, ["b"]))
        XCTAssertTrue(live.people.isEmpty)
    }

    @MainActor func testPositionExpirationAndSelfFilter() throws {
        let now = try ChatWire.date("2026-12-18T10:00:00Z")
        func point(_ id: String, _ age: Double, _ accuracy: Double = 20) -> ChatTeamPoint {
            ChatTeamPoint(sessionId: id, author: .init(id: id, name: id),
                          point: .init(lon: 114.1, lat: 27.5),
                          sampledAt: now.addingTimeInterval(-age).ISO8601Format(),
                          expiresAt: now.addingTimeInterval(180).ISO8601Format(), accuracyM: accuracy)
        }
        let items = [point("me", 1), point("old", 300), point("delayed", 150), point("bad", 4, 101),
                     point("future", -15), point("b", 119), point("c", 0)]
        XCTAssertEqual(TrailTeamSession.fresh(items, at: now, excluding: "me").map(\.id), ["delayed", "b", "c"])
    }

    @MainActor func testRouteChangeDoesNotAcknowledgeWrongVersion() async throws {
        var actions = 0
        let client = try runtime { method, path, _, body, _ in
            XCTAssertEqual(path, "plan-live/p/")
            if method == "POST" {
                let value = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: Any])
                if value["action"] as? String == "resume_activity" { return self.info }
                actions += 1
                XCTAssertEqual(value["route_revision"] as? Int, 3)
                XCTAssertEqual(value["action"] as? String, "adopt")
            }
            return self.info
        }
        let model = TrailTeamSession()
        model.bind(client)
        model.enter(try await model.fetch(planID: "p"))
        XCTAssertEqual(model.team?.route?.id, "v3")
        do {
            try await model.act("adopt", routeVersionId: "v2")
            XCTFail("Stale version should never acknowledge the active route")
        } catch {}
        do {
            try await model.act("adopt")
            XCTFail("Missing version must never acknowledge the active route")
        } catch {}
        XCTAssertEqual(actions, 0)
        try await model.act("adopt", routeVersionId: "v3")
        XCTAssertEqual(actions, 1)
        model.setVisible(false)
        XCTAssertEqual(model.team?.id, "p")
        client.stop(logout: true)
        XCTAssertNil(model.team)
    }

    @MainActor func testStopDuringStartRevokesLateLeaseWithoutPosition() async throws {
        let model = TrailTeamSession()
        var revoked = false
        let client = try runtime { method, path, _, _, _ in
            if path == "plan-live/p/" { return self.info }
            if method == "POST" {
                XCTAssertEqual(path, "teams/p/live/")
                model.stopSharing()
                return Data("""
                    {"session_id":"s","generation":7,"lease_until":"2099-01-01T00:00:00Z","interval_seconds":10}
                    """.utf8)
            }
            XCTAssertEqual(method, "DELETE")
            XCTAssertEqual(path, "teams/p/live/s/")
            revoked = true
            return Data(#"{"ok":true}"#.utf8)
        }
        model.bind(client)
        model.enter(try await model.fetch(planID: "p"))
        model.updateLocation(.init(latitude: 27, longitude: 114))
        do { try await model.startSharing(); XCTFail("Should be cancelled") }
        catch is CancellationError {}
        for _ in 0..<50 where !revoked { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(revoked)
        XCTAssertFalse(model.sharing)
        XCTAssertFalse(model.starting)
    }

    @MainActor func testOpeningPublishedPlanDoesNotAutomaticallyEnter() async throws {
        let client = try runtime { method, path, _, _, _ in
            XCTAssertEqual(method, "GET")
            XCTAssertEqual(path, "plan-live/p/")
            return self.info
        }
        let model = TrailTeamSession()
        model.bind(client)
        let published = try await model.fetch(planID: "p")
        XCTAssertEqual(published.roomId, "r")
        XCTAssertNil(model.team)
    }

    @MainActor func testRecordingFinishAfterImmediateCloseOrdersCalls() async throws {
        var actions = [[String: String]]()
        let client = try runtime { method, path, _, data, _ in
            if method == "POST" {
                actions.append(try JSONDecoder().decode([String: String].self, from: XCTUnwrap(data)))
            }
            return self.info
        }
        let model = TrailTeamSession()
        model.bind(client)
        let info = try await model.fetch(planID: "p")
        model.enter(info)
        model.setVisible(false)
        model.enter(info)
        model.finishActivity()
        model.finishActivity()
        model.close()
        for _ in 0..<50 where actions.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(actions.compactMap { $0["action"] }, ["resume_activity", "finish_activity"])
        let ids = actions.compactMap { $0["activity_id"] }
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(Set(ids).count, 1)
        XCTAssertNotNil(UUID(uuidString: ids.first ?? ""))
    }

    @MainActor func testPlaceSessionDoesNotReplaceRecordingOrSharePosition() async throws {
        let client = try runtime { method, path, _, body, _ in
            XCTAssertEqual(path, "plan-live/p/")
            XCTAssertEqual(method, "GET")
            return self.info
        }
        let recording = TrailTeamSession()
        recording.bind(client)
        let place = TrailTeamSession()
        place.bind(client, recording: false)
        place.bind(client)
        place.enter(try await place.fetch(planID: "p"))
        XCTAssertTrue(client.recordingTeam === recording)
        do { try await place.startSharing(); XCTFail("A place session must not start team sharing") } catch {}
        place.finishActivity()
        await Task.yield()
    }

    @MainActor func testRecordingOnlyQueriesPeopleAndKeepsSourceRoomAndMembership() async throws {
        let now = Date()
        func fix(_ latitude: Double, accuracy: Double = 8, age: Double = 0) -> CLLocation {
            CLLocation(coordinate: .init(latitude: latitude, longitude: 117.45678), altitude: 0,
                       horizontalAccuracy: accuracy, verticalAccuracy: 10, timestamp: now.addingTimeInterval(-age))
        }
        XCTAssertNil(RecordingPeopleQuery(fix: nil))
        XCTAssertNil(RecordingPeopleQuery(fix: fix(31.23, accuracy: 200)))
        XCTAssertNil(RecordingPeopleQuery(fix: fix(31.23, age: 32)))
        let client = try runtime { method, path, query, _, _ in
            XCTAssertEqual(method, "GET")
            XCTAssertEqual(query, ["lat": "31.23", "lon": "117.46", "rounded": "true"])
            let time = now.ISO8601Format()
            let end = now.addingTimeInterval(90).ISO8601Format()
            let items = [31.24, 31.281].enumerated().map { index, lat in
                XCTAssertEqual(path, "avatar-shares/nearby/")
                return """
                {"room_id":"park","avatar":{"author":{"id":"a\(index)","name":"队友"},"session_id":"s\(index)",
                "team":{"plan_id":"p","title":"小队","leader_name":"我","count":2,"max_people":20,
                        "role":"member","status":"member","room_id":"r","member_id":"b"},
                "area_key":"area","label":"山","center":{"lat":\(lat),"lon":117.46},
                "sampled_at":"\(time)","expires_at":"\(end)"}}
                """
            }
            return Data("""
            {"server_time":"\(time)","items":[\(items.joined(separator: ","))]}
            """.utf8)
        }
        let live = RecordingLiveSession()
        let here = fix(31.23456)
        live.updateDiscoveryFix(here)
        let request = try XCTUnwrap(RecordingPeopleQuery(fix: here))
        await live.loadNearbyPeople(request, runtime: client)
        XCTAssertEqual(live.people.first?.team?.id, "p")
        XCTAssertEqual(live.people.map(\.id), ["s0"])
        XCTAssertEqual(live.people.first?.sourceRoomID, "park")
        XCTAssertNil(client.activeRoom)
        XCTAssertFalse(live.joined)

        // Different author and session IDs, but the public share belongs to teammate b.
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        live.team.enter(try decoder.decode(PlanLiveSnapshot.self, from: info))
        let point = ChatTeamPoint(sessionId: "private-b", author: .init(id: "b", name: "阿远"),
                                  point: .init(lon: 117.46, lat: 31.24), sampledAt: now.ISO8601Format(),
                                  expiresAt: now.addingTimeInterval(90).ISO8601Format(), accuracyM: 5)
        live.team.receivePositions(.init(items: [point], memberRevision: 2, serverTime: now.ISO8601Format()))
        XCTAssertEqual(live.team.mapPeople.map(\.id), ["private-b"])
        XCTAssertEqual(live.people.map(\.id), ["s0"])
        live.selection.show(live.people)
        live.showingPeople = true
        XCTAssertTrue(live.showingPeople)
        XCTAssertEqual(live.people.first?.teamSessionID, "private-b")
        live.updateDiscoveryFix(fix(32))
        XCTAssertFalse(live.showingPeople)
        XCTAssertEqual(live.people.map(\.id), ["private-b"])
        live.updateDiscoveryFix(nil)
        XCTAssertEqual(live.people.map(\.id), ["private-b"])
        live.closeMapInteraction()
        live.updateDiscoveryFix(here)
        XCTAssertTrue(live.people.isEmpty)
        XCTAssertNil(live.selection.selection.first)
    }

    @MainActor func testMapApplicationUsesPlanID() async throws {
        var calls = 0
        let client = try runtime { _, path, _, data, _ in
            calls += 1
            let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(data)) as? [String: Any])
            XCTAssertEqual(payload["via_map"] as? Bool, true)
            XCTAssertEqual(path, "plan-live/join/")
            XCTAssertEqual(payload["plan_id"] as? String, "p")
            XCTAssertEqual(payload["action"] as? String, "apply")
            XCTAssertNil(payload["code"])
            return Data(#"{"title":"小队","leader_name":"队长","count":2,"status":"pending"}"#.utf8)
        }
        let place = TrailTeamSession()
        place.bind(client, recording: false)
        let result = try await place.joinFromMap(planID: "p", action: "apply")
        XCTAssertEqual(result.status, "pending")
        XCTAssertEqual(calls, 1)
    }
}

extension TrailTeamSessionTests {
    @MainActor func testTeamRecommendationRequiresValidatedPinnedGeometry() async throws {
        let id = UUID().uuidString
        let version = UUID().uuidString
        let destination = UUID().uuidString
        let json = """
        {"id":"\(id)","version_id":"\(version)","version_no":2,"title":"山路","distance_m":950,
         "destination_id":"\(destination)","coverage":"partial","difficulty":"easy",
         "geometry":{"type":"MultiLineString","coordinates":[[[117,31],[117.01,31]]]}}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let route = try decoder.decode(HikingPublishedRoute.self, from: Data(json.utf8))
        try await TrailTeamSession.validateRoute(route, versionID: version)
        var preview = route
        preview.geometryObject = .init(size: 432, sha256: String(repeating: "a", count: 64))
        var missing = route
        missing.geometry = nil
        for (item, requested) in [(preview, version), (missing, version), (route, UUID().uuidString)] {
            do {
                try await TrailTeamSession.validateRoute(item, versionID: requested)
                XCTFail("accepted an invalid recommendation")
            } catch is TrackStoreError {}
        }
    }
}

extension TrailTeamSessionTests {
    @MainActor func testPrivateUploadOnlyIncludesNavigationFields() async throws {
        let json = """
        {"id":"local-gpx-X","version_id":"local-gpx-X","version_no":1,"team_only":true,
         "title":"我的环线","description":"private note","distance_m":950,"coverage":"complete","difficulty":"",
         "waypoints":[{"id":"\(UUID())","name":"山顶","lon":117,"lat":31,"category":"other","photos":[],"description":"private note"}],
         "geometry":{"type":"MultiLineString","coordinates":[[[117,31],[117.01,31],[117,31]]]}}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var route = try decoder.decode(HikingPublishedRoute.self, from: Data(json.utf8))
        let command = TrailTeamAction(action: "publish", privateRoute: try TeamRouteUpload(route), routeRevision: 1)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let body = String(decoding: try encoder.encode(command), as: UTF8.self)
        XCTAssertTrue(body.contains("private_route"))
        XCTAssertTrue(body.contains("山顶"))
        for key in ["private note", "local-gpx", "team_photos", "route_version_id"] {
            XCTAssertFalse(body.contains(key))
        }
        route.teamOnly = false
        XCTAssertThrowsError(try TeamRouteUpload(route))
        route.teamOnly = true
        route.geometry = nil
        XCTAssertThrowsError(try TeamRouteUpload(route))
    }
}

extension TrailTeamSessionTests {
    @MainActor private final class RouteFeedback: NotificationClient {
        var events: [NotificationIntent] = []
        func publish(_ intent: NotificationIntent) { events.append(intent) }
    }

    private func routeSnapshot(_ revision: Int, clear: Bool = false) throws -> Data {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: info) as? [String: Any])
        json["route_revision"] = revision
        json["route_version_id"] = clear ? nil : "v\(revision)"
        json["route_title"] = clear ? nil : "线路 \(revision)"
        json["route_id"] = nil
        return try JSONSerialization.data(withJSONObject: json)
    }

    @MainActor func testLocalRouteNoticesSurviveDelayedViewUpdatesAndRefresh() async throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let json = """
        {"id":"local","version_id":"local","version_no":1,"team_only":true,"title":"环线","distance_m":950,
         "coverage":"complete","difficulty":"","geometry":{"type":"MultiLineString","coordinates":[[[117,31],[117.01,31]]]}}
        """
        let upload = try TeamRouteUpload(decoder.decode(HikingPublishedRoute.self, from: Data(json.utf8)))
        var revision = 0
        let client = try runtime { method, _, _, body, _ in
            if method == "POST" {
                let command = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: Any])
                if ["publish", "clear"].contains(command["action"] as? String ?? "") {
                    XCTAssertEqual(command["route_revision"] as? Int, revision)
                    revision += 1
                }
            }
            return try self.routeSnapshot(revision, clear: revision == 0 || revision == 3)
        }
        defer { client.stop(logout: true) }
        let model = TrailTeamSession()
        model.bind(client, recording: false)
        model.enter(try await model.fetch(planID: "p"))
        let feedback = RouteFeedback()
        for expected in [TrailTeamSession.RouteUpdate.recommended, .replaced, .cleared] {
            let previous = try XCTUnwrap(model.team)
            if expected == .cleared { try await model.act("clear") }
            else { try await model.act("publish", privateRoute: upload) }
            let local = try XCTUnwrap(model.localUpdate(since: previous))
            XCTAssertEqual(local, expected)
            local.present(using: AppFeedback(client: feedback))
            // The sheet can receive its change after both the POST and a same-version refresh.
            try await model.act("refresh_code")
            await Task.yield()
            let current = try XCTUnwrap(model.team)
            XCTAssertNil(model.externalUpdate(for: current))
            XCTAssertNil(model.localUpdate(since: current))
        }
        XCTAssertEqual(feedback.events.map(\.level), [.success, .success, .success])
        XCTAssertTrue(feedback.events.allSatisfy { $0.presentation == .toast })
        XCTAssertEqual(Set(feedback.events.map(\.message)).count, 3)
    }

    @MainActor func testExternalRouteUpdatesAndRejectedWriteNeverShowSuccess() async throws {
        var revision = 3
        let client = try runtime { method, _, _, body, _ in
            if method == "POST" {
                let command = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: Any])
                if command["action"] as? String == "clear" { throw DestinationAPIError.http(403, "LEADER_REQUIRED") }
                revision += 1
            }
            return try self.routeSnapshot(revision, clear: revision == 5)
        }
        defer { client.stop(logout: true) }
        let model = TrailTeamSession()
        model.bind(client, recording: false)
        model.enter(try await model.fetch(planID: "p"))
        let previous = try XCTUnwrap(model.team)
        do {
            try await model.act("clear")
            XCTFail("A rejected cancellation must reach the error handler")
        } catch { XCTAssertEqual(error.localizedDescription, L10n.ui("仅队长可以操作。")) }
        XCTAssertEqual(model.team, previous)
        XCTAssertNil(model.localUpdate(since: previous))
        let feedback = RouteFeedback()
        for expected in [TrailTeamSession.RouteUpdate.external, .externalClear] {
            try await model.act("refresh_code")
            let current = try XCTUnwrap(model.team)
            let external = try XCTUnwrap(model.externalUpdate(for: current))
            XCTAssertEqual(external, expected)
            external.present(using: AppFeedback(client: feedback))
            XCTAssertNil(model.localUpdate(since: previous))
            XCTAssertNil(model.externalUpdate(for: previous))
        }
        XCTAssertEqual(feedback.events.map(\.level), [.info, .info])
        XCTAssertTrue(feedback.events.allSatisfy { $0.presentation == .toast })
    }
}

extension TrailTeamSessionTests {
    @MainActor func testRoutePanelIgnoresOwnRevisionAndNotifiesOnceForRemoteChange() async throws {
        var revision = 3
        let client = try runtime { method, _, _, body, _ in
            if method == "POST" {
                let command = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: Any])
                revision = command["action"] as? String == "clear" ? 4 : 5
            }
            return try self.routeSnapshot(revision, clear: revision == 4)
        }
        let model = TrailTeamSession()
        model.bind(client, recording: false)
        model.enter(try await model.fetch(planID: "p"))
        let feedback = RouteFeedback()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let record = HikingRecordingSession(locationManager: FixSource(), storeDirectory: directory, initialOwner: 1)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let panel = TeamPanelView(panel: .route, team: model, enter: { _ in }, focus: { _ in },
                                  follow: { _ in }, recordingMode: false)
            .environmentObject(record).environment(client)
            .environment(\.appFeedback, AppFeedback(client: feedback))
        window.rootViewController = UIHostingController(rootView: panel)
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            model.close()
            client.stop()
            try? FileManager.default.removeItem(at: directory)
        }
        try await Task.sleep(for: .milliseconds(300))
        // Trigger the local write outside the view, so busy is already false at observation time.
        try await model.act("clear")
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(feedback.events.isEmpty)
        try await model.act("refresh_code")
        for _ in 0..<50 where feedback.events.isEmpty { try await Task.sleep(for: .milliseconds(40)) }
        try await model.act("refresh_code")
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(feedback.events.map(\.level), [.info])
        XCTAssertEqual(feedback.events.first?.presentation, .toast)
    }
}
