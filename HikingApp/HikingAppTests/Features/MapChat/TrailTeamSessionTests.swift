import CoreLocation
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
        catch { XCTAssertTrue(error.localizedDescription.contains("等待位置上传")) }
        XCTAssertEqual(attempts, 0)
        model.updateLocation(CLLocation(coordinate: .init(latitude: 27, longitude: 114), altitude: 0,
                                       horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date()))
        for _ in 0..<50 where !model.mapLocationReady { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.mapLocationReady)
        for expected in ["服务端", "位置暂未同步"] {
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
        live.team.enter(try decoder.decode(TrailTeam.self, from: info))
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
        live.team.receivePositions(snapshot(0, ["me", "b", "unknown"]))
        XCTAssertFalse(live.activeTeam)
        XCTAssertEqual(live.people.map(\.id), ["pin-b"])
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
        let items = [point("me", 1), point("old", 120), point("bad", 4, 101),
                     point("future", -15), point("b", 119), point("c", 0)]
        XCTAssertEqual(TrailTeamSession.fresh(items, at: now, excluding: "me").map(\.id), ["b", "c"])
    }

    @MainActor func testRouteChangeDoesNotAcknowledgeWrongVersion() async throws {
        var actions = 0
        let client = try runtime { method, path, _, body, _ in
            XCTAssertEqual(path, "trail-teams/p/")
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
            if path == "trail-teams/p/" { return self.info }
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

    @MainActor func testCreateRetryUsesSameKeyAndDoesNotAutomaticallyEnter() async throws {
        var keys: [String] = []
        let client = try runtime { _, _, _, body, key in
            keys.append(key)
            let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: Any])
            XCTAssertEqual(payload["title"] as? String, "小队")
            XCTAssertEqual(payload["recruiting"] as? Bool, false)
            XCTAssertEqual(payload["max_people"] as? Int, 20)
            if keys.count == 1 { throw URLError(.timedOut) }
            return self.info
        }
        let model = TrailTeamSession()
        model.bind(client)
        do { _ = try await model.create(title: "小队"); XCTFail("Expected timeout") }
        catch is URLError {}
        let created = try await model.create(title: "小队")
        XCTAssertEqual(created.roomId, "r")
        XCTAssertNil(model.team)
        XCTAssertEqual(keys.count, 2)
        XCTAssertEqual(Set(keys).count, 1)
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
            XCTAssertEqual(path, "trail-teams/p/")
            if method == "GET" { return self.info }
            let sent = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: Any])
            XCTAssertEqual(sent["action"] as? String, "edit")
            for field in ["destination_id", "day", "departure", "meeting"] {
                XCTAssertTrue(sent[field] is NSNull)
            }
            XCTAssertNil(sent["route_version_id"])
            var updated = try XCTUnwrap(try JSONSerialization.jsonObject(with: self.info) as? [String: Any])
            updated["title"] = "新队名"
            return try JSONSerialization.data(withJSONObject: updated)
        }
        let recording = TrailTeamSession()
        recording.bind(client)
        let place = TrailTeamSession()
        place.bind(client, recording: false)
        place.bind(client)
        place.enter(try await place.fetch(planID: "p"))
        XCTAssertTrue(client.recordingTeam === recording)
        do { try await place.startSharing(); XCTFail("A place session must not start team sharing") } catch {}
        try await place.edit(title: "新队名", destinationId: nil, day: nil, departure: nil,
                             meeting: nil, recruiting: false, maxPeople: 20)
        XCTAssertEqual(place.team?.title, "新队名")
        place.finishActivity()
        await Task.yield()
    }

    @MainActor func testRecruitmentValidationAndPublicJoin() async throws {
        var calls = 0
        let client = try runtime { _, path, _, data, _ in
            calls += 1
            let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(data)) as? [String: Any])
            if path == "trail-teams/" {
                XCTAssertEqual(payload["recruiting"] as? Bool, true)
                XCTAssertEqual(payload["max_people"] as? Int, 8)
                XCTAssertEqual(payload["route_version_id"] as? String, "v3")
                XCTAssertEqual(payload["destination_id"] as? String, "d")
                XCTAssertEqual(payload["day"] as? String, "2026-12-20")
                return self.info
            }
            XCTAssertEqual(path, "trail-teams/join/")
            XCTAssertEqual(payload["plan_id"] as? String, "p")
            XCTAssertEqual(payload["action"] as? String, "apply")
            XCTAssertNil(payload["code"])
            return Data(#"{"title":"小队","leader_name":"队长","count":2,"status":"pending"}"#.utf8)
        }
        let place = TrailTeamSession()
        place.bind(client, recording: false)
        do { _ = try await place.create(recruiting: true); XCTFail("Missing destination and day") } catch {}
        do { _ = try await place.create(maxPeople: 1); XCTFail("Invalid capacity") } catch {}
        XCTAssertEqual(calls, 0)
        _ = try await place.create(destinationId: "d", day: "2026-12-20", recruiting: true,
                                   maxPeople: 8, routeVersionId: "v3")
        let result = try await place.join(planID: "p", action: "apply")
        XCTAssertEqual(result.status, "pending")
        XCTAssertEqual(calls, 2)
    }
}
