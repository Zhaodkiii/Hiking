import SwiftUI
import Foundation
import UIKit
import XCTest
@testable import HikingApp

nonisolated final class ChatStoreTests: XCTestCase {
    private let time = "2026-12-13T02:00:00Z"
    private let key = "10000000-0000-4000-8000-000000000003"
    private var room: ChatRoom {
        ChatRoom(roomId: "10000000-0000-4000-8000-000000000001", title: "武功山", type: "destination",
                 state: "open", revision: 1, timezone: "Asia/Shanghai", capabilities: ["read", "send"],
                 visibilityRevision: 4, serverTime: time)
    }
    private var item: ChatMessage {
        ChatMessage(id: "10000000-0000-4000-8000-000000000004", roomId: room.id, version: 2, publishSeq: "406",
                    mine: true, clientMessageId: key, kind: "text", schemaVersion: 1, body: "云海",
                    submittedAt: time, publishedAt: time, expiresAt: "2027-01-12T02:00:00.123Z")
    }
    private var job: ChatJob {
        ChatJob(room: room.id, command: ChatSend(clientMessageId: key, kind: "text", body: item.body))
    }
    private var receipt: ChatReceipt {
        ChatReceipt(clientMessageId: key, messageId: item.id, state: "published", version: 2,
                    submittedAt: time, publishSeq: "406", publishedAt: time, message: item)
    }
    private var publication: ChatEvent {
        ChatEvent(seq: "406", kind: "message.published", subjectId: item.id, version: 2, message: item)
    }
    private var page: ChatHistory {
        ChatHistory(items: [], nextCursor: "older", watermark: "405", visibilityRevision: 4, serverTime: time)
    }

    func testReceiptAndReplayArriveInEitherOrder() async throws {
        for httpFirst in [true, false] {
            let store = try ChatStore(directory: nil)
            try await store.history(page, in: room)
            try await store.enqueue(job, in: room)
            let pending = try await store.timeline(room)
            XCTAssertEqual(pending.pending[key], "sending")
            if httpFirst { try await store.settle(receipt, room: room.id) }
            let events = ChatEvents(events: [publication], scannedThrough: "411", watermark: "411", hasMore: false, visibilityRevision: 4)
            try await store.events(events, in: room, after: 405)
            try await store.settle(receipt, room: room.id)
            let published = try await store.timeline(room)
            XCTAssertEqual(published.messages, [item])
            XCTAssertEqual(published.after, 411)
            XCTAssertTrue(published.pending.isEmpty)
            let jobs = try await store.jobs()
            XCTAssertTrue(jobs.isEmpty)
        }
    }

    func testMalformedReplayRollsBackPayloadAndCheckpoint() async throws {
        let store = try ChatStore(directory: nil)
        try await store.history(page, in: room)
        var malformed = publication
        malformed.seq = "408"
        malformed.message?.roomId = "foreign"
        let events = ChatEvents(events: [publication, malformed], scannedThrough: "408", watermark: "408",
                                hasMore: false, visibilityRevision: 4)
        do {
            try await store.events(events, in: room, after: 405)
            XCTFail("跨房消息应拒绝整批写入")
        } catch ChatFailure.protocolMismatch {}
        let timeline = try await store.timeline(room)
        XCTAssertTrue(timeline.messages.isEmpty)
        XCTAssertEqual(timeline.after, 405)
    }

    func testRemovalScrubsRepliesAndBlocksStalePages() async throws {
        let store = try ChatStore(directory: nil)
        var reply = item
        reply.id = UUID().uuidString
        reply.mine = false
        reply.publishSeq = "407"
        reply.clientMessageId = nil
        reply.replyTo = ChatReply(id: item.id, available: true, excerpt: "云海")
        let published = ChatHistory(items: [item, reply], watermark: "407", visibilityRevision: 4, serverTime: time)
        try await store.history(published, in: room)
        let removal = ChatEvent(seq: "410", kind: "message.removed", subjectId: item.id, version: 3)
        try await store.events(ChatEvents(events: [removal], scannedThrough: "410", watermark: "410", hasMore: false,
                                         visibilityRevision: 4), in: room, after: 407)
        try await store.history(published, in: room, earlier: true)
        try await store.settle(receipt, room: room.id)
        let timeline = try await store.timeline(room)
        XCTAssertEqual(timeline.messages.map(\.id), [reply.id])
        XCTAssertEqual(timeline.messages.first?.replyTo, ChatReply(id: item.id, available: false))
        XCTAssertEqual(timeline.after, 410)
    }

    func testRevocationDropsDraftAndOutboxAndRejectsOldCursor() async throws {
        let store = try ChatStore(directory: nil)
        try await store.history(page, in: room)
        try await store.enqueue(job, in: room)
        try await store.saveDraft("待发送", room: room.id)
        try await store.markRead(300, room: room.id)
        try await store.markRead(299, room: room.id)
        let reads = try await store.reads()
        XCTAssertEqual(reads.first?.1, "300")
        try await store.forget(room.id)
        let jobs = try await store.jobs()
        let draft = try await store.draft(room.id)
        XCTAssertTrue(jobs.isEmpty)
        XCTAssertTrue(draft.isEmpty)
        do {
            try await store.history(page, in: room, earlier: true)
            XCTFail("失权后旧分页不可重建房间")
        } catch ChatFailure.stale {}
    }

    func testHTTPAndSocketCodingPreserveDecimalSequencesAndUnknownKinds() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let payload = #"{"type":"subscribed","id":"frame","room_id":"abc","visibility_revision":4,"watermark":"9007199254740993"}"#
        let frame = try decoder.decode(ChatFrame.self, from: Data(payload.utf8))
        XCTAssertEqual(frame.roomId, "abc")
        XCTAssertEqual(try ChatWire.sequence(XCTUnwrap(frame.watermark)), 9_007_199_254_740_993)
        for malformed in ["", "-1", "01", "1e5", "9223372036854775808"] {
            XCTAssertThrowsError(try ChatWire.sequence(malformed))
        }
        let body = #"{"id":"id","room_id":"abc","version":1,"publish_seq":"15","mine":false,"kind":"future","schema_version":42,"published_at":"2026-12-13T00:00:00Z","submitted_at":"2026-12-13T00:00:00Z","expires_at":"2027-01-01T00:00:00Z","extension":42}"#
        let future = try decoder.decode(ChatMessage.self, from: Data(body.utf8))
        XCTAssertEqual(future.kind, "future")
    }

    func testSignedUploadRejectsBusinessCredentialsAndWrongEndpoint() throws {
        var grant = ChatUpload(method: "PUT", url: "https://bucket.oss-cn-hangzhou.aliyuncs.com/test",
                               headers: ["Content-Type": "image/jpeg", "x-oss-object-acl": "private", "x-oss-forbid-overwrite": "true"],
                               expiresAt: Date().addingTimeInterval(120).ISO8601Format(), maxBytes: 100)
        let valid = try ChatMediaTransfer.request(grant, count: 100)
        XCTAssertNil(valid.value(forHTTPHeaderField: "Authorization"))
        XCTAssertFalse(valid.httpShouldHandleCookies)
        XCTAssertThrowsError(try ChatMediaTransfer.request(grant, count: 101))
        grant.headers["Authorization"] = "invalid"
        XCTAssertThrowsError(try ChatMediaTransfer.request(grant, count: 100))
        grant.headers.removeValue(forKey: "Authorization")
        grant.url = "https://bucket.oss-cn-hangzhou.aliyuncs.com.example.org/file"
        XCTAssertThrowsError(try ChatMediaTransfer.request(grant, count: 100))
    }

    func testServerAndAccountIsolation() throws {
        let a = try XCTUnwrap(URL(string: "https://a.example.org"))
        let b = try XCTUnwrap(URL(string: "https://b.example.org"))
        let first = ChatDatabase.root(server: a, account: 1)
        XCTAssertNotEqual(first, ChatDatabase.root(server: a, account: 2))
        XCTAssertNotEqual(first, ChatDatabase.root(server: b, account: 1))
        XCTAssertFalse(first.path.contains("a.example.org"))
    }

    @MainActor func testInterruptedSubmitRestoresByReceiptBeforeResend() async throws {
        let store = try ChatStore(directory: nil)
        try await store.history(page, in: room)
        try await store.enqueue(job, in: room)
        let baseURL = try XCTUnwrap(URL(string: "https://chat.example.invalid"))
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: baseURL,
                                     keychainService: "Hiking.ChatTests.\(UUID())")
        let api = DestinationAPI(baseURL: baseURL, accountID: 1, tokens: auth)
        var operations = [String]()
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let result = try encoder.encode(receipt)
        let runtime = ChatRuntime(api: api, exchange: { method, path, _, _, _ in
            operations.append(method + " " + path)
            if path.contains("/receipts/") { return result }
            throw URLError(.notConnectedToInternet)
        }, store: store)
        runtime.stop()
        await runtime.resumeJobs()
        let tasks = Array(runtime.workers.values)
        for task in tasks { await task.value }
        XCTAssertEqual(operations.first, "GET rooms/\(room.id)/receipts/\(key)/")
        XCTAssertFalse(operations.contains { $0.hasSuffix("/messages/") })
        let timeline = try await store.timeline(room)
        XCTAssertEqual(timeline.messages, [item])
        runtime.stop(logout: true)
    }

    @MainActor private func client() throws -> DestinationAPI {
        let baseURL = try XCTUnwrap(URL(string: "https://chat.example.invalid"))
        let auth = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: baseURL,
                                     keychainService: "Hiking.ChatTests.\(UUID())")
        return DestinationAPI(baseURL: baseURL, accountID: 1, tokens: auth)
    }

    @MainActor func testLiveMapUnreadExcludesOwnMessagesAndClearsAfterTimelineRead() async throws {
        let store = try ChatStore(directory: nil)
        var other = item
        other.id = UUID().uuidString
        other.clientMessageId = nil
        other.mine = false
        other.publishSeq = "418"
        try await store.history(ChatHistory(items: [item, other], watermark: "418",
                                            visibilityRevision: 4, serverTime: time), in: room)
        let thread = ChatThread(roomId: room.id, type: "destination", title: room.title, folder: "main",
                                unread: 0, pinned: false, muted: false, followed: false, lastReadSeq: "418",
                                visibilityRevision: 4, revision: 1)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let acknowledged = try encoder.encode(thread)
        let runtime = ChatRuntime(api: try client(), exchange: { method, path, _, _, _ in
            XCTAssertEqual(method, "PATCH")
            XCTAssertTrue(path.hasSuffix("/me/"))
            return acknowledged
        }, store: store)
        runtime.activeRoom = room
        try await runtime.publish(room)
        XCTAssertTrue(runtime.threads.isEmpty)
        XCTAssertEqual(runtime.liveUnread(in: room.id), 1)
        XCTAssertEqual(runtime.liveUnread(in: "another"), 0)
        try await runtime.read()
        XCTAssertEqual(runtime.liveUnread(in: room.id), 0)
        runtime.close()
        XCTAssertEqual(runtime.liveUnread(in: room.id), 0)
    }

    @MainActor func testRecordingRoomSwitchKeepsDraftAndDoesNotShareByDefault() async throws {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        var first = room
        first.destinationId = "place-a"
        var second = first
        second.roomId = UUID().uuidString.lowercased()
        second.destinationId = "place-b"
        let history = try encoder.encode(page)
        let details = try [first.id: encoder.encode(first), second.id: encoder.encode(second)]
        let runtime = ChatRuntime(api: try client(), exchange: { method, path, _, _, _ in
            XCTAssertEqual(method, "GET")
            if path.hasSuffix("/messages/") { return history }
            let id = String(path.split(separator: "/")[1])
            return try XCTUnwrap(details[id])
        }, store: try ChatStore(directory: nil))
        let live = RecordingLiveSession()
        func place(_ r: ChatRoom) -> ChatDiscovery {
            ChatDiscovery(roomId: r.id, destinationId: r.destinationId ?? "", title: r.title,
                          region: "", state: "open", match: "inside")
        }
        try await live.enter(place(first), runtime: runtime)
        XCTAssertEqual(live.room?.id, first.id)
        XCTAssertNil(live.sharing.request)
        runtime.saveDraft("等我一下", for: first.id)
        live.sharing.start()
        try await live.enter(place(second), runtime: runtime)
        XCTAssertEqual(live.room?.id, second.id)
        XCTAssertNil(live.sharing.request)
        XCTAssertTrue(runtime.draft(for: second.id).isEmpty)
        XCTAssertEqual(runtime.draft(for: first.id), "等我一下")
        live.leave()
        XCTAssertNil(runtime.activeRoom)
    }

    @MainActor func testStoppedLeaseIsRevokedOnBackgroundAndLateResponse() async throws {
        var endpoints = [String]()
        let runtime = ChatRuntime(api: try client(), exchange: { method, path, _, _, _ in
            XCTAssertEqual(method, "DELETE")
            endpoints.append(path)
            return Data(#"{"ok":true}"#.utf8)
        })
        let share = ChatPublicShare()
        share.start()
        runtime.ownAvatarShare(share)
        let token = try XCTUnwrap(share.request)
        let path = "rooms/first/avatar-shares/lease/"
        XCTAssertTrue(share.acceptLease(path, for: token, runtime: runtime))
        runtime.stop()
        XCTAssertNil(share.request)
        XCTAssertNil(share.mine)
        await runtime.flushAvatarStops()
        XCTAssertEqual(endpoints, [path])
        share.start()
        let cancelled = try XCTUnwrap(share.request)
        share.stop()
        share.start()
        let active = try XCTUnwrap(share.request)
        let latePath = "rooms/first/avatar-shares/late/"
        XCTAssertFalse(share.acceptLease(latePath, for: cancelled, runtime: runtime))
        await runtime.flushAvatarStops()
        XCTAssertEqual(endpoints, [path, latePath])
        XCTAssertEqual(share.request, active)
        share.stop()
    }

    @MainActor func testTeamStopRetriesOnlyOpaqueLeaseAndExpiresLocally() async throws {
        let endpoint = "teams/team/live/old-lease/"
        var attempts = 0
        let runtime = ChatRuntime(api: try client(), exchange: { method,path,_,_,_ in
            XCTAssertEqual(method, "DELETE")
            XCTAssertEqual(path, endpoint)
            attempts += 1
            if attempts == 1 { throw URLError(.notConnectedToInternet) }
            return Data(#"{"ok":true}"#.utf8)
        })
        defer { runtime.stop(logout: true) }
        runtime.revokeTeamShare(endpoint, until: Date().addingTimeInterval(100))
        try await awaitState { attempts == 1 }
        XCTAssertTrue(runtime.stoppingLocation(endpoint))
        await runtime.flushAvatarStops()
        XCTAssertFalse(runtime.stoppingLocation(endpoint))
        runtime.revokeTeamShare(endpoint, until: .distantPast)
        await runtime.flushAvatarStops()
        XCTAssertEqual(attempts, 2)
    }

    func testTeamCardCacheKeepsLatestPersonalRevisionWithoutActionGrant() async throws {
        let store = try ChatStore(directory: nil)
        try await store.history(page, in: room)
        var card = ChatTeamCard(cardId: key, kind: "checklist", version: 1, state: "active")
        card.progressRevision = 3
        card.allowedActions = ["mark"]
        card.myState = .init(checkedIds:[item.id],personalRevision:2)
        try await store.rememberCard(card, in: room)
        card.myState = .init(checkedIds:[],personalRevision:1)
        try await store.rememberCard(card, in: room)
        let saved = try await store.cachedCard(card, in: room)
        XCTAssertNil(saved?.allowedActions)
        XCTAssertEqual(saved?.myState?.checkedIds,[item.id])
        card.progressRevision = 4
        let stale = try await store.cachedCard(card, in: room)
        XCTAssertNil(stale)
    }

    @MainActor func testOfflineAvatarStopRetriesOnlyAfterDisconnect() async throws {
        let share = ChatPublicShare()
        var attempts = 0
        let endpoint = "rooms/abc/avatar-shares/lease/"
        let runtime = ChatRuntime(api: try client(), exchange: { method, path, _, _, _ in
            XCTAssertEqual(method, "DELETE")
            XCTAssertEqual(path, endpoint)
            attempts += 1
            if attempts == 1 { throw URLError(.notConnectedToInternet) }
            return Data(#"{"ok":true}"#.utf8)
        })
        runtime.revokeAvatar(endpoint, owner: share)
        for _ in 0..<50 where share.warning == nil { await Task.yield() }
        XCTAssertNotNil(share.warning)
        await runtime.flushAvatarStops()
        await runtime.flushAvatarStops()
        XCTAssertEqual(attempts, 2)
        XCTAssertNil(share.request)
        runtime.stop(logout: true)
    }

    @MainActor func testCommandIdMatchesHeaderForReportsAndCleanup() async throws {
        var keys = [String]()
        let api = ChatAPI(api: try client()) { _, _, _, _, key in
            keys.append(key)
            return Data(#"{"ok":true}"#.utf8)
        }
        let _: ChatAck = try await api.post("reports/", body: ChatReportBody(category: "spam", clientRequestId: key))
        let _: ChatAck = try await api.post("cleanups/", body: ChatStartCleanupBody(confirmationToken: "opaque", clientRequestId: key))
        XCTAssertEqual(keys, [key, key])
    }

    @MainActor func testLogoutIgnoresInFlightHistory() async throws {
        let store = try ChatStore(directory: nil)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let details = try encoder.encode(room)
        let latest = try encoder.encode(page)
        var finishing: (() -> Void)?
        let runtime = ChatRuntime(api: try client(), exchange: { _, path, _, _, _ in
            if path.hasSuffix("/messages/") {
                finishing?()
                return latest
            }
            return details
        }, store: store)
        finishing = { [weak runtime] in runtime?.stop(logout: true) }
        do {
            try await runtime.open(room: room)
            XCTFail("退出后不得再展示旧会话")
        } catch is CancellationError {}
        XCTAssertNil(runtime.activeRoom)
        XCTAssertTrue(runtime.messages.isEmpty)
        XCTAssertTrue(runtime.threads.isEmpty)
    }

    func testBulkHistoryIncludesThousandDistinctRowsWithMediaAndNoSequenceLoss() async throws {
        let store = try ChatStore(directory: nil)
        let start: Int64 = 9_007_199_254_740_993
        for batch in (0..<20).reversed() {
            var items: [ChatMessage] = []
            for index in 0..<50 {
                var row = item
                row.id = UUID().uuidString
                row.mine = false
                row.clientMessageId = nil
                row.publishSeq = String(start + Int64(batch * 50 + index))
                if batch == 19 {
                    row.kind = "image_text"
                    row.media = ChatAttachment(id: UUID().uuidString, source: "album", width: 1200, height: 900)
                }
                items.append(row)
            }
            let page = ChatHistory(items: items, watermark: String(start + 999), visibilityRevision: 4, serverTime: time)
            try await store.history(page, in: room, earlier: batch != 19)
        }
        let recent = try await store.timeline(room, limit: 100)
        XCTAssertTrue(recent.hasLocalHistory)
        XCTAssertEqual(recent.messages.count, 100)
        let result = try await store.timeline(room, limit: 1_000)
        XCTAssertFalse(result.hasLocalHistory)
        XCTAssertEqual(Set(result.messages.map(\.id)).count, 1_000)
        XCTAssertEqual(result.messages.compactMap(\.media).count, 50)
        XCTAssertEqual(result.messages.first?.publishSeq, String(start))
        XCTAssertEqual(result.messages.last?.publishSeq, String(start + 999))
        let distant = try await store.localContext(room, anchor: result.messages[120].id)
        XCTAssertEqual(distant.map(\.id), result.messages[105...135].map(\.id))
        let beginning = try await store.localContext(room, anchor: result.messages[0].id)
        XCTAssertEqual(beginning.count, 16)
        let missing = try await store.localContext(room, anchor: UUID().uuidString)
        XCTAssertTrue(missing.isEmpty)
        let filter = ChatArchiveQuery(term: "云海", kind: "media", scope: "all")
        let first = try await store.archive(room, query: filter)
        let second = try await store.archive(room, query: filter, before: first.next)
        XCTAssertEqual(first.items.count, 30)
        XCTAssertEqual(second.items.count, 20)
        XCTAssertEqual(Set((first.items + second.items).map(\.id)).count, 50)
        XCTAssertNil(second.next)
    }

    func testNoReplayAcrossTeamMembershipOrExpiredLocationConsent() throws {
        var team = room
        team.type = "team"
        team.team = ChatPlanInfo(planId: UUID().uuidString, membershipEpoch: 2, itineraryRevision: 1, members: [])
        var frozen = job
        frozen.membershipEpoch = 2
        frozen.itineraryRevision = 1
        try frozen.verifyReplay(in: team)
        team.team?.membershipEpoch = 3
        XCTAssertThrowsError(try frozen.verifyReplay(in: team))
        var onsite = room
        onsite.boundaryRevision = 8
        var publicJob = job
        publicJob.command.presenceSnapshot = ChatPresenceInput(identity: "onsite", boundaryRevision: 8, sampledAt: time, consentVersion: 1)
        let date = try ChatWire.date(time)
        try publicJob.verifyReplay(in: onsite, at: date.addingTimeInterval(59))
        XCTAssertThrowsError(try publicJob.verifyReplay(in: onsite, at: date.addingTimeInterval(61)))
        onsite.boundaryRevision = 9
        XCTAssertThrowsError(try publicJob.verifyReplay(in: onsite, at: date))
    }

    func testSocketPreservesProxyMountAndDiscardsHTTPQuery() throws {
        let path = "/ws/v1/hiking/map-chat/"
        let debug = try XCTUnwrap(URL(string: "https://debug.example.org/hiking/?trace=private#internal"))
        let production = try XCTUnwrap(URL(string: "https://api.example.org"))
        let local = try XCTUnwrap(URL(string: "http://127.0.0.1:8000/hiking"))
        for ticket in [path, "/hiking" + path] {
            let url = try ChatSocket.endpoint(baseURL: debug, socketPath: ticket)
            XCTAssertEqual(url.absoluteString, "wss://debug.example.org/hiking" + path)
        }
        XCTAssertEqual(try ChatSocket.endpoint(baseURL: production, socketPath: path).absoluteString, "wss://api.example.org" + path)
        XCTAssertEqual(try ChatSocket.endpoint(baseURL: local, socketPath: path).absoluteString, "ws://127.0.0.1:8000/hiking" + path)
        for invalid in ["//foreign.example.org/chat/", "/../ws/v1/hiking/map-chat/", path + "?ticket=private"] {
            XCTAssertThrowsError(try ChatSocket.endpoint(baseURL: debug, socketPath: invalid))
        }
    }

    @MainActor func testSensitiveRequestsSuppressRawNetworkLogs() {
        XCTAssertEqual(NetworkLogSanitizer.privateRoute(URL(string: "https://example.org/hiking/api/v1/auth/token/refresh/")), "/auth/…")
        XCTAssertEqual(NetworkLogSanitizer.privateRoute(URL(string: "https://example.org/api/v1/hiking/map-chat/rooms/id/messages/?cursor=x")), "/map-chat/…")
        XCTAssertEqual(NetworkLogSanitizer.privateRoute(URL(string: "https://b.oss-cn-hangzhou.aliyuncs.com/f?Signature=x")), "/oss/…")
        XCTAssertNil(NetworkLogSanitizer.privateRoute(URL(string: "https://example.org/api/v1/status/")))
    }
}

extension ChatStoreTests {
    @MainActor func testVisibleThumbnailBatchDeduplicatesRequests() async throws {
        let base = try XCTUnwrap(URL(string: "https://test.example.invalid"))
        let tokens = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: base,
                                       keychainService: "Hiking.ChatTests.\(UUID())")
        let client = DestinationAPI(baseURL: base, accountID: 1, tokens: tokens)
        let id = UUID().uuidString
        var batches = 0
        let api = ChatAPI(api: client, exchange: { method, path, _, data, _ in
            XCTAssertEqual(method, "POST")
            XCTAssertEqual(path, "media/access-batch/")
            let payload = try JSONDecoder().decode([String: [String]].self, from: XCTUnwrap(data))
            XCTAssertEqual(payload["media_ids"], [id])
            batches += 1
            return Data(#"{"items":[{"media_id":"\#(id)","variant":"thumb","available":false}]}"#.utf8)
        })
        let batch = ChatThumbnailBatch()
        async let first = batch.link(for: id, api: api)
        async let second = batch.link(for: id, api: api)
        let values = try await [first, second]
        XCTAssertEqual(batches, 1)
        XCTAssertTrue(values.allSatisfy { !$0.available && $0.id == id })
    }
}

extension ChatStoreTests {
    @MainActor func testDisabledStopsPollingAndTicketUntilManualRetry() async throws {
        let url = try XCTUnwrap(URL(string: "https://example.invalid"))
        let provider = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: url,
                                         keychainService: "Hiking.ChatTests.\(UUID())")
        let client = DestinationAPI(baseURL: url, accountID: 1, tokens: provider)
        var calls: [String] = []
        let store = try ChatStore(directory: nil)
        let runtime = ChatRuntime(api: client, exchange: { _, path, _, _, _ in
            calls.append(path)
            throw DestinationAPIError.http(503, "IM_DISABLED")
        }, store: store)
        await runtime.start()
        XCTAssertTrue(runtime.disabled)
        await runtime.start()
        try? await runtime.refreshThreads()
        let _: ChatTicket? = try? await runtime.api.post("realtime-tickets/")
        try await Task.sleep(for: .milliseconds(6300))
        XCTAssertEqual(calls, ["inbox/sync/"])
        await runtime.retryService()
        XCTAssertEqual(calls, ["inbox/sync/", "inbox/sync/"])
        XCTAssertTrue(runtime.disabled)
    }

    @MainActor func testTransient503DoesNotDisableIMAndConcurrentInboxReadsCoalesce() async throws {
        let url = try XCTUnwrap(URL(string: "https://example.invalid"))
        let provider = AuthTokenProvider(transport: URLSessionNetworkTransport(), baseURL: url,
                                         keychainService: "Hiking.ChatTests.\(UUID())")
        let client = DestinationAPI(baseURL: url, accountID: 1, tokens: provider)
        var calls = 0
        let store = try ChatStore(directory: nil)
        let runtime = ChatRuntime(api: client, exchange: { _, _, _, _, _ in
            calls += 1
            try await Task.sleep(for: .milliseconds(40))
            if calls == 1 { throw DestinationAPIError.http(503, "IM_UNAVAILABLE") }
            return Data(#"{"state":"snapshot","has_more":true,"next_cursor":"next","next_token":"first","visibility_revision":1,"upserts":[],"removals":[],"invalidations":[],"server_time":"2026-12-13T00:00:00Z","counters":{"badge":1,"unread_threads":1,"request_unread":0,"counter_rev":3}}"#.utf8)
        }, store: store)
        try? await runtime.refreshThreads()
        XCTAssertFalse(runtime.disabled)
        async let first: Void = runtime.refreshThreads()
        async let other: Void = runtime.refreshThreads()
        _ = try await (first, other)
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(runtime.badge, 1)
    }
}

extension ChatStoreTests {
    @MainActor private func photo() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 10, height: 8)).pngData { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 10, height: 8))
        }
    }

    @MainActor private func awaitState(_ check: @MainActor () -> Bool) async throws {
        for _ in 0..<250 {
            if check() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("聊天状态未按预期变化")
    }

    @MainActor private final class ImageTransport {
        var steps: [String] = []
        var submitted: [ChatSend] = []
        weak var runtime: ChatRuntime?

        func grant(id: String, for part: ChatAllocateMediaBody, generation: Int = 1) throws -> ChatMedia {
            steps.append("allocate")
            let expiry = Date().addingTimeInterval(600).ISO8601Format()
            let headers = ["Content-Type": part.mime, "Content-Length": String(part.bytes),
                           "Content-MD5": try XCTUnwrap(part.contentMd5),
                           "x-oss-object-acl": "private", "x-oss-forbid-overwrite": "true"]
            let grant = ChatUpload(method: "PUT", url: "https://bucket.oss-cn-hangzhou.aliyuncs.com/\(id)",
                                   headers: headers, expiresAt: expiry, maxBytes: part.bytes)
            return ChatMedia(mediaId: id, state: "allocated", phase: "awaiting_upload", retryable: true,
                             expiresAt: expiry, upload: grant, generation: generation)
        }

        func install(on runtime: ChatRuntime) {
            self.runtime = runtime
            runtime.uploadImage = { [self] grant, part, bytes, progress in
                let request = try ChatMediaTransfer.request(grant, count: bytes.count)
                XCTAssertEqual(request.httpMethod, "PUT")
                XCTAssertEqual(part.bytes, bytes.count)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-MD5"), HikingDirectUpload.contentMD5(bytes))
                await recordUpload()
                progress(1)
            }
        }

        private func recordUpload() { steps.append("put") }
    }

    @MainActor func testImagePublishesOnceWithoutStatusPoll() async throws {
        try await exerciseImageIntent(rejected: false)
    }

    @MainActor func testRejectedImageRetainsLocalPreview() async throws {
        try await exerciseImageIntent(rejected: true)
    }

    @MainActor private func exerciseImageIntent(rejected: Bool) async throws {
        let store = try ChatStore(directory: nil)
        var current = room
        current.capabilities.append("image")
        try await store.history(page, in: current)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let transport = ImageTransport()
        let id = UUID().uuidString.lowercased()
        let command = ChatSend(clientMessageId: key, kind: "image", body: rejected ? " 云海 " : nil)
        let runtime = ChatRuntime(api: try client(), exchange: { method, path, _, data, requestKey in
            switch (method, path) {
            case ("POST", "rooms/\(current.id)/media/"):
                let part = try decoder.decode(ChatAllocateMediaBody.self, from: XCTUnwrap(data))
                XCTAssertEqual(requestKey, part.clientMediaId)
                return try encoder.encode(transport.grant(id: id, for: part, generation: 3))
            case ("POST", "rooms/\(current.id)/messages/"):
                XCTAssertEqual(transport.steps, ["allocate", "put"])
                XCTAssertEqual(requestKey, self.key)
                transport.steps.append("submit")
                transport.submitted.append(try decoder.decode(ChatSend.self, from: XCTUnwrap(data)))
                if rejected {
                    return try encoder.encode(ChatReceipt(clientMessageId: self.key, messageId: self.item.id,
                        state: "rejected", version: 2, submittedAt: self.time, reasonCode: "MEDIA_INVALID"))
                }
                var result = self.receipt
                result.message?.kind = "image"
                result.message?.body = nil
                result.message?.attachments = [ChatAttachment(id: id, source: "album", width: 10, height: 8,
                                                               ordinal: 0, visibility: "visible")]
                return try encoder.encode(result)
            case ("GET", "inbox/sync/"), ("POST", "inbox/sync/"):
                return Data(#"{"state":"delta","next_token":"v1","has_more":false,"visibility_revision":4,"server_time":"2026-12-13T02:00:00Z","removals":[],"invalidations":[],"upserts":[],"counters":{"badge":0,"unread_threads":0,"request_unread":0,"counter_rev":1}}"#.utf8)
            default:
                XCTFail("Unexpected image pipeline request \(method) \(path)")
                throw ChatFailure.protocolMismatch
            }
        }, store: store)
        defer { runtime.stop() }
        transport.install(on: runtime)
        runtime.activeRoom = current
        runtime.selectImage(photo(), source: "album", room: current)
        let draft = try XCTUnwrap(runtime.imageDraft(for: current.id))
        try await awaitState { draft.canSend }
        XCTAssertNotNil(draft.preview)
        XCTAssertTrue(transport.steps.isEmpty)
        let queued = try await store.jobs()
        XCTAssertTrue(queued.isEmpty)
        try await runtime.sendPreparedImage(metadata: command, draftID: draft.id)
        try await awaitState { transport.steps.contains("submit") && runtime.workers[self.key] == nil }
        XCTAssertEqual(transport.steps, ["allocate", "put", "submit"])
        XCTAssertEqual(transport.submitted.count, 1)
        let sent = try XCTUnwrap(transport.submitted.first)
        XCTAssertEqual(sent.uploadGenerations, [3])
        XCTAssertEqual(sent.mediaIds, [id])
        XCTAssertEqual(sent.kind, rejected ? "image_text" : "image")
        XCTAssertEqual(sent.body, rejected ? "云海" : nil)
        let consumed = try await store.image(current.id)
        XCTAssertNil(consumed)
        XCTAssertNil(runtime.imageDraft(for: current.id))
        let row = try XCTUnwrap(runtime.messages.first)
        if rejected {
            XCTAssertEqual(runtime.pending[key], "rejected")
            XCTAssertNotNil(runtime.imagePreview(for: row))
            try await runtime.cancel(row)
            XCTAssertTrue(runtime.messages.isEmpty)
        } else {
            XCTAssertNil(runtime.pending[key])
            XCTAssertEqual(row.attachments?.first?.id, id)
            XCTAssertEqual(runtime.messages.count, 1)
        }
    }

    @MainActor func testImageRestoreStaysLocalAndPreservesCaptionOnRemoval() async throws {
        let store = try ChatStore(directory: nil)
        var current = room
        current.capabilities.append("image")
        try await store.history(page, in: current)
        try await store.saveDraft("配文", room: current.id)
        let expiry = Date().addingTimeInterval(600)
        let media = ChatAllocateMediaBody(clientMediaId: key, mime: "image/jpeg", bytes: 1, sha256: "hash", source: "camera")
        let record = ChatImageRecord(room: current.id, selection: key, media: media, mediaID: item.id, expires: expiry)
        try await store.saveImage(record, bytes: photo())
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let uploaded = ChatMedia(mediaId: item.id, state: "ready", phase: "ready", retryable: false,
                                 expiresAt: expiry.ISO8601Format())
        var calls = [String]()
        let runtime = ChatRuntime(api: try client(), exchange: { method, path, _, _, _ in
            XCTAssertEqual(path, "media/\(self.item.id)/")
            calls.append(method)
            return try encoder.encode(uploaded)
        }, store: store)
        runtime.activeRoom = current
        await runtime.restoreImage(in: current)
        try await awaitState { runtime.imageDraft(for: current.id)?.canSend == true }
        runtime.removeImage(in: current.id)
        try await awaitState { calls == ["DELETE"] }
        XCTAssertNil(runtime.imageDraft(for: current.id))
        let text = try await store.draft(current.id)
        XCTAssertEqual(text, "配文")
        runtime.stop()
    }
}

extension ChatStoreTests {
    @MainActor func testImageReplacementNeverUploadsBeforeSend() async throws {
        let store = try ChatStore(directory: nil)
        var current = room
        current.capabilities.append("image")
        try await store.history(page, in: current)
        let runtime = ChatRuntime(api: try client(), exchange: { _, _, _, _, _ in
            XCTFail("未确认的照片不应发起请求")
            throw ChatFailure.protocolMismatch
        }, store: store)
        runtime.activeRoom = current
        runtime.selectImage(photo(), source: "camera", room: current)
        let original = runtime.imageDraft(for: current.id)?.id
        runtime.selectImage(photo(), source: "album", room: current)
        try await awaitState { runtime.imageDraft(for: current.id)?.canSend == true }
        let saved = try await store.image(current.id)
        XCTAssertNotEqual(saved?.0.selection, original)
        XCTAssertEqual(saved?.0.selection, runtime.imageDraft(for: current.id)?.id)
        runtime.stop()
    }

    @MainActor func testOfflineLaunchReopensVerifiedRoomWithoutNetworkOrDataLoss() async throws {
        let store = try ChatStore(directory: nil)
        var history = page
        history.items = [item]
        history.watermark = item.publishSeq
        try await store.history(history, in: room)
        try await store.saveDraft("明早集合", room: room.id)
        let runtime = ChatRuntime(api: try client(), exchange: { _, _, _, _, _ in
            XCTFail("离线启动不应发出请求")
            throw ChatFailure.protocolMismatch
        }, store: store)
        await runtime.start(localOnly: true)
        defer { runtime.stop() }
        XCTAssertTrue(runtime.offline)
        try await runtime.open(roomID: room.id)
        XCTAssertEqual(runtime.messages.map(\.id), [item.id])
        XCTAssertEqual(runtime.draft(for: room.id), "明早集合")
        try await runtime.read()
        do {
            try await runtime.open(roomID: UUID().uuidString)
            XCTFail("未知房间禁止离线打开")
        } catch let error as URLError { XCTAssertEqual(error.code, .notConnectedToInternet) }
        try await runtime.open(roomID: room.id)
        XCTAssertEqual(runtime.messages.count, 1)
    }

    @MainActor func testRoomReentryAndConcurrentOpenUseOneHistory() async throws {
        let store = try ChatStore(directory: nil)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let info = try encoder.encode(room)
        let first = try encoder.encode(page)
        var requests = [String]()
        let runtime = ChatRuntime(api: try client(), exchange: { _, path, _, _, _ in
            requests.append(path)
            try await Task.sleep(for: .milliseconds(15))
            return path.hasSuffix("/messages/") ? first : info
        }, store: store)
        let id = room.id
        async let a: Void = runtime.open(roomID: id)
        async let b: Void = runtime.open(roomID: id)
        _ = try await (a,b)
        for _ in 0..<10 {
            runtime.close()
            try await runtime.open(roomID: room.id)
        }
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.filter { $0.hasSuffix("/messages/") }.count, 1)
        runtime.stop()
    }

    func testProjectionRollbackAndSuppression() async throws {
        let store = try ChatStore(directory: nil)
        let thread = ChatThread(roomId: room.id, type: room.type, title: room.title, folder: "main",
                                unread: 1, pinned: false, muted: false, followed: false, lastReadSeq: "0",
                                visibilityRevision: 4, revision: 1, projectionRev: 1)
        var snapshot = ChatInboxSync(state: "snapshot", nextToken: "A", nextCursor: "older", hasMore: true,
            visibilityRevision: 4, serverTime: time, upserts: [thread], removals: [], invalidations: [])
        let first = try await store.apply(snapshot, stream: "bootstrap", initial: true, limit: 30)
        XCTAssertEqual(first.threads.first?.title, room.title)
        let delta = ChatInboxSync(state: "changed", nextToken: "B", hasMore: false, visibilityRevision: 4,
            serverTime: time, upserts: [], removals: [.init(roomId: room.id,reason: "hidden",projectionRev: 2)], invalidations: [])
        _ = try await store.apply(delta, stream: "delta", initial: false, limit: 30)
        snapshot.hasMore = false
        snapshot.nextCursor = nil
        let old = try await store.apply(snapshot, stream: "bootstrap", initial: false, limit: 30)
        XCTAssertTrue(old.threads.isEmpty)
        XCTAssertEqual(old.token,"B")
        snapshot.nextToken = nil
        do {
            _ = try await store.apply(snapshot, stream: "delta", initial: false, limit: 30)
            XCTFail("没收到最终 token 不可提交")
        } catch ChatFailure.protocolMismatch {}
        let saved = try await store.inbox(limit: 30)
        XCTAssertEqual(saved.token,"B")
    }
}

extension ChatStoreTests {
    func testMediaFilesScopedCleanupPreservesDraftAndPendingTransfer() async throws {
        let store = try ChatStore(directory: nil)
        let history = ChatHistory(items: [item], watermark: "406", visibilityRevision: 4, serverTime: time)
        try await store.history(history, in: room)
        let thumb = ChatLink(mediaId: "photo", variant: "thumb", available: true, expiresAt: item.expiresAt)
        let full = ChatLink(mediaId: "photo", variant: "display", available: true, expiresAt: item.expiresAt)
        try await store.saveMedia(Data([1,2]), link: thumb, room: room.id, messageID: item.id)
        try await store.saveMedia(Data([3,4,5]), link: full, room: room.id, messageID: item.id)
        let bytes = Data([5,6,7,8])
        let selection = UUID().uuidString
        let media = ChatAllocateMediaBody(clientMediaId: selection, mime: "image/jpeg", bytes: bytes.count,
                                          sha256: ChatDatabase.fingerprint(bytes), source: "album")
        let draft = ChatImageRecord(room: room.id, selection: selection, media: media,
                                    expires: try ChatWire.date(item.expiresAt))
        try await store.saveImage(draft, bytes: bytes)
        let before = try await store.usage(room: room.id)
        XCTAssertEqual(before, ChatStorageUsage(thumbnails: 2, pictures: 3, pending: 4))
        try await store.clearCache(room: "another")
        try await store.clearCache(room: room.id, variant: "thumb")
        let cached = try await store.media("photo", variant: "display", room: room.id)
        XCTAssertEqual(cached, Data([3,4,5]))
        let restored = try await store.image(room.id)
        XCTAssertEqual(restored?.1, bytes)
        let job = ChatJob(room: room.id, command: ChatSend(clientMessageId: UUID().uuidString, kind: "image"),
                          parts: [media], imageDraftID: selection)
        try await store.enqueue(job, in: room, bytes: bytes)
        try await store.clearCache()
        try await store.clearCache()
        let retained = try await store.transferBytes(job.id)
        XCTAssertEqual(retained, bytes)
        let usage = try await store.usage()
        XCTAssertEqual(usage, ChatStorageUsage(pending: 4))
        try await store.discard(job)
        let empty = try await store.usage()
        XCTAssertEqual(empty, ChatStorageUsage())
    }

    func testOrphanedFileRecoveryIsIdempotent() throws {
        let db = try ChatDatabase(directory: nil)
        let path = try db.stage(Data("not public".utf8), outbound: true)
        let url = db.files.appending(path: path)
        XCTAssertNotEqual(try Data(contentsOf: url), Data("not public".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        try db.reclaim()
        try db.reclaim()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}

extension ChatStoreTests {
    func testLeaseOwnershipAndReadRetryIdentity() async throws {
        let store = try ChatStore(directory: nil)
        try await store.history(page, in: room)
        try await store.enqueue(job, in: room)
        let first = try await store.claim(job.id, owner: 2)
        let blocked = try await store.claim(job.id, owner: 3)
        try await store.release(job.id, owner: 3)
        let stillBlocked = try await store.claim(job.id, owner: 3)
        try await store.release(job.id, owner: 2)
        let next = try await store.claim(job.id, owner: 3)
        XCTAssertTrue(first && next)
        XCTAssertFalse(blocked || stillBlocked)
        try await store.markRead(10, room: room.id)
        let original = try await store.reads().first?.2
        try await store.markRead(10, room: room.id)
        let duplicate = try await store.reads().first?.2
        try await store.markRead(11, room: room.id)
        let newer = try await store.reads().first?.2
        XCTAssertNotNil(original)
        XCTAssertEqual(original, duplicate)
        XCTAssertNotEqual(original, newer)
    }
}

extension ChatStoreTests {
    @MainActor func testTeamEndsDuringChatAndDetailRefreshFails() async throws {
        let store = try ChatStore(directory: nil)
        var live = room
        live.type = "team"
        live.team = ChatPlanInfo(planId: key, routeVersionId: key, membershipEpoch: 1, members: [])
        try await store.history(page, in: live)
        let ended = ChatThread(roomId: live.id, type: "team", title: live.title, folder: "main",
                               unread: 0, pinned: false, muted: false, followed: false, lastReadSeq: "0",
                               visibilityRevision: 4, revision: 2, projectionRev: 2,
                               validUntil: "2026-12-13T04:00:00Z", membershipEpoch: 1, teamEnded: true)
        let snapshot = ChatInboxSync(state: "snapshot", nextToken: "new", hasMore: false,
                                     visibilityRevision: 4, serverTime: time, upserts: [ended],
                                     removals: [], invalidations: [])
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try encoder.encode(snapshot)
        let runtime = ChatRuntime(api: try client(), exchange: { _, path, _, _, _ in
            if path.hasSuffix("inbox/sync/") { return data }
            throw URLError(.notConnectedToInternet)
        }, store: store)
        defer { runtime.stop() }
        try await runtime.open(roomID: live.id)
        XCTAssertTrue(runtime.activeRoom?.chatAllowsSend == true)
        let sharing = ChatPublicShare()
        runtime.ownAvatarShare(sharing)
        sharing.start()
        XCTAssertNotNil(sharing.request)
        try await runtime.refreshThreads()
        let updated = try XCTUnwrap(runtime.activeRoom)
        XCTAssertTrue(updated.teamEnded == true)
        XCTAssertFalse(updated.chatAllowsSend)
        XCTAssertNil(updated.team?.routeVersionId)
        XCTAssertNil(sharing.request)
        let cached = try await store.room(live.id)
        XCTAssertNil(cached)
    }

    @MainActor func testExpiredTeamsRecoverFromUnchangedDeltaAndReadReceiptsPersist() async throws {
        let store = try ChatStore(directory: nil)
        let counts = ChatCounters(badge: 8, unreadThreads: 2, requestUnread: 0, counterRev: 2)
        var teams = ["a", "b"].map {
            ChatThread(roomId: $0, type: "team", title: $0, folder: "main", unread: 4, pinned: false,
                       muted: false, followed: false, lastReadSeq: "0", visibilityRevision: 2, revision: 1,
                       projectionRev: 2, validUntil: "2026-12-12T00:00:00Z")
        }
        var snapshot = ChatInboxSync(state: "snapshot", nextToken: "old", hasMore: false,
                                     visibilityRevision: 2, serverTime: time, upserts: teams,
                                     removals: [], invalidations: [], counters: counts)
        let expired = try await store.apply(snapshot, stream: "bootstrap", initial: true, limit: 30)
        XCTAssertTrue(expired.needsRepair)
        XCTAssertTrue(expired.threads.isEmpty)
        for i in teams.indices {
            teams[i].validUntil = "2026-12-13T04:00:00Z"
            teams[i].teamEnded = true
            teams[i].projectionRev = 3
        }
        snapshot.nextToken = "new"
        snapshot.upserts = teams
        snapshot.counters?.counterRev = 3
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let fresh = try encoder.encode(snapshot)
        var delta = ChatInboxSync(state: "unchanged", nextToken: "old", hasMore: false,
                                   visibilityRevision: 2, serverTime: time, upserts: [], removals: [], invalidations: [])
        let stale = try encoder.encode(delta)
        delta.nextToken = "new"
        let clean = try encoder.encode(delta)
        var modes: [String] = []
        let runtime = ChatRuntime(api: try client(), exchange: { _, _, _, body, _ in
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: String])
            modes.append(try XCTUnwrap(json["mode"]))
            return json["mode"] == "bootstrap" ? fresh : json["token"] == "old" ? stale : clean
        }, store: store)
        try await runtime.refreshThreads()
        XCTAssertEqual(modes, ["delta", "bootstrap"])
        XCTAssertEqual(runtime.badge, 8)
        XCTAssertEqual(runtime.threads.map(\.unread), [4,4])
        XCTAssertTrue(runtime.threads.allSatisfy { $0.teamEnded == true })
        XCTAssertFalse(runtime.inboxNeedsRepair)
        try await runtime.refreshThreads()
        XCTAssertEqual(modes, ["delta", "bootstrap", "delta"])
        for i in teams.indices {
            teams[i].unread = 0
            teams[i].lastReadSeq = "4"
            teams[i].revision += 1
            try await store.acknowledge(teams[i], requested: "4")
            let local = try await store.inbox(limit: 30)
            XCTAssertEqual(local.counters?.badge, i == 0 ? 4 : 0)
            XCTAssertFalse(local.needsRepair)
        }
        runtime.stop()
    }

    @MainActor func testInconsistentBadgeHasBoundedRecoveryAndNeverExposesExpiredContent() async throws {
        let store = try ChatStore(directory: nil)
        let broken = Data(#"{"state":"snapshot","has_more":false,"next_token":"first","visibility_revision":1,"upserts":[],"removals":[],"invalidations":[],"server_time":"2026-12-13T00:00:00Z","counters":{"badge":8,"unread_threads":2,"request_unread":0,"counter_rev":3}}"#.utf8)
        var modes: [String] = []
        let runtime = ChatRuntime(api: try client(), exchange: { _, _, _, body, _ in
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: String])
            modes.append(try XCTUnwrap(json["mode"]))
            return broken
        }, store: store)
        for _ in 0..<3 { try await runtime.refreshThreads() }
        XCTAssertTrue(runtime.inboxNeedsRepair)
        XCTAssertEqual(runtime.badge, 0)
        XCTAssertEqual(modes, ["bootstrap", "bootstrap", "delta", "delta"])
        runtime.stop()
    }
}

extension ChatStoreTests {
    @MainActor func testBottomIntentTracksGesturesNotLayoutChanges() {
        var tail = ChatTailPosition()
        tail.measure(.bottom)
        tail.measure(.away)
        XCTAssertTrue(tail.following)
        XCTAssertFalse(tail.showsReturn)
        XCTAssertFalse(tail.atBottom)
        tail.measure(.bottom)
        tail.gesture(true)
        tail.measure(.near)
        XCTAssertFalse(tail.following)
        XCTAssertFalse(tail.showsReturn)
        tail.measure(.away)
        tail.gesture(false)
        XCTAssertTrue(tail.showsReturn)
        tail.follow()
        XCTAssertFalse(tail.showsReturn)
        tail.measure(.bottom)
        XCTAssertTrue(tail.atBottom)
    }

    @MainActor func testBurstKeepsOrderDraftAndRowKeysWhileFirstReceiptIsDelayed() async throws {
        let store = try ChatStore(directory: nil)
        let chat = room
        try await store.history(page, in: chat)
        var requests: [String] = []
        let template = item
        let result = receipt
        @MainActor final class Gate { var open = false }
        let gate = Gate()
        let runtime = ChatRuntime(api: try client(), exchange: { method, path, _, data, id in
            guard method == "POST", path.hasSuffix("/messages/") else { throw URLError(.notConnectedToInternet) }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let body = try decoder.decode(ChatSend.self, from: XCTUnwrap(data))
            requests.append(id)
            while !gate.open { try await Task.sleep(for: .milliseconds(5)) }
            var msg = template
            msg.body = body.body
            msg.clientMessageId = id
            msg.id = UUID().uuidString
            msg.publishSeq = String(405 + requests.count)
            var sent = result
            sent.message = msg
            sent.messageId = msg.id
            sent.publishSeq = msg.publishSeq
            sent.clientMessageId = id
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            return try encoder.encode(sent)
        }, store: store)
        defer { runtime.stop() }
        runtime.activeRoom = chat
        let lines = ["好", "好", "出发", "等一下", "到了", "好", "第七条", "好"]
        let ids = lines.map { _ in UUID().uuidString.lowercased() }
        for (id, line) in zip(ids, lines) {
            runtime.saveDraft(line, for: chat.id)
            try runtime.submitText(ChatSend(clientMessageId: id, kind: "text", body: line), in: chat)
            XCTAssertEqual(runtime.draft(for: chat.id), "")
            XCTAssertEqual(runtime.transcript.last?.clientMessageId, id)
        }
        runtime.saveDraft("好", for: chat.id)
        try await awaitState { runtime.messages.count == lines.count && !requests.isEmpty }
        XCTAssertEqual(requests, [ids[0]])
        XCTAssertEqual(runtime.messages.compactMap(\.body), lines)
        let keys = runtime.messages.map(\.liveKey)
        gate.open = true
        try await awaitState { runtime.pending.isEmpty && runtime.workers.isEmpty }
        XCTAssertEqual(requests, ids)
        XCTAssertEqual(runtime.messages.map(\.liveKey), keys)
        XCTAssertEqual(runtime.messages.compactMap(\.body), lines)
        let draft = try await store.draft(chat.id)
        XCTAssertEqual(draft, "好")
        XCTAssertEqual(runtime.draft(for: chat.id), draft)
    }

    @MainActor func testSendImmediatelyBeforeBackgroundCommitsWithoutStartingNetwork() async throws {
        let store = try ChatStore(directory: nil)
        let current = room
        try await store.history(page, in: current)
        let runtime = ChatRuntime(api: try client(), exchange: { _, _, _, _, _ in
            XCTFail("后台不应继续发起发送请求")
            throw URLError(.notConnectedToInternet)
        }, store: store)
        runtime.activeRoom = current
        for text in ["第一条", "第二条"] {
            runtime.saveDraft(text, for: current.id)
            try runtime.submitText(ChatSend(clientMessageId: UUID().uuidString, kind: "text", body: text), in: current)
        }
        runtime.stop()
        for _ in 0..<100 {
            if try await store.jobs().count == 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let jobs = try await store.jobs()
        XCTAssertEqual(jobs.compactMap(\.command.body), ["第一条", "第二条"])
        let draft = try await store.draft(current.id)
        XCTAssertTrue(draft.isEmpty)
        XCTAssertTrue(runtime.workers.isEmpty)
    }

    #if targetEnvironment(simulator)
    @MainActor func testKeyboardStaysFocusedDuringRepeatedSends() async throws {
        let store = try ChatStore(directory: nil)
        var direct = room
        direct.type = "direct"
        direct.title = "小溪"
        direct.peer = ChatPeer(contactId: "test", author: ChatAuthor(id: "a", name: "小溪"),
                               isMutual: true, hasDialogue: true, chatMode: "mutual",
                               reserved: 0, canSend: true, foldMedia: false, relationRevision: 1)
        var initial = page
        let history = ["明天几点集合？", "七点半", "地铁站见", "从哪个口出来？", "东门，记得带水", "收到", "我带了登山杖", "那我带点吃的", "可以早点出发吗？", "没问题"]
        for seq in 1...56 {
            var row = item
            row.id = UUID().uuidString
            row.clientMessageId = UUID().uuidString
            row.publishSeq = String(seq)
            row.mine = seq % 3 == 0
            if !row.mine {
                row.author = direct.peer?.author
                row.clientMessageId = nil
            }
            row.body = history[(seq - 1) % history.count]
            initial.items.append(row)
        }
        try await store.history(initial, in: direct)
        let runtime = ChatRuntime(api: try client(), exchange: { _, _, _, _, _ in
            throw URLError(.notConnectedToInternet)
        }, store: store)
        runtime.transportOffline = true
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: NavigationStack { HikingChatConversation(roomID: direct.id) }
            .environment(runtime).environment(\.destinationAPI, runtime.destinationAPI)
            .environment(\.scenePhase, .active))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; runtime.stop() }
        func views(_ root: UIView) -> [UIView] { [root] + root.subviews.flatMap { views($0) } }
        try await awaitState { runtime.messages.count == 50 && views(window).contains { $0 is UIKeyInput } }
        let input = try XCTUnwrap(views(window).compactMap { $0 as? (UIView & UIKeyInput) }.first)
        XCTAssertTrue(input.becomeFirstResponder())
        try await Task.sleep(for: .milliseconds(850))
        let y = input.convert(input.bounds, to: window).minY
        let list = try XCTUnwrap(views(window).compactMap { $0 as? UIScrollView }.first { $0.contentSize.height > 1000 })
        @MainActor final class KeyboardObserver: NSObject {
            var hides = 0
            @objc func willHide(_ note: Notification) { hides += 1 }
        }
        let observer = KeyboardObserver()
        NotificationCenter.default.addObserver(observer, selector: #selector(KeyboardObserver.willHide(_:)),
                                               name: UIResponder.keyboardWillHideNotification, object: nil)
        defer { NotificationCenter.default.removeObserver(observer) }
        let lines = ["那就七点", "好", "好", "明天见"]
        for (index, word) in lines.enumerated() {
            input.insertText(word)
            try await Task.sleep(for: .milliseconds(180))
            XCTAssertEqual(runtime.draft(for: direct.id), word)
            let send = try XCTUnwrap(views(window).first { $0.accessibilityIdentifier == "chat.send" } as? UIButton)
            send.sendActions(for: .touchUpInside)
            XCTAssertEqual(runtime.draft(for: direct.id), "")
            var height: CGFloat?
            for frame in 0..<18 {
                try await Task.sleep(for: .milliseconds(16))
                XCTAssertTrue(input.isFirstResponder)
                XCTAssertEqual(input.convert(input.bounds, to: window).minY, y, accuracy: 1)
                if frame == 8 {
                    // Replace the optimistic row with a different server ID and hydrated author.
                    height = list.contentSize.height
                    var row = item
                    row.id = UUID().uuidString
                    row.author = ChatAuthor(id: "me", name: "我")
                    row.body = word
                    row.clientMessageId = try XCTUnwrap(runtime.messages.last?.clientMessageId)
                    row.publishSeq = String(406 + index)
                    var ack = receipt
                    ack.message = row
                    ack.messageId = row.id
                    ack.publishSeq = row.publishSeq
                    ack.clientMessageId = try XCTUnwrap(row.clientMessageId)
                    try await store.settle(ack, room: direct.id)
                    try await runtime.publish(direct)
                }
                if let height {
                    XCTAssertEqual(list.contentSize.height, height, accuracy: 1)
                    XCTAssertEqual(list.bounds.maxY, height, accuracy: 1)
                }
            }
            XCTAssertFalse(input.hasText)
            XCTAssertFalse(views(window).contains { $0.accessibilityIdentifier == "chat.returnToBottom" && !$0.isHidden })
        }
        XCTAssertEqual(observer.hides, 0)
        XCTAssertEqual(runtime.messages.suffix(lines.count).compactMap(\.body), lines)
        XCTAssertTrue(runtime.pending.isEmpty)
    }
    #endif
}

extension ChatStoreTests {
    private struct PhotoCoverHarness: View {
        let tap: ChatPreviewSelection
        @Namespace private var photoTransition
        @State private var selection: ChatPreviewSelection?
        @State private var opened = false
        var body: some View {
            Image(uiImage: tap.thumbnail).resizable().frame(width: 80, height: 60)
                .matchedTransitionSource(id: tap.attachment.id, in: photoTransition)
                .imagePreviewPresentation(item: $selection, sourceID: \.attachment.id, in: photoTransition) { item in
                    ChatPhotoPreview(selection: item)
                }
                .task {
                    guard !opened else { return }
                    opened = true
                    try? await Task.sleep(for: .milliseconds(80))
                    selection = tap
                }
        }
    }

    @MainActor func testFirstPhotoCoverRendersCachedImageAndClosesOnRevocation() async throws {
        let store = try ChatStore(directory: nil)
        let runtime = ChatRuntime(api: try client(), exchange: { _, _, _, _, _ in
            XCTFail("A valid local picture must not ask for a new link")
            throw ChatFailure.image
        }, store: store)
        defer { runtime.stop() }
        var current = room
        current.serverTime = Date().ISO8601Format()
        runtime.activeRoom = current
        var message = item
        let attachment = ChatAttachment(id: UUID().uuidString, source: "album", width: 80, height: 60)
        message.kind = "image"
        message.media = attachment
        message.expiresAt = Date().addingTimeInterval(3600).ISO8601Format()
        let history = ChatHistory(items: [message], watermark: "406", visibilityRevision: 4, serverTime: current.serverTime)
        try await store.history(history, in: current)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 60)).image { context in
            UIColor.systemGreen.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
        }
        let data = try XCTUnwrap(image.pngData())
        let full = ChatLink(mediaId: attachment.id, variant: "display", available: true,
                            readValidUntil: message.expiresAt)
        try await store.saveMedia(data, link: full, room: current.id, messageID: message.id)
        try await runtime.publish(current)
        let tap = ChatPreviewSelection(attachment: attachment, message: message, room: current.id,
            visibility: current.visibilityRevision, archive: runtime.archiveRevision,
            generation: runtime.generation, thumbnail: image)
        XCTAssertTrue(tap.isValid(in: runtime))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: PhotoCoverHarness(tap: tap).environment(runtime))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        func camera(_ view: UIView?) -> Bool {
            guard let view else { return false }
            if view.next is SecondCameraUIKitImagePreviewViewController { return true }
            return view.subviews.contains(where: { camera($0) })
        }
        for _ in 0..<75 where !camera(host.presentedViewController?.view) {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(camera(host.presentedViewController?.view))
        runtime.activeRoom?.visibilityRevision += 1
        for _ in 0..<60 where host.presentedViewController != nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNil(host.presentedViewController)
    }
}

#if targetEnvironment(simulator)
extension ChatStoreTests {
    @MainActor func testDestinationShortTranscriptAndEmojiKeyboard() async throws {
        try await verifyShortChat("destination")
    }

    @MainActor func testTeamShortTranscriptAndEmojiKeyboard() async throws {
        try await verifyShortChat("team")
    }

    @MainActor func testDirectShortTranscriptAndEmojiKeyboard() async throws {
        try await verifyShortChat("direct")
    }

    @MainActor private func verifyShortChat(_ kind: String) async throws {
        let store = try ChatStore(directory: nil)
        var chat = room
        chat.type = kind
        chat.title = kind == "direct" ? "小溪" : kind == "team" ? "大蜀山徒步队" : "大蜀山"
        if kind == "direct" {
            chat.peer = ChatPeer(contactId: "test", author: ChatAuthor(id: "a", name: "小溪"),
                                 isMutual: true, hasDialogue: true, chatMode: "mutual",
                                 reserved: 0, canSend: true, foldMedia: false, relationRevision: 1)
        } else if kind == "team" {
            chat.team = ChatPlanInfo(planId: "plan", membershipEpoch: 1, members: [])
        }
        var history = page
        history.nextCursor = nil
        for (index, line) in ["你好呀", "今天去爬山吗", "哈哈哈"].enumerated() {
            var row = item
            row.id = UUID().uuidString
            row.clientMessageId = UUID().uuidString
            row.publishSeq = String(index + 1)
            row.body = line
            history.items.append(row)
        }
        try await store.history(history, in: chat)
        let runtime = ChatRuntime(api: try client(), exchange: { _, _, _, _, _ in
            throw URLError(.notConnectedToInternet)
        }, store: store)
        runtime.transportOffline = true
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: NavigationStack { HikingChatConversation(roomID: chat.id) }
            .environment(runtime).environment(\.destinationAPI, runtime.destinationAPI)
            .environment(\.scenePhase, .active))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; runtime.stop() }
        func views(_ root: UIView) -> [UIView] { [root] + root.subviews.flatMap { views($0) } }
        func find(_ id: String) -> UIView? { views(window).first { $0.accessibilityIdentifier == id } }
        try await awaitState { find("chat.composer") != nil && runtime.messages.count == 3 }
        let input = try XCTUnwrap(find("chat.composer") as? UITextView)
        let list = try XCTUnwrap(find("chat.timeline") as? UICollectionView)
        XCTAssertTrue(input.becomeFirstResponder())
        try await Task.sleep(for: .milliseconds(800))
        let inputY = input.convert(input.bounds, to: window).minY
        let surface = try XCTUnwrap(list.superview)
        func keyboardTop() -> CGFloat {
            surface.convert(surface.keyboardLayoutGuide.layoutFrame, to: window).minY
        }
        let hasSoftwareKeyboard = window.bounds.maxY - keyboardTop() > 130
        let inputGap = keyboardTop() - input.convert(input.bounds, to: window).maxY
        XCTAssertGreaterThanOrEqual(inputGap, 0)
        XCTAssertLessThanOrEqual(inputGap, 14)
        let initial = try XCTUnwrap(list.cellForItem(at: IndexPath(item: 0, section: 0)))
        let origin = initial.convert(initial.bounds, to: window).minY
        let originalHeight = input.bounds.height
        let firstKey = initial.accessibilityIdentifier
        XCTAssertTrue(list.clipsToBounds)
        XCTAssertLessThan(list.contentSize.height, list.bounds.height)
        func checkGeometry() throws {
            XCTAssertTrue(input.isFirstResponder)
            XCTAssertEqual(keyboardTop() - input.convert(input.bounds, to: window).maxY, inputGap, accuracy: 1)
            let cells = list.visibleCells.sorted { $0.frame.minY < $1.frame.minY }
            guard let first = cells.first else { return XCTFail("消息列表在过渡中变空") }
            if list.contentSize.height <= list.bounds.height {
                XCTAssertEqual(list.contentOffset.y, 0, accuracy: 1)
                XCTAssertEqual(first.accessibilityIdentifier, firstKey)
                XCTAssertEqual(first.convert(first.bounds, to: window).minY, origin, accuracy: 1)
                XCTAssertEqual(cells.count, list.numberOfItems(inSection: 0))
            }
            for (one, two) in zip(cells, cells.dropFirst()) {
                let a = one.layer.presentation()?.frame ?? one.frame
                let b = two.layer.presentation()?.frame ?? two.frame
                XCTAssertLessThanOrEqual(a.maxY, b.minY + 1)
            }
            XCTAssertLessThanOrEqual(list.contentSize.height - list.bounds.maxY, 1)
            XCTAssertLessThanOrEqual(list.convert(list.bounds, to: window).maxY, input.convert(input.bounds, to: window).minY)
        }
        func sample(_ count: Int) async throws {
            for _ in 0..<count {
                try await Task.sleep(for: .milliseconds(16))
                try checkGeometry()
            }
        }
        func tap(_ id: String) throws {
            let button = try XCTUnwrap(find(id) as? UIButton)
            XCTAssertTrue(button.isEnabled)
            button.sendActions(for: .touchUpInside)
        }
        let lines = ["哈哈哈宝宝", "到门口了", "好", "🏕️"]
        for (index, line) in lines.enumerated() {
            if index == 3 {
                try tap("chat.emoji")
                try await sample(26)
                let panel = try XCTUnwrap(input.inputView as? ChatEmojiKeyboard)
                let symbol = try XCTUnwrap(views(panel).first { $0.accessibilityIdentifier == "chat.emoji." + line } as? UIButton)
                symbol.sendActions(for: .touchUpInside)
            } else {
                input.insertText(line)
            }
            try await Task.sleep(for: .milliseconds(130))
            XCTAssertEqual(runtime.draft(for: chat.id), line)
            try tap("chat.send")
            XCTAssertEqual(runtime.transcript.count, 4 + index)
            XCTAssertEqual(runtime.transcript.last?.body, line)
            try await sample(8)
            let staged = try XCTUnwrap(runtime.messages.last)
            var row = item
            row.id = UUID().uuidString
            row.clientMessageId = try XCTUnwrap(staged.clientMessageId)
            row.body = line
            row.publishSeq = String(406 + index)
            row.author = ChatAuthor(id: "me", name: "我")
            var ack = receipt
            ack.message = row
            ack.messageId = row.id
            ack.publishSeq = row.publishSeq
            ack.clientMessageId = try XCTUnwrap(row.clientMessageId)
            try await store.settle(ack, room: chat.id)
            try await runtime.publish(chat)
            try await sample(20)
            XCTAssertEqual(runtime.transcript.count, 4 + index)
            if index < 3 || hasSoftwareKeyboard {
                XCTAssertEqual(input.convert(input.bounds, to: window).minY, inputY, accuracy: 1)
            } else {
                XCTAssertLessThan(input.convert(input.bounds, to: window).minY, inputY)
            }
            XCTAssertEqual(input.bounds.height, originalHeight, accuracy: 1)
        }
        try tap("chat.keyboard")
        try await sample(26)
        XCTAssertNil(input.inputView)
        // A Chinese keyboard may return without its candidate strip. The
        // invariant is the gap to the system guide, not a fixed screen Y.
        XCTAssertEqual(window.bounds.maxY - keyboardTop() > 130, hasSoftwareKeyboard)
        XCTAssertEqual(runtime.messages.suffix(lines.count).compactMap(\.body), lines)
        XCTAssertTrue(runtime.pending.isEmpty)
        input.insertText("到山脚了\n我穿蓝色外套\n东门见")
        try await sample(12)
        XCTAssertGreaterThan(input.bounds.height, originalHeight + 20)
        try tap("chat.send")
        try await sample(18)
        XCTAssertFalse(input.hasText)
        XCTAssertEqual(input.bounds.height, originalHeight, accuracy: 1)
        XCTAssertEqual(runtime.transcript.last?.body, "到山脚了\n我穿蓝色外套\n东门见")
    }
}
#endif

extension ChatStoreTests {
    func testFoldedMediaDoesNotBreakHistoryAndAlbumUsesOnlyNewWireKeys() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let folded = try decoder.decode(ChatAttachment.self, from: Data(#"{"ordinal":0,"visibility":"folded"}"#.utf8))
        XCTAssertEqual(folded.visibility, "folded")
        let visible = try decoder.decode(ChatAttachment.self, from: Data(#"{"media_id":"p1","source":"camera","width":140,"height":120,"ordinal":1,"visibility":"visible"}"#.utf8))
        XCTAssertEqual(visible.id, "p1")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let command = ChatSend(clientMessageId: key, kind: "album", mediaIds: ["second","first"], presentation: "rows")
        let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(command)) as? [String:Any])
        XCTAssertNil(wire["media_id"])
        XCTAssertEqual(wire["media_ids"] as? [String], ["second","first"])
        XCTAssertEqual(wire["presentation"] as? String, "rows")
    }

    @MainActor func testAlbumRecoveryReplacesOnlyExpiredSiblingBeforeSingleOrderedPublish() async throws {
        let store = try ChatStore(directory: nil)
        var group = room
        group.capabilities.append("image")
        try await store.history(page, in: group)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let expiry = Date().addingTimeInterval(600).ISO8601Format()
        let transport = ImageTransport()
        let ids = (0..<4).map { _ in UUID().uuidString.lowercased() }
        var allocations = [String]()
        var sent = [ChatSend]()
        let runtime = ChatRuntime(api: try client(), exchange: { method,path,_,data,_ in
            if path.contains("/receipts/") { throw DestinationAPIError.http(404, "NOT_FOUND") }
            if method == "GET", path.hasPrefix("rooms/") { return try encoder.encode(group) }
            if path.hasSuffix("/messages/") {
                XCTAssertEqual(transport.steps, ["allocate", "put"])
                sent.append(try decoder.decode(ChatSend.self, from: XCTUnwrap(data)))
                return try encoder.encode(self.receipt)
            }
            if path.hasPrefix("inbox/") { throw ChatFailure.permission }
            var media = ChatMedia(mediaId: ids[3], state: "ready", phase: "ready", retryable: false,
                                  expiresAt: expiry, upload: nil, generation: 1)
            if method == "GET", path.hasPrefix("media/") {
                media.mediaId = try XCTUnwrap(ids.first(where: { path == "media/\($0)/" }))
                if media.mediaId == ids[1] { media.state = "expired" }
                if media.mediaId == ids[0] { try await Task.sleep(for: .milliseconds(100)) }
            } else if path.hasSuffix("/media/") {
                let part = try decoder.decode(ChatAllocateMediaBody.self, from: XCTUnwrap(data))
                allocations.append(part.clientMediaId)
                media = try transport.grant(id: ids[3], for: part, generation: 2)
            } else {
                XCTFail("Unexpected album request \(method) \(path)")
                throw ChatFailure.protocolMismatch
            }
            return try encoder.encode(media)
        }, store: store)
        runtime.activeRoom = group
        runtime.imageOffline = true
        defer { runtime.stop() }
        transport.install(on: runtime)
        let bytes = try await ChatMediaTransfer.jpeg(photo())
        try await runtime.submitAlbum([bytes,bytes,bytes], sources: ["camera","album","camera"], highQuality: false,
            grouped: true, metadata: ChatSend(clientMessageId: key, kind: "image", body: "云海"),
            room: group, originalDraft: "", epoch: runtime.generation)
        let jobs = try await store.jobs()
        let job = try XCTUnwrap(jobs.first)
        for i in 0..<3 { try await store.progress(job.id, ordinal: i, mediaID: ids[i], ready: true) }
        runtime.imageOffline = false
        await runtime.resumeJobs()
        try await awaitState { !sent.isEmpty && runtime.pending[self.key] == nil }
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.mediaIds, [ids[0],ids[3],ids[2]])
        XCTAssertEqual(sent.first?.presentation, "stack")
        XCTAssertEqual(transport.steps, ["allocate", "put"])
        XCTAssertEqual(sent.first?.uploadGenerations, [1, 2, 1])
        XCTAssertEqual(allocations.count, 1)
        XCTAssertNotEqual(allocations.first, job.parts[1].clientMediaId)
        let usage = try await store.usage()
        XCTAssertEqual(usage.pending, 0)
    }

    @MainActor func testAlbumOfflineQueueOrderAndAtomicCleanup() async throws {
        let store = try ChatStore(directory: nil)
        var group = room
        group.capabilities.append("image")
        try await store.history(page, in: group)
        let runtime = ChatRuntime(api: try client(), exchange: { _,_,_,_,_ in
            XCTFail("离线时禁止上传"); throw ChatFailure.upload
        }, store: store)
        runtime.activeRoom = group
        runtime.imageOffline = true
        let bytes = try await ChatMediaTransfer.jpeg(photo())
        let command = ChatSend(clientMessageId: key, kind: "image", body: "山顶")
        try await runtime.submitAlbum([bytes,bytes,bytes], sources: ["camera","album","camera"], highQuality: true,
            grouped: false, metadata: command, room: group, originalDraft: "", epoch: runtime.generation)
        let jobs = try await store.jobs()
        XCTAssertEqual(jobs.count, 1)
        let job = try XCTUnwrap(jobs.first)
        XCTAssertEqual(job.parts.map(\.source), ["camera","album","camera"])
        XCTAssertEqual(Set(job.parts.map(\.clientMediaId)).count, 3)
        XCTAssertTrue(job.parts.allSatisfy { $0.quality == "high" })
        XCTAssertEqual(job.command.presentation, "rows")
        XCTAssertEqual(job.command.kind, "album")
        XCTAssertEqual(job.command.body, "山顶")
        XCTAssertNil(job.command.mediaIds)
        for i in 0..<3 {
            let part = try await store.transferBytes(job.id, ordinal: i)
            XCTAssertEqual(part, bytes)
        }
        try await store.progress(job.id, ordinal: 1, mediaID: "photo", ready: true)
        let state = try await store.transferState(job.id, ordinal: 1)
        XCTAssertTrue(state.ready)
        let other = try await store.transferState(job.id, ordinal: 0)
        XCTAssertNil(other.id)
        try await store.discard(job)
        let usage = try await store.usage()
        XCTAssertEqual(usage.pending, 0)
        runtime.stop()
    }

    func testAlbumBatchRollbackPreservesDraftWhenOneFileIsInvalid() async throws {
        let store = try ChatStore(directory: nil)
        try await store.history(page, in: room)
        try await store.saveDraft("保留", room: room.id)
        let parts = (0..<2).map { i in
            ChatAllocateMediaBody(clientMediaId: UUID().uuidString, mime: "image/jpeg", bytes: 1,
                                  sha256: ChatDatabase.fingerprint(Data([UInt8(i)])), source: "album")
        }
        let job = ChatJob(room: room.id, command: ChatSend(clientMessageId: key, kind: "album"), parts: parts)
        do {
            try await store.enqueue(job, in: room, files: [Data([0]),Data([2])], consumeDraft: true)
            XCTFail("数据不匹配时不能生成部分图组")
        } catch ChatFailure.image {}
        let jobs = try await store.jobs()
        let draft = try await store.draft(room.id)
        XCTAssertTrue(jobs.isEmpty)
        XCTAssertEqual(draft, "保留")
    }

    func testScheduledCacheVersionsAndPrivateCursorAreAtomic() async throws {
        let store = try ChatStore(directory: nil)
        try await store.history(page, in: room)
        func scheduled(_ version: Int) -> ChatScheduled {
            ChatScheduled(scheduleId: key, version: version, state: "scheduled", sendAt: time, body: "出发", roomId: room.id)
        }
        try await store.storeSchedules([scheduled(2)], in: room, after: nil, replace: true)
        try await store.storeSchedules([scheduled(1)], in: room, after: nil, replace: false)
        let cached = try await store.cachedSchedules(in: room)
        XCTAssertEqual(cached, [scheduled(2)])
        var changedRoom = room
        changedRoom.visibilityRevision += 1
        let expired = try await store.cachedSchedules(in: changedRoom)
        XCTAssertTrue(expired.isEmpty)
        let change = ChatPrivateChanges.Change(kind:"schedule",entityId:key,op:"upsert",roomId:room.id)
        let malformed = ChatPrivateChanges.Change(kind:"hidden",entityId:key,op:"upsert",roomId:nil)
        do {
            try await store.applyPrivate(.init(changes:[change,malformed],cursor:"bad",hasMore:false), after:nil)
            XCTFail("无效批次不应推进游标")
        } catch ChatFailure.protocolMismatch {}
        let preserved = try await store.cachedSchedules(in: room)
        XCTAssertEqual(preserved,cached)
        try await store.applyPrivate(.init(changes:[change],cursor:"next",hasMore:false), after:nil)
        let cleared = try await store.cachedSchedules(in: room)
        XCTAssertTrue(cleared.isEmpty)
        do {
            try await store.storeSchedules([scheduled(1)], in: room, after: nil, replace: true)
            XCTFail("旧请求不得覆盖更新后的私有投影")
        } catch ChatFailure.stale {}
        try await store.resetPrivate(after: "next")
        let reset = try await store.privateCursor()
        XCTAssertNil(reset)
    }

    func testPrivateHideCannotBeUndoneByReplayedHistory() async throws {
        let store = try ChatStore(directory: nil)
        var original = page
        original.items = [item]; original.watermark = item.publishSeq
        try await store.history(original, in: room)
        let delta = ChatPrivateChanges(changes: [.init(kind: "hidden", entityId: item.id, op: "upsert", roomId: room.id)],
                                       cursor: "v2", hasMore: false)
        try await store.applyPrivate(delta, after: nil)
        try await store.history(original, in: room)
        let snapshot = try await store.timeline(room)
        XCTAssertTrue(snapshot.messages.isEmpty)
        let cursor = try await store.privateCursor()
        XCTAssertEqual(cursor, "v2")
    }
}

extension ChatStoreTests {
    @MainActor private func senderFixture(_ store: ChatStore, count: Int = 1) async throws -> (ChatReceipt, Data) {
        let photo = try await ChatMediaTransfer.jpeg(photo())
        let parts = try await ChatMediaTransfer.describe(Array(repeating: photo, count: count),
                                                          sources: Array(repeating: "album", count: count), high: true)
        try await store.history(page, in: room)
        let kind = count == 1 ? "image" : "album"
        let pending = ChatJob(room: room.id, command: ChatSend(clientMessageId: key, kind: kind),
                              parts: parts, preview: photo)
        try await store.enqueue(pending, in: room, files: Array(repeating: photo, count: count))
        var attachments: [ChatAttachment] = []
        for (index, part) in parts.enumerated() {
            let id = UUID().uuidString.lowercased()
            try await store.progress(key, ordinal: index, mediaID: id, ready: true)
            let proof = ChatSenderPreview(clientMediaId: part.clientMediaId, sha256: part.sha256,
                                          byteCount: part.bytes, readValidUntil: "2026-12-13T02:05:00Z")
            attachments.append(ChatAttachment(id:id, source:"album", width:30, height:24, ordinal:index,
                quality:"high", availableVariants:["thumb","display","high"], version:1,
                visibility:"visible", senderPreview:proof))
        }
        var result = receipt
        result.message?.kind = kind
        result.message?.attachments = attachments
        return (result, photo)
    }

    @MainActor func testSenderPreviewHandoffDoesNotRequestLinksOrDuplicateStorage() async throws {
        let store = try ChatStore(directory:nil)
        let (ack, bytes) = try await senderFixture(store, count:2)
        let runtime = ChatRuntime(api:try client(), exchange:{ _,_,_,_,_ in
            XCTFail("Local sender display must not request a signed link")
            throw ChatFailure.permission
        }, store:store)
        runtime.activeRoom = room
        defer { runtime.stop() }
        try await runtime.publish(room)
        XCTAssertNotNil(runtime.imagePreviews[key])
        let images = try XCTUnwrap(ack.message?.attachments)
        var event = publication
        event.message = ack.message
        try await store.events(.init(events:[event], scannedThrough:"411", watermark:"411",
                                     hasMore:false, visibilityRevision:4), in:room, after:405)
        try await store.settle(ack, room:room.id)
        try await runtime.publish(room)
        XCTAssertNotNil(runtime.imagePreviews[key])
        XCTAssertNil(runtime.pending[key])
        for image in images {
            for variant in ["thumb","display","high"] {
                let local = try await ChatPublishedImage.load(variant, id:image.id, runtime:runtime)
                XCTAssertNotNil(UIImage(data:local))
                if variant == "high" { XCTAssertEqual(local, bytes) }
            }
            let raw = try await store.media(image.id, variant:"sender", room:room.id)
            XCTAssertNil(raw)
        }
        let usage = try await store.usage()
        XCTAssertEqual(usage.pictures, Int64(bytes.count * 2))
        XCTAssertEqual(usage.pending, 0)
        try await runtime.clearCache(room:room.id,variant:"display")
        let cleared = try await store.cacheBytes()
        XCTAssertEqual(cleared, 0)
        XCTAssertNil(runtime.imagePreviews[key])
    }

    @MainActor func testSenderPreviewRejectsUnconfirmedOrOutOfScopeMedia() async throws {
        for failure in ["missing", "wrongDigest", "folded", "expired", "wrongOrdinal", "wrongAllocation"] {
            let store = try ChatStore(directory:nil)
            var (ack, _) = try await senderFixture(store)
            var image = try XCTUnwrap(ack.message?.media)
            let proof = try XCTUnwrap(image.senderPreview)
            switch failure {
            case "missing": image.senderPreview = nil
            case "folded": image.visibility = "folded"
            case "wrongOrdinal": image.ordinal = 2
            default:
                image.senderPreview = ChatSenderPreview(
                    clientMediaId:failure == "wrongAllocation" ? UUID().uuidString : proof.clientMediaId,
                    sha256:failure == "wrongDigest" ? String(repeating:"a", count:64) : proof.sha256,
                    byteCount:proof.byteCount, readValidUntil:failure == "expired" ? "2020-01-01T00:00:00Z" : proof.readValidUntil)
            }
            ack.message?.media = image
            try await store.settle(ack, room:room.id)
            let usage = try await store.usage()
            XCTAssertEqual(usage.total + usage.pending, 0, failure)
        }
    }

    @MainActor func testSenderPreviewSurvivesReopenButNotRevocation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { ChatDatabase.removeAccount(at:directory) }
        let store = try ChatStore(directory:directory)
        let (ack, _) = try await senderFixture(store)
        try await store.settle(ack, room:room.id)
        let reopened = try ChatStore(directory:directory)
        let attachment = try XCTUnwrap(ack.message?.media)
        let data = try await reopened.senderRendition(id:attachment.id,room:room,variant:"thumb")
        XCTAssertNotNil(data)
        let removal = ChatEvent(seq:"410", kind:"message.removed", subjectId:item.id, version:3)
        try await reopened.events(.init(events:[removal],scannedThrough:"410",watermark:"410",hasMore:false,
                                         visibilityRevision:4),in:room,after:405)
        try await reopened.settle(ack,room:room.id)
        let gone = try await reopened.senderRendition(id:attachment.id,room:room,variant:"thumb")
        XCTAssertNil(gone)
        let cached = try await reopened.cacheBytes()
        XCTAssertEqual(cached, 0)
    }
}

extension ChatStoreTests {
    /// Render synchronously before the asynchronous image task can finish.
    /// A placeholder, spinner or blank frame instead of our green fixture fails this check.
    @MainActor func testSenderPreviewFirstFrameIsPresentBeforeAndAfterAck() async throws {
        let store = try ChatStore(directory:nil)
        let (ack, _) = try await senderFixture(store)
        let runtime = ChatRuntime(api:try client(), exchange:{ _,_,_,_,_ in
            XCTFail("Rendering the first frame should not request media")
            throw ChatFailure.permission
        }, store:store)
        runtime.activeRoom = room
        defer { runtime.stop() }
        for confirmed in [false,true] {
            if confirmed { try await store.settle(ack, room:room.id) }
            try await runtime.publish(room)
            let message = try XCTUnwrap(runtime.messages.first)
            let attachment = try XCTUnwrap(message.media)
            let view = ChatImage(attachment:attachment,hiddenInitially:false,message:message,tile:100)
                .environment(runtime).frame(width:100,height:100)
            let frame = try chatFirstFrame(view, side: 100)
            let pixel = try XCTUnwrap(frame.cropping(to:CGRect(x:50,y:50,width:1,height:1)))
            var colors = [UInt8](repeating:0,count:4)
            try colors.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(CGContext(data:buffer.baseAddress,width:1,height:1,bitsPerComponent:8,
                    bytesPerRow:4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(pixel, in:CGRect(x:0,y:0,width:1,height:1))
            }
            XCTAssertGreaterThan(Int(colors[1]), Int(colors[0])+70)
            XCTAssertGreaterThan(Int(colors[1]), Int(colors[2])+70)
        }
    }
}

extension ChatStoreTests {
    @MainActor func testSenderPreviewWireRenewalRequiresNewServerGrant() async throws {
        let store = try ChatStore(directory:nil)
        let (ack, _) = try await senderFixture(store)
        try await store.settle(ack, room:room.id)
        var message = try XCTUnwrap(ack.message)
        let first = try XCTUnwrap(message.media)
        let proof = try XCTUnwrap(first.senderPreview)
        let json = """
        {"media_id":"\(first.id)","source":"album","width":30,"height":24,"ordinal":0,"quality":"high",
         "available_variants":["thumb","display","high"],"visibility":"visible","version":1,
         "sender_preview":{"client_media_id":"\(proof.clientMediaId)","sha256":"\(proof.sha256)",
            "byte_count":\(proof.byteCount),"read_valid_until":"2026-12-13T02:09:00Z"}}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        message.media = try decoder.decode(ChatAttachment.self,from:Data(json.utf8))
        XCTAssertEqual(message.media?.senderPreview?.clientMediaId, proof.clientMediaId)
        try await store.history(.init(items:[message],watermark:"406",visibilityRevision:4,
                                      serverTime:"2026-12-13T02:04:01Z"), in:room)
        try await store.history(.init(items:[],watermark:"406",visibilityRevision:4,
                                      serverTime:"2026-12-13T02:06:00Z"), in:room)
        let accessible = try await store.senderRendition(id:first.id,room:room,variant:"display")
        XCTAssertNotNil(accessible)
        message.media?.senderPreview = nil
        try await store.history(.init(items:[message],watermark:"406",visibilityRevision:4,
                                      serverTime:"2026-12-13T02:06:01Z"), in:room)
        let denied = try await store.senderRendition(id:first.id,room:room,variant:"display")
        XCTAssertNil(denied)
        let removed = try await store.cacheBytes()
        XCTAssertEqual(removed,0)
    }
}

extension ChatStoreTests {
    @MainActor func testThumbnailSingleDecodeReentryAndClear() async throws {
        let store = try ChatStore(directory:nil)
        let (ack, _) = try await senderFixture(store)
        try await store.settle(ack, room:room.id)
        let image = try XCTUnwrap(ack.message?.media)
        let runtime = ChatRuntime(api:try client(), exchange:{ _,_,_,_,_ in
            XCTFail("Thumb hits and warm misses must stay local")
            throw ChatFailure.permission
        }, store:store)
        runtime.activeRoom = room
        defer { runtime.stop() }
        try await runtime.publish(room)
        XCTAssertNil(runtime.cachedThumbnail(image,pixels:320))
        let requests = (0..<20).map { _ in Task { try await runtime.thumbnail(image,pixels:320) } }
        let first = try await requests[0].value
        for request in requests {
            let frame = try await request.value
            XCTAssertTrue(frame === first)
        }
        XCTAssertEqual(runtime.thumbnailMetrics.decodes,1)
        XCTAssertTrue(first === runtime.cachedThumbnail(image,pixels:320))
        var newer = image
        newer.version = 2
        XCTAssertNil(runtime.cachedThumbnail(newer,pixels:320))
        runtime.close()
        XCTAssertNil(runtime.cachedThumbnail(image,pixels:320))
        runtime.activeRoom = room
        try await runtime.publish(room)
        XCTAssertTrue(first === runtime.cachedThumbnail(image,pixels:320))
        try await runtime.clearCache(room:room.id)
        await runtime.warmThumbnail(image,pixels:320)
        XCTAssertNil(runtime.cachedThumbnail(image,pixels:320))
        XCTAssertEqual(runtime.thumbnailMetrics.bytes,0)
    }

    @MainActor func testThumbnailExactExpiryAndSameVersionRevocation() async throws {
        let store = try ChatStore(directory:nil)
        let (ack, _) = try await senderFixture(store,count:2)
        try await store.settle(ack, room:room.id)
        var message = try XCTUnwrap(ack.message)
        let photos = try XCTUnwrap(message.attachments)
        let runtime = ChatRuntime(api:try client(), exchange:{ _,_,_,_,_ in
            XCTFail("Preheating must never request a media link")
            throw ChatFailure.permission
        }, store:store)
        runtime.activeRoom = room
        defer { runtime.stop() }
        try await runtime.publish(room)
        for photo in photos { await runtime.warmThumbnail(photo,pixels:320) }
        let first = try XCTUnwrap(runtime.cachedThumbnail(photos[0],pixels:320))
        XCTAssertEqual(runtime.thumbnailMetrics.warmHits,1)
        let revisions = photos.map { runtime.thumbnailRevision(for:$0) }
        let frameKey = try XCTUnwrap(runtime.thumbnailFrames.key(photos[0],pixels:320,room:room))
        runtime.thumbnailFrames.insert(first,key:frameKey,until:Date().addingTimeInterval(0.1),warmed:false)
        try await Task.sleep(for:.milliseconds(250))
        XCTAssertNil(runtime.cachedThumbnail(photos[0],pixels:320))
        XCTAssertNotEqual(runtime.thumbnailRevision(for:photos[0]),revisions[0])
        XCTAssertEqual(runtime.thumbnailRevision(for:photos[1]),revisions[1])
        XCTAssertNotNil(runtime.cachedThumbnail(photos[1],pixels:320))
        message.attachments?[1].senderPreview = nil
        try await store.history(.init(items:[message],watermark:"406",visibilityRevision:4,serverTime:time), in:room)
        try await runtime.publish(room)
        XCTAssertNil(runtime.cachedThumbnail(photos[1],pixels:320))
    }
}

extension ChatStoreTests {
    private actor UploadProbe {
        var counts = [0, 0]
        func start(_ index: Int) -> Int {
            counts[index] += 1
            return counts[index]
        }
    }

    @MainActor func testPhotoRetryReusesConfirmedPartAndSubmitsOneIntent() async throws {
        let store = try ChatStore(directory: nil)
        var group = room
        group.capabilities.append("image")
        try await store.history(page, in: group)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let transport = ImageTransport()
        let ids = (0..<2).map { _ in UUID().uuidString.lowercased() }
        var grants = [ChatMedia]()
        let probe = UploadProbe()
        let runtime = ChatRuntime(api: try client(), exchange: { method, path, _, data, requestKey in
            if path.contains("/receipts/") { throw DestinationAPIError.http(404, "NOT_FOUND") }
            if method == "GET", path == "rooms/\(group.id)/" { return try encoder.encode(group) }
            if path.hasSuffix("/media-batch/") {
                let body = try decoder.decode([String: [ChatAllocateMediaBody]].self, from: XCTUnwrap(data))
                grants = try zip(ids, XCTUnwrap(body["items"])).map { try transport.grant(id: $0, for: $1) }
                return try encoder.encode(["items": grants])
            }
            if method == "GET", path == "media/\(ids[0])/" {
                var confirmed = grants[0]
                confirmed.upload = nil
                return try encoder.encode(confirmed)
            }
            if method == "POST", path == "media/\(ids[1])/renew/" {
                var renewed = grants[1]
                renewed.generation = 2
                return try encoder.encode(renewed)
            }
            if path.hasSuffix("/messages/") {
                XCTAssertEqual(requestKey, self.key)
                transport.submitted.append(try decoder.decode(ChatSend.self, from: XCTUnwrap(data)))
                return try encoder.encode(self.receipt)
            }
            throw ChatFailure.permission
        }, store: store)
        runtime.activeRoom = group
        defer { runtime.stop() }
        let key = self.key
        runtime.uploadImage = { grant, _, _, progress in
            let index = grant.url.hasSuffix(ids[0]) ? 0 : 1
            let attempt = await probe.start(index)
            progress(index == 0 ? 0.25 : 0.5)
            if index == 1 && attempt == 1 {
                for _ in 0..<100 {
                    if try await store.transferState(key, ordinal: 0).ready { break }
                    try await Task.sleep(for: .milliseconds(10))
                }
                throw ChatFailure.image
            }
            progress(1)
        }
        let bytes = try await ChatMediaTransfer.jpeg(photo())
        try await runtime.submitAlbum([bytes, bytes], sources: ["album", "camera"], highQuality: false, grouped: true,
            metadata: .init(clientMessageId: key, kind: "image"), room: group, originalDraft: "", epoch: runtime.generation)
        try await awaitState { runtime.pending[key] == "failed" && runtime.workers[key] == nil }
        let failed = try XCTUnwrap(runtime.messages.first { $0.clientMessageId == key })
        XCTAssertEqual(runtime.photoUploadDisplay(failed, client: key, ordinal: 1), .failed)
        let retries = (0..<5).map { _ in Task { try? await runtime.retry(failed) } }
        for retry in retries { await retry.value }
        try await awaitState { runtime.pending[key] == nil && runtime.workers[key] == nil }
        let calls = await probe.counts
        XCTAssertEqual(calls, [1, 2])
        XCTAssertEqual(transport.submitted.count, 1)
        XCTAssertEqual(transport.submitted.first?.mediaIds, ids)
        XCTAssertEqual(transport.submitted.first?.uploadGenerations, [1, 2])
        XCTAssertNil(runtime.uploadMeters[key])
    }
}
