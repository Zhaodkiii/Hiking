import Foundation
import Observation
import UIKit
import Network

@MainActor @Observable
final class ChatRuntime {
    let thumbnails = ChatThumbnailBatch()
    let api: ChatAPI
    let destinationAPI: DestinationAPI
    @ObservationIgnored weak var recordingTeam: TrailTeamSession?
    private(set) var threads: [ChatThread] = []
    private(set) var badge = 0
    var activeRoom: ChatRoom?
    private(set) var messages: [ChatMessage] = []
    private var acknowledgedRead: Int64 = 0

    /// Before the first interaction a public room may have no inbox thread.
    /// Fall back to visible published messages, never to event sequence deltas.
    func liveUnread(in roomID: String) -> Int {
        guard activeRoom?.id == roomID else { return 0 }
        if let thread = threads.first(where: { $0.id == roomID }),
           (Int64(thread.lastReadSeq) ?? 0) >= acknowledgedRead { return thread.unread }
        return messages.count { !$0.mine && (Int64($0.publishSeq) ?? 0) > acknowledgedRead }
    }
    private(set) var pending: [String: String] = [:]
    private(set) var hasEarlier = false
    private(set) var connected = false
    private(set) var disabled = false
    @ObservationIgnored private var refreshingInbox: Task<Void, Error>?
    @ObservationIgnored private var lastInboxSync: Date?
    private(set) var updateRevision = 0
    private(set) var archiveRevision = 0

    func invalidateArchive() { archiveRevision += 1 }
    var imageDrafts: [String: ChatImageDraft] = [:]
    var imagePreviews: [String: UIImage] = [:]
    @ObservationIgnored private var expiredImages = Set<String>()
    @ObservationIgnored var imageOffline = false
    @ObservationIgnored var uploadImage: ChatImageUpload = ChatMediaTransfer.put(_:media:bytes:progress:)
    @ObservationIgnored let imageMonitor = NWPathMonitor()
    var lastError: String?
    var uploadProgress: [String: Double] = [:]
    private var drafts: [String: String] = [:]

    @ObservationIgnored private var database: ChatStore?
    @ObservationIgnored private var cursor: String?
    @ObservationIgnored private var hasLocalHistory = false
    @ObservationIgnored private var after: Int64 = 0
    @ObservationIgnored private var limit = 100
    @ObservationIgnored private var foreground = false
    @ObservationIgnored private weak var publicShare: ChatPublicShare?
    @ObservationIgnored private var releaseTime: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var pendingAvatarStops = [String: Date]()
    @ObservationIgnored private var avatarFlush: Task<Void, Never>?
    @ObservationIgnored private var avatarRetry: Task<Void, Never>?

    func ownAvatarShare(_ share: ChatPublicShare) {
        if publicShare !== share { publicShare?.stop() }
        publicShare = share
    }

    private func finishReleaseTime() {
        guard releaseTime != .invalid else { return }
        let token = releaseTime
        releaseTime = .invalid
        UIApplication.shared.endBackgroundTask(token)
    }

    // Keep only the opaque endpoint in this account's runtime, never a GPS
    // sample. Retry after the map disappears and before any new public lease.
    func revokeAvatar(_ endpoint: String, owner: ChatPublicShare) {
        pendingAvatarStops[endpoint] = Date().addingTimeInterval(100)
        if releaseTime == .invalid {
            releaseTime = UIApplication.shared.beginBackgroundTask(withName: "Stop live location") { [weak self] in
                self?.finishReleaseTime()
            }
        }
        Task { [weak owner] in
            await flushAvatarStops()
            finishReleaseTime()
            if pendingAvatarStops[endpoint] != nil {
                owner?.warning = "已停止上传。网络恢复后将重试撤销，旧标记可能短暂可见。"
            }
        }
    }

    func flushAvatarStops() async {
        if let avatarFlush { await avatarFlush.value }
        guard !pendingAvatarStops.isEmpty else { return }
        let attempt = Task { @MainActor in
            for (endpoint, expiry) in pendingAvatarStops {
                if expiry > Date() {
                    do { let _: ChatAck = try await api.delete(endpoint) }
                    catch DestinationAPIError.http(404, _) { }
                    catch { continue }
                }
                pendingAvatarStops[endpoint] = nil
            }
            avatarFlush = nil
            scheduleAvatarRetry()
        }
        avatarFlush = attempt
        await attempt.value
    }

    private func scheduleAvatarRetry() {
        guard !retired, !pendingAvatarStops.isEmpty, avatarRetry == nil else { return }
        avatarRetry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            self?.avatarRetry = nil
            await self?.flushAvatarStops()
        }
    }

    @ObservationIgnored private var retired = false
    @ObservationIgnored private var backgroundRoom: ChatRoom?
    @ObservationIgnored private var flushingReads = false
    @ObservationIgnored private var feedGeneration = UUID()
    @ObservationIgnored private var roomGeneration = UUID()
    @ObservationIgnored private var inboxRequest = UUID()
    @ObservationIgnored private var timelineRequest = UUID()
    @ObservationIgnored private var loadingEarlier = false
    @ObservationIgnored private var pulling = false
    @ObservationIgnored private var needsPull = false
    @ObservationIgnored private var socket: ChatSocket?
    @ObservationIgnored private var maintenance: Task<Void, Never>?
    @ObservationIgnored var workers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var workerRooms: [String: String] = [:]
    @ObservationIgnored private var draftVersions: [String: UUID] = [:]
    @ObservationIgnored var generation = UUID()

    init(api: DestinationAPI, exchange: ChatAPI.Exchange? = nil, store: ChatStore? = nil) {
        destinationAPI = api
        self.api = ChatAPI(api: api, exchange: exchange)
        self.database = store
        if exchange == nil {
            imageMonitor.pathUpdateHandler = { [weak self] path in
                Task { @MainActor in self?.imageNetworkChanged(offline: path.status != .satisfied) }
            }
            imageMonitor.start(queue: DispatchQueue(label: "hiking.chat.image.network"))
        }
        self.api.availability.onDisable = { [weak self] in
            guard let self, !retired else { return }
            disabled = true
            stop()
            backgroundRoom = nil
        }
    }

    func store() throws -> ChatStore {
        guard let account = destinationAPI.accountID, !retired else { throw DestinationAPIError.signIn }
        if let database { return database }
        let instance = try ChatStore(directory: ChatDatabase.root(server: destinationAPI.baseURL, account: account))
        database = instance
        return instance
    }

    func retryService() async {
        guard disabled, !retired else { return }
        api.availability.epoch = UUID()
        api.availability.disabled = false
        disabled = false
        await start()
    }

    func start() async {
        guard !disabled else { return }
        guard !retired, destinationAPI.accountID != nil else { return }
        guard !foreground else { return }
        foreground = true
        let epoch = generation
        await flushAvatarStops()
        guard epoch == generation else { return }
        let expired = try? await store().prune()
        guard epoch == generation else { return }
        expiredImages.formUnion(expired ?? [])
        try? await refreshThreads()
        guard epoch == generation else { return }
        connect()
        maintenance = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                guard let self, generation == epoch else { return }
                tick += 1
                if !connected || tick.isMultiple(of: 5) {
                    await pull()
                    try? await refreshThreads()
                    try? await flushReads()
                }
                if let activeRoom { try? await publish(activeRoom) }
                await resumeJobs()
            }
        }
        if let room = backgroundRoom {
            backgroundRoom = nil
            do { try await open(room: room) }
            catch { if epoch == generation { lastError = error.localizedDescription } }
        }
        guard epoch == generation else { return }
        await resumeJobs()
        try? await flushReads()
    }

    func stop(logout: Bool = false) {
        if logout || disabled { recordingTeam?.close() }
        if logout { imageMonitor.cancel() }
        for draft in imageDrafts.values {
            draft.cancel()
            draft.removed = logout
            if logout && draft.phase != .sending { releaseImage(draft.mediaID) }
        }
        imageDrafts = [:]
        imagePreviews = [:]
        generation = UUID()
        foreground = false
        refreshingInbox?.cancel()
        refreshingInbox = nil
        lastInboxSync = nil
        api.availability.epoch = UUID()
        if !logout, let activeRoom { backgroundRoom = activeRoom }
        resetRoom()
        maintenance?.cancel()
        maintenance = nil
        socket?.stop()
        socket = nil
        connected = false
        workers.values.forEach { $0.cancel() }
        workers = [:]
        workerRooms = [:]
        threads = []
        lastError = nil
        flushingReads = false
        drafts = [:]
        uploadProgress = [:]
        badge = 0
        if logout {
            avatarRetry?.cancel()
            avatarRetry = nil
            backgroundRoom = nil
            draftVersions = [:]
            let previous = try? store()
            retired = true
            database = nil
            Task { await previous?.erase() }
        }
    }

    func refreshThreads(ifStale: Bool = false) async throws {
        guard !disabled else { throw ChatFailure.disabled }
        if let refreshingInbox { return try await refreshingInbox.value }
        if ifStale, let lastInboxSync, Date().timeIntervalSince(lastInboxSync) < 3 { return }
        let epoch = generation
        let task = Task { try await self.loadThreads() }
        refreshingInbox = task
        defer { if epoch == generation { refreshingInbox = nil } }
        try await task.value
        if epoch == generation { lastInboxSync = Date() }
    }

    private func loadThreads() async throws {
        try Task.checkCancellation()
        guard !retired else { throw DestinationAPIError.signIn }
        let epoch = generation
        let request = UUID()
        inboxRequest = request
        let store = try store()
        var next: String?
        var result = [ChatThread]()
        var seen = Set<String>()
        var cursors = Set<String>()
        repeat {
            let page: ChatInbox = try await api.get("inbox/", query: ["folder": "main", "limit": "50", "cursor": next])
            guard epoch == generation, inboxRequest == request else { return }
            for item in page.items where seen.insert(item.id).inserted {
                result.append(item)
                if drafts[item.id] == nil {
                    let text = try await store.draft(item.id)
                    guard epoch == generation, inboxRequest == request else { return }
                    if drafts[item.id] == nil { drafts[item.id] = text }
                }
            }
            badge = page.badge
            next = page.nextCursor
            if let next, !cursors.insert(next).inserted { throw ChatFailure.protocolMismatch }
        } while next != nil
        threads = result
    }

    func draft(for roomID: String) -> String { drafts[roomID] ?? "" }

    func saveDraft(_ text: String, for roomID: String) {
        guard !retired, drafts[roomID] != text else { return }
        drafts[roomID] = text
        let version = UUID()
        draftVersions[roomID] = version
        Task {
            guard draftVersions[roomID] == version else { return }
            do { try await store().saveDraft(text, room: roomID) }
            catch { lastError = error.localizedDescription }
        }
    }

    private func resetRoom() {
        publicShare?.stop()
        publicShare = nil
        roomGeneration = UUID()
        feedGeneration = UUID()
        timelineRequest = UUID()
        activeRoom = nil
        messages = []
        acknowledgedRead = 0
        pending = [:]
        imagePreviews = [:]
        cursor = nil
        after = 0
        limit = 100
        hasEarlier = false
        hasLocalHistory = false
        pulling = false
        needsPull = false
        loadingEarlier = false
    }

    func close() {
        backgroundRoom = nil
        resetRoom()
        connect()
    }

    func open(room: ChatRoom) async throws {
        try await open(roomID: room.id)
    }

    func open(roomID: String) async throws {
        resetRoom()
        let token = roomGeneration
        let store = try store()
        do {
            let current: ChatRoom = try await api.get("rooms/\(roomID)/")
            guard roomGeneration == token else { throw CancellationError() }
            guard current.id == roomID, current.capabilities.contains("read") else { throw ChatFailure.permission }
            let first: ChatHistory = try await api.get("rooms/\(roomID)/messages/", query: ["limit": "50"])
            guard roomGeneration == token else { throw CancellationError() }
            try await store.history(first, in: current)
            let saved = try await store.draft(current.id)
            guard roomGeneration == token else { throw CancellationError() }
            if drafts[current.id] == nil { drafts[current.id] = saved }
            activeRoom = current
            await restoreImage(in: current)
            guard roomGeneration == token else { throw CancellationError() }
            if expiredImages.remove(current.id) != nil { lastError = "图片已过期，请重新选图。" }
            try await publish(current)
            guard roomGeneration == token else { throw CancellationError() }
            connect()
        } catch {
            if roomGeneration == token {
                if isRevocation(error) { await invalidate(roomID) }
                else { connect() }
            }
            throw error
        }
    }

    func publish(_ room: ChatRoom) async throws {
        guard activeRoom?.id == room.id else { return }
        let request = UUID()
        timelineRequest = request
        let snapshot = try await store().timeline(room, limit: limit)
        guard timelineRequest == request, activeRoom?.id == room.id else { return }
        messages = snapshot.messages
        pending = snapshot.pending
        imagePreviews = snapshot.previews.compactMapValues { UIImage(data: $0) }
        after = snapshot.after
        cursor = snapshot.cursor
        hasLocalHistory = snapshot.hasLocalHistory
        hasEarlier = hasLocalHistory || cursor != nil
        socket?.after = String(after)
    }

    private struct PortraitQuery: Encodable { let authorIds: [String]; let variant = "small" }
    private struct PortraitPage: Decodable {
        struct Item: Decodable {
            let authorId: String
            let available: Bool
            let avatarUrl, avatarRevision, avatarExpiresAt: String?
        }
        let items: [Item]
    }

    func refreshPortraits(in room: ChatRoom) async {
        let token = roomGeneration
        let authors = Dictionary(messages.suffix(150).compactMap { $0.author }.map { ($0.id, $0) },
                                 uniquingKeysWith: { _, latest in latest })
        let ids = authors.keys.sorted()
        for start in stride(from: 0, to: ids.count, by: 50) {
            let query = PortraitQuery(authorIds: Array(ids.dropFirst(start).prefix(50)))
            guard let page: PortraitPage = try? await api.post("rooms/\(room.id)/avatar-links/", body: query),
                  !Task.isCancelled, token == roomGeneration, activeRoom?.id == room.id else { return }
            let refreshed = page.items.compactMap { row -> ChatAuthor? in
                guard var author = authors[row.authorId] else { return nil }
                author.avatarUrl = row.available ? row.avatarUrl : nil
                author.avatarRevision = row.avatarRevision
                author.avatarExpiresAt = row.avatarExpiresAt
                return author
            }
            try? await store().refreshPortraits(room.id, authors: refreshed)
        }
        if !ids.isEmpty, token == roomGeneration { try? await publish(room) }
    }

    func loadEarlier() async throws {
        guard let room = activeRoom, !loadingEarlier, hasEarlier else { return }
        let token = roomGeneration
        loadingEarlier = true
        defer { if token == roomGeneration { loadingEarlier = false } }
        if hasLocalHistory {
            limit += 50
            try await publish(room)
            return
        }
        guard let cursor else { return }
        do {
            let page: ChatHistory = try await api.get("rooms/\(room.id)/messages/", query: ["cursor": cursor, "limit": "50"])
            guard token == roomGeneration else { return }
            try await store().history(page, in: room, earlier: true)
            guard token == roomGeneration else { return }
            limit += page.items.count
            try await publish(room)
        } catch {
            if token == roomGeneration, isRevocation(error) { await invalidate(room.id) }
            throw error
        }
    }

    func read() async throws {
        guard let room = activeRoom, let last = messages.last(where: { $0.publishSeq != "0" }) else { return }
        let seq = try ChatWire.sequence(last.publishSeq)
        if let thread = threads.first(where: { $0.id == room.id }), (Int64(thread.lastReadSeq) ?? 0) >= seq { return }
        try await store().markRead(seq, room: room.id)
        try await flushReads()
    }

    private func flushReads() async throws {
        guard !flushingReads else { return }
        let epoch = generation
        flushingReads = true
        defer { if generation == epoch { flushingReads = false } }
        let store = try store()
        for (room, seq) in try await store.reads() {
            guard epoch == generation else { return }
            let value: ChatThread
            do { value = try await api.patch("rooms/\(room)/me/", body: ChatSetThreadBody(readThrough: seq)) }
            catch {
                if epoch == generation, isRevocation(error) { await invalidate(room); continue }
                throw error
            }
            guard epoch == generation, value.id == room else { return }
            try await store.acknowledge(value, requested: seq)
            if epoch == generation, activeRoom?.id == room {
                acknowledgedRead = max(acknowledgedRead, Int64(value.lastReadSeq) ?? 0)
            }
            if epoch == generation, let i = threads.firstIndex(where: { $0.id == room }), threads[i].revision <= value.revision {
                if !value.muted { badge = max(0, badge - threads[i].unread + value.unread) }
                threads[i] = value
            }
        }
    }

    func isRevocation(_ error: Error) -> Bool {
        switch error {
        case DestinationAPIError.http(403, _), DestinationAPIError.http(404, _), DestinationAPIError.http(410, _),
             DestinationAPIError.signIn, ChatFailure.permission: true
        default: false
        }
    }

    func invalidate(_ id: String) async {
        recordingTeam?.accessRevoked(roomID: id)
        removeImage(in: id)
        if activeRoom?.id == id { close() }
        if backgroundRoom?.id == id { backgroundRoom = nil }
        inboxRequest = UUID()
        for (key, room) in workerRooms where room == id { workers[key]?.cancel() }
        draftVersions[id] = nil
        drafts[id] = nil
        threads.removeAll { $0.id == id }
        try? await store().forget(id)
    }

    /// The socket is a low-latency hint. Only the server's scanned-through watermark can
    /// advance a checkpoint because the visible events may have gaps.
    func refreshOutingMessages(in roomID: String) async {
        guard activeRoom?.id == roomID else { return }
        await pull()
    }

    private func pull() async {
        guard let room = activeRoom else { return }
        guard !pulling else { needsPull = true; return }
        let token = roomGeneration
        pulling = true
        defer { if roomGeneration == token { pulling = false } }
        do {
            let store = try store()
            var start = after
            repeat {
                needsPull = false
                let page: ChatEvents = try await api.get("rooms/\(room.id)/events/", query: [
                    "after": String(start), "visibility_revision": String(room.visibilityRevision), "limit": "200"
                ])
                guard roomGeneration == token else { return }
                try await store.events(page, in: room, after: start)
                guard roomGeneration == token else { return }
                if page.events.contains(where: { ["message.updated", "message.removed", "message.location_removed"].contains($0.kind) }) {
                    invalidateArchive()
                }
                start = try ChatWire.sequence(page.scannedThrough)
                try await publish(room)
                if !page.hasMore && !needsPull { break }
            } while roomGeneration == token
        } catch {
            guard roomGeneration == token else { return }
            switch error {
            case ChatFailure.stale, DestinationAPIError.http(409, _), DestinationAPIError.http(410, _):
                try? await open(room: room)
            default:
                if isRevocation(error) { await invalidate(room.id) }
            }
        }
    }

    func reconnectIfNeeded() {
        guard !connected, !disabled, !retired else { return }
        connect()
    }

    private func connect() {
        guard foreground else { return }
        socket?.stop()
        connected = false
        let feed = UUID()
        feedGeneration = feed
        let socket = ChatSocket(api: api, room: activeRoom, after: String(after))
        self.socket = socket
        socket.start { [weak self] frame in
            guard let self, feedGeneration == feed else { return }
            await handle(frame)
        }
    }

    private func handle(_ frame: ChatFrame) async {
        let room = activeRoom
        switch frame.type {
        case "ready":
            connected = true
            await flushAvatarStops()
            try? await refreshThreads(ifStale: true)
        case "disconnected": connected = false
        case "subscribed", "room.event", "pong":
            guard let room, frame.roomId == room.id else { return }
            if let revision = frame.visibilityRevision, revision != room.visibilityRevision { try? await open(room: room) }
            else if let seq = frame.event?.seq, let number = Int64(seq), number <= after { return }
            else if frame.type != "pong" || frame.watermark != String(after) { await pull() }
        case "inbox.changed", "friend.requested":
            updateRevision += 1
            try? await refreshThreads()
        case "receipt.changed": await resumeJobs()
        case "access.revoked", "permission.changed", "room.closed":
            if let id = frame.roomId ?? room?.id { await invalidate(id) }
            try? await refreshThreads()
        case "quota.changed", "relationship.changed", "room.changed":
            updateRevision += 1
            guard let room, frame.roomId == nil || frame.roomId == room.id else { return }
            let token = roomGeneration
            do {
                let current: ChatRoom = try await api.get("rooms/\(room.id)/")
                guard roomGeneration == token, current.id == room.id else { return }
                if current.visibilityRevision != room.visibilityRevision { try await open(room: current) }
                else {
                    activeRoom = current
                    if !current.chatAllowsSend || !current.capabilities.contains("image") { removeImage(in: current.id) }
                }
            } catch {
                if roomGeneration == token && isRevocation(error) { await invalidate(room.id) }
            }
        case "resync_required":
            if let room, frame.roomId == nil || frame.roomId == room.id { try? await open(room: room) }
        case "presence.changed", "avatar.changed", "team.position_changed":
            if frame.type == "team.position_changed", let id = frame.roomId {
                recordingTeam?.positionsChanged(roomID: id)
            }
            updateRevision += 1
        default: break
        }
    }
}
