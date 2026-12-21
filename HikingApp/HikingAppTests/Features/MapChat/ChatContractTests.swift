import XCTest
@testable import HikingApp

nonisolated final class ChatContractTests: XCTestCase {
    @MainActor func testAccountSyncAndSearchUseDistinctReadOnlyBodies() async throws {
        let url = try XCTUnwrap(URL(string: "https://example.invalid"))
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: url,
                                     keychainService: "ChatContract.\(UUID())")
        let client = DestinationAPI(baseURL: url, accountID: 1, tokens: auth)
        var paths: [String] = []
        let api = ChatAPI(api: client) { method, path, query, bytes, key in
            XCTAssertEqual(method, "POST")
            XCTAssertTrue(query.isEmpty)
            paths.append(path)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(bytes)) as? [String: Any])
            if path == "inbox/sync/" {
                XCTAssertEqual(body["request_id"] as? String, key)
                XCTAssertEqual(body["mode"] as? String, "bootstrap")
                XCTAssertNil(body["cursor"])
                return Data("""
                {"state":"snapshot","next_token":"s1","next_cursor":null,"has_more":false,"visibility_revision":3,
                "server_time":"2026-12-21T10:00:00Z","removals":[],"invalidations":[],
                "upserts":[{"room_id":"room","type":"destination","title":"武功山","folder":"main","unread":5,
                "pinned":false,"muted":false,"followed":true,"last_read_seq":"1","visibility_revision":3,"revision":1,
                "projection_rev":4,"latest_seq":"6","notification_preference":"default"}],
                "counters":{"badge":5,"unread_threads":1,"request_unread":3,"counter_rev":4},
                "services":{"plan":null,"outing":null,"unavailable":[],"server_time":"2026-12-21T10:00:00Z"}}
                """.utf8)
            }
            XCTAssertEqual(body["q"] as? String, "集合")
            XCTAssertEqual(body["location_only"] as? Bool, true)
            return Data("""
            {"items":[],"coverage":null,"next_cursor":null,"watermark":"6","visibility_revision":3,
             "server_time":"2026-12-21T10:00:00Z"}
            """.utf8)
        }
        let snapshot = try await api.syncInbox(mode: "bootstrap")
        let store = try ChatStore(directory: nil)
        let saved = try await store.apply(snapshot, stream: "bootstrap", initial: true, limit: 20)
        XCTAssertEqual(saved.token, "s1")
        XCTAssertEqual(saved.counters?.requestUnread, 3)
        XCTAssertEqual(saved.threads.first?.latestSeq, "6")
        let found = try await api.searchMessages(roomId: "room", q: "集合", locationOnly: true)
        XCTAssertNil(found.coverage)
        XCTAssertEqual(paths, ["inbox/sync/", "rooms/room/message-search/"])
    }

    @MainActor func testReplyDoesNotRequireMutualFollow() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let data = Data("""
        {"room_id":"r","title":"同行者","type":"direct","state":"open","revision":6,"timezone":"Asia/Shanghai",
         "capabilities":["read","send","react"],"visibility_revision":3,"server_time":"2026-12-21T10:00:00Z",
         "peer":{"contact_id":"c","author":{"id":"a","name":"同行者"},"is_mutual":false,"has_dialogue":true,
         "chat_mode":"replied","remaining":null,"reserved":0,"can_send":true,"fold_media":false,"relation_revision":4}}
        """.utf8)
        let room = try decoder.decode(ChatRoom.self, from: data)
        XCTAssertTrue(room.chatAllowsSend)
        XCTAssertTrue(room.chatAllowsReaction)
        XCTAssertFalse(room.chatIsStranger)
        XCTAssertEqual(room.peer?.isMutual, false)
    }
}
