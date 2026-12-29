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

extension ChatContractTests {
    private func photoMessage(_ id: String) -> ChatMessage {
        let time = "2026-12-13T02:00:00Z"
        return ChatMessage(id: id, roomId: "r", version: 1, publishSeq: "1", mine: false, kind: "image",
            schemaVersion: 1, attachments: [ChatAttachment(id: "photo-" + id, source: "album",
                width: 100, height: 160, version: 3, visibility: "visible")],
            submittedAt: time, publishedAt: time, expiresAt: "2026-12-14T02:00:00Z")
    }

    @MainActor func testOnlyNearbyVisiblePublishedThumbnailsAreWarmed() {
        var rows = (0...10).map { photoMessage(String($0)) }
        rows[4].media?.visibility = "folded"
        rows[3].publishSeq = "0"
        rows[6].roomId = "other"
        rows[7].kind = "withdrawn"
        let photos = ChatThumbnailPrefetch.candidates(in: rows, visible: 5...5, room: "r", direction: -1)
        XCTAssertEqual(photos.map(\.id), ["photo-2", "photo-1", "photo-0", "photo-8", "photo-9"])
        XCTAssertTrue(ChatThumbnailPrefetch.candidates(in: [], visible: 5...5, room: "r", direction: 1).isEmpty)
    }

    @MainActor func testImagePermissionRefreshKeepsReadableHistory() async throws {
        let store = try ChatStore(directory: nil)
        let message = photoMessage("a")
        var room = ChatRoom(roomId: "r", title: "山路", type: "destination", state: "open", revision: 1,
            timezone: "Asia/Shanghai", capabilities: ["read", "send", "text"], visibilityRevision: 4,
            serverTime: message.publishedAt)
        room.writeValidUntil = room.serverTime
        try await store.history(.init(items: [message], watermark: "1", visibilityRevision: 4,
                                      serverTime: message.publishedAt), in: room)
        let stale = try await store.needsWriteRefresh(room.id)
        XCTAssertTrue(stale)
        let cached = try await store.room(room.id)
        XCTAssertNotNil(cached)
        room.capabilities.append("image")
        room.writeValidUntil = "2099-12-13T02:01:00Z"
        try await store.updateAccess(room)
        let fresh = try await store.needsWriteRefresh(room.id)
        XCTAssertFalse(fresh)
        let updated = try await store.room(room.id)
        XCTAssertTrue(updated?.capabilities.contains("image") == true)
    }

    @MainActor func testOfflineFileOutlivesDownloadURLAndRoomRefreshWithoutRenewal() async throws {
        let message = photoMessage("a")
        let photo = try XCTUnwrap(message.media)
        let store = try ChatStore(directory: nil)
        var room = ChatRoom(roomId: "r", title: "山路", type: "destination", state: "open", revision: 1,
            timezone: "Asia/Shanghai", capabilities: ["read"], visibilityRevision: 4, serverTime: message.publishedAt)
        try await store.history(.init(items: [message], watermark: "1", visibilityRevision: 4,
                                      serverTime: message.publishedAt), in: room)
        room.readValidUntil = "2026-12-13T02:01:00Z"
        let link = ChatLink(mediaId: photo.id, variant: "thumb", available: true,
                            resourceRev: 3, readValidUntil: message.expiresAt)
        let data = Data([1, 2, 3])
        try await store.saveMedia(data, link: link, room: room.id, messageID: message.id)
        room.serverTime = "2026-12-13T02:02:00Z"
        let renewed = try await store.renew(room)
        XCTAssertTrue(renewed)
        let offline = try await store.room(room.id, offline: true)
        XCTAssertEqual(offline?.id, room.id)
        _ = try await store.prune()
        let otherVersion = try await store.media(photo.id, variant: "thumb", room: room.id, version: 4)
        XCTAssertNil(otherVersion)
        let current = try await store.media(photo.id, variant: "thumb", room: room.id, version: 3)
        XCTAssertEqual(current, data)
    }
}
