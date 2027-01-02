import Foundation
import Observation
import UIKit
import Network
import OSLog

@MainActor @Observable
final class ChatRuntime {
    // Intentionally static labels only. Never attach search terms, IDs, text or signed URLs.
    private let performance = OSSignposter(subsystem: "cn.zhaodk.DreamHua", category: "MapChat")
    let thumbnails = ChatThumbnailBatch()
    @ObservationIgnored let thumbnailFrames = ChatThumbnailFrames()
    private(set) var services: ChatServices?
    private(set) var requestUnread = 0
    private(set) var hasMoreThreads = false
    private(set) var inboxNeedsRepair = false
    @ObservationIgnored private var nextInboxRepair = Date.distantPast
    var offline: Bool { imageOffline }
    @ObservationIgnored private var localInbox: LocalInbox?
    @ObservationIgnored private var inboxRead: (limit: Int, task: Task<LocalInbox, Error>)?
    @ObservationIgnored private var threadLimit = 30
    @ObservationIgnored private var roomLoad: (id: String, token: UUID, task: Task<Void, Error>)?
    @ObservationIgnored private var anchors = [String: String]()
    @ObservationIgnored private var anchorOffsets = [String: Double]()
    @ObservationIgnored private var accessExpires = Date.distantPast
    @ObservationIgnored private var mediaEpoch = UUID()
    @ObservationIgnored var mediaRequests: [String:Task<Data, Error>] = [:]
    @ObservationIgnored private var inboxDirty = false
    @ObservationIgnored private var refreshAccess: Task<Void, Never>?

    func cacheBytes() async throws -> Int64 { try await store().cacheBytes() }
    func storageUsage(room: String? = nil) async throws -> ChatStorageUsage {
        try await store().usage(room: room)
    }
    func clearCache(room: String? = nil, variant: String? = nil) async throws {
        cancelMedia()
        thumbnailFrames.clear(room:room)
        imagePreviews = imagePreviews.filter { pending[String($0.key.prefix(36))] != nil }
        try await store().clearCache(room: room, variant: variant)
    }
    private func cancelMedia() {
        mediaEpoch = UUID()
        mediaRequests.values.forEach { $0.cancel() }
        mediaRequests.removeAll()
    }

    func mediaData(key: String, loader: @escaping @MainActor () async throws -> Data) async throws -> Data {
        if let request = mediaRequests[key] {
            performance.emitEvent("media_coalesced")
            let epoch = mediaEpoch
            let value = try await request.value
            guard epoch == mediaEpoch else { throw CancellationError() }
            return value
        }
        let epoch = mediaEpoch
        let request = Task { try await loader() }
        mediaRequests[key] = request
        defer { if epoch == mediaEpoch { mediaRequests[key] = nil } }
        let data = try await request.value
        guard mediaEpoch == epoch else { throw CancellationError() }
        return data
    }

    func anchor(for room: String) -> String? { anchors[room] }
    func anchorOffset(for room: String) -> Double { anchorOffsets[room] ?? 0 }
    func saveAnchor(room: String, messageID: String?, offset: Double = 0) {
        guard !retired, offset.isFinite, anchors[room] != messageID || anchorOffsets[room] != offset else { return }
        anchors[room] = messageID
        anchorOffsets[room] = offset
        Task {
            guard anchors[room] == messageID, anchorOffsets[room] == offset else { return }
            try? await store().saveAnchor(room, messageID: messageID, offset: offset)
        }
    }
    let api: ChatAPI
    let destinationAPI: DestinationAPI
    @ObservationIgnored weak var recordingTeam: TrailTeamSession?
    private(set) var threads: [ChatThread] = []
    private(set) var badge = 0
    var mentionTarget: ChatAuthor?
    var activeRoom: ChatRoom?
    private(set) var messages: [ChatMessage] = []
    // Render in the same main-actor turn as clearing the editor. Only the
    // durable outbox may initiate network requests or advance read cursors.
    private var stagingRows: [ChatMessage] = []
    @ObservationIgnored private var timelineClockOffset: TimeInterval = 0
    var transcript: [ChatMessage] {
        guard !stagingRows.isEmpty else { return messages }
        return Array((messages + stagingRows).suffix(limit))
    }
    func stagePhotos(_ row: ChatMessage, previews: [UIImage?], cancel: (() -> Void)? = nil) {
        guard row.roomId == activeRoom?.id, row.mine, row.publishSeq == "0",
              let client = row.clientMessageId, client == row.id, let items = row.attachments,
              items.count == previews.count, !transcript.contains(where: { $0.liveKey == row.liveKey }) else { return }
        for (photo, frame) in zip(items, previews) {
            if let frame { imagePreviews[photo.localPreviewKey(client)] = frame }
        }
        cancelPreparation[client] = cancel
        stagingRows.append(row)
    }

    func stageThumbnail(_ frame: UIImage, client: String, index: Int) {
        guard let row = stagingRows.first(where: { $0.id == client }), row.roomId == activeRoom?.id,
              let items = row.attachments, items.indices.contains(index) else { return }
        imagePreviews[items[index].localPreviewKey(client)] = frame
    }

    func discardStagedPhotos(_ id: String) {
        cancelPreparation[id] = nil
        guard let row = stagingRows.first(where: { $0.id == id && $0.media != nil }) else { return }
        stagingRows.removeAll { $0.id == id }
        for item in row.attachments ?? [] { imagePreviews[item.localPreviewKey(id)] = nil }
    }

    func photoUploadDisplay(_ message: ChatMessage, client: String, ordinal: Int?) -> ChatUploadDisplay {
        guard message.mine, message.clientMessageId == client, message.publishSeq == "0",
              message.roomId == activeRoom?.id else { return .hidden }
        switch pending[client] {
        case "failed": return .failed
        case "pending", "cancel_requested", "rejected": return .hidden
        default: break
        }
        if imageOffline { return .offline }
        return uploadMeters[client]?.display(ordinal) ?? .transferring(0)
    }

    private var acknowledgedRead: Int64 = 0
    private var historyUnreadID: String?

    /// The entry marker is a snapshot, not a live insertion point. Never resurrect it
    /// after an accepted receipt, even if an older inbox request finishes afterwards.
    func unreadMarker(in roomID: String, entry: String? = nil) -> String? {
        guard activeRoom?.id == roomID else { return nil }
        let row = threads.first(where: { $0.id == roomID })
        let floor = max(acknowledgedRead, row.flatMap { Int64($0.lastReadSeq) } ?? 0)
        if let row, row.unread == 0 { return nil }
        let id = entry ?? row?.firstUnreadId ?? historyUnreadID
        if let id {
            guard let message = messages.first(where: { $0.id == id }) else {
                return entry == nil && row?.firstUnreadId == id ? id : nil
            }
            return !message.mine && (Int64(message.publishSeq) ?? 0) > floor ? id : nil
        }
        guard row != nil else { return nil }
        return messages.first { !$0.mine && (Int64($0.publishSeq) ?? 0) > floor }?.id
    }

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
    private(set) var realtimeSuspended = false
    private(set) var connectionDelayed = false
    @ObservationIgnored private var warning: Task<Void, Never>?
    @ObservationIgnored private var suspension: Task<Void, Never>?
    @ObservationIgnored private var backgroundDeadline: ContinuousClock.Instant?
    @ObservationIgnored private var interrupted = false
    @ObservationIgnored private var verifiedPrivateRevision: String?
    @ObservationIgnored private var privateWindow = RefreshWindow(seconds: 300)
    private(set) var disabled = false
    @ObservationIgnored private var refreshingInbox: Task<Void, Error>?
    @ObservationIgnored private var lastInboxSync: Date?
    private(set) var updateRevision = 0
    private(set) var archiveRevision = 0
    var personalRevision = 0

    func invalidateArchive() { archiveRevision += 1 }
    var imageDrafts: [String: ChatImageDraft] = [:]
    var imagePreviews: [String: UIImage] = [:]
    @ObservationIgnored private var expiredImages = Set<String>()
    private var localOnly = false
    var transportOffline = false
    var imageOffline: Bool {
        get { transportOffline || localOnly }
        set { transportOffline = newValue }
    }
    @ObservationIgnored var uploadImage: ChatImageUpload = ChatMediaTransfer.put(_:media:bytes:progress:)
    @ObservationIgnored let imageMonitor = NWPathMonitor()
    var lastError: String?
    var uploadMeters: [String: ChatUploadMeter] = [:]
    @ObservationIgnored var retryingJobs = Set<String>()
    @ObservationIgnored var cancelPreparation: [String: () -> Void] = [:]
    private var drafts: [String: String] = [:]

    @ObservationIgnored private var database: ChatStore?
    @ObservationIgnored private var opening: Task<ChatStore, Error>?
    private static var erasures: [URL: (UUID, Task<Void, Never>)] = [:]
    @ObservationIgnored private var cursor: String?
    private(set) var hasLocalHistory = false
    private(set) var hasLocalThreads = false
    @ObservationIgnored private var after: Int64 = 0
    @ObservationIgnored private var limit = 50
    @ObservationIgnored private var foreground = false
    @ObservationIgnored private weak var publicShare: ChatPublicShare?
    @ObservationIgnored private var releaseTime: UIBackgroundTaskIdentifier = .invalid
    private var pendingAvatarStops = [String: Date]()

    func stoppingLocation(_ endpoint: String) -> Bool { pendingAvatarStops[endpoint] != nil }

    func revokeTeamShare(_ endpoint: String, until end: Date) {
        // Session IDs are scoped to this account. Retrying an old DELETE cannot close a new lease.
        pendingAvatarStops[endpoint] = end
        beginLocationRelease()
        Task {
            await flushAvatarStops()
            finishReleaseTime()
        }
    }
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
        beginLocationRelease()
        flushPublicStop(endpoint, owner: owner)
    }

    private func beginLocationRelease() {
        if releaseTime == .invalid {
            releaseTime = UIApplication.shared.beginBackgroundTask(withName: "Stop live location") { [weak self] in
                self?.finishReleaseTime()
            }
        }
    }

    private func flushPublicStop(_ endpoint: String, owner: ChatPublicShare) {
        Task { [weak owner] in
            await flushAvatarStops()
            finishReleaseTime()
            if pendingAvatarStops[endpoint] != nil {
                owner?.warning = L10n.ui("已停止上传。网络恢复后将重试撤销，旧标记可能短暂可见。")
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
    @ObservationIgnored private var moreReads = false
    @ObservationIgnored private var feedGeneration = UUID()
    @ObservationIgnored private var roomGeneration = UUID()
    @ObservationIgnored private var inboxRequest = UUID()
    @ObservationIgnored private var timelineRequest = UUID()
    @ObservationIgnored private var loadingEarlier = false
    @ObservationIgnored private var pulling = false
    @ObservationIgnored private var pullWaiters: [UUID: [AsyncStream<Void>.Continuation]] = [:]
    @ObservationIgnored private var needsPull = false
    @ObservationIgnored private var socket: ChatSocket?
    @ObservationIgnored private var maintenance: Task<Void, Never>?
    @ObservationIgnored var workers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var workerRooms: [String: String] = [:]
    @ObservationIgnored var waitingJobs: [(job: ChatJob, recovering: Bool)] = []
    @ObservationIgnored var sendingTextRooms = Set<String>()
    @ObservationIgnored private var staging: [String: (chain: UUID, id: UUID, task: Task<Void, Never>)] = [:]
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

    func store() async throws -> ChatStore {
        guard let account = destinationAPI.accountID, !retired else { throw DestinationAPIError.signIn }
        if let database { return database }
        if opening == nil {
            let path = ChatDatabase.root(server: destinationAPI.baseURL, account: account)
            let cleanup = Self.erasures[path]?.1
            opening = Task.detached(priority: .userInitiated) {
                await cleanup?.value
                return try ChatStore(directory: path)
            }
        }
        guard let opening else { throw ChatFailure.storage }
        defer { self.opening = nil }
        let instance = try await opening.value
        guard !retired else { throw CancellationError() }
        database = instance
        return instance
    }

    private func retireStore() {
        retired = true
        guard let account = destinationAPI.accountID else { return }
        let path = ChatDatabase.root(server: destinationAPI.baseURL, account: account)
        let previous = database
        let initializing = opening
        let token = UUID()
        let earlier = Self.erasures[path]?.1
        database = nil
        opening = nil
        let cleanup = Task {
            await earlier?.value
            if let previous {
                await previous.erase()
            } else if let initializing, let opened = try? await initializing.value {
                await opened.erase()
            } else {
                await Task.detached { ChatDatabase.removeAccount(at: path) }.value
            }
            if Self.erasures[path]?.0 == token { Self.erasures[path] = nil }
        }
        Self.erasures[path] = (token,cleanup)
    }

    func retryService() async {
        guard disabled, !retired else { return }
        api.availability.epoch = UUID()
        api.availability.disabled = false
        disabled = false
        await start(localOnly: localOnly)
    }

    func connectivityRestored() async {
        guard foreground, !imageOffline, !retired, !disabled else { return }
        connect()
        try? await refreshThreads()
        if activeRoom != nil { await pull() }
        await resumeJobs()
        try? await flushReads()
    }

    // The root and the list can appear in the same turn on a notification
    // launch. Share their local read without retaining the result after logout.
    private func cachedInbox() async throws -> LocalInbox {
        let limit = threadLimit
        if let read = inboxRead, read.limit == limit { return try await read.task.value }
        let epoch = generation
        let read = Task { [self] in try await store().inbox(limit: limit, offline: imageOffline) }
        inboxRead = (limit, read)
        defer { if epoch == generation && inboxRead?.limit == limit { inboxRead = nil } }
        return try await read.value
    }

    // The grace period covers read-only transports only. Stop location
    // publication immediately, even if iOS suspends our deadline task.
    func enterBackground(grace: Duration = .seconds(5)) {
        publicShare?.stop()
        guard foreground, backgroundDeadline == nil else { return }
        api.availability.backgrounded = true
        for feed in api.availability.sockets.allObjects { feed.cancelProbe() }
        let deadline = ContinuousClock.now.advanced(by: grace)
        backgroundDeadline = deadline
        suspension = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self, backgroundDeadline == deadline else { return }
            stop()
        }
    }

    @discardableResult
    func resumeConnections() -> Bool {
        guard let deadline = backgroundDeadline else { return false }
        if ContinuousClock.now >= deadline {
            stop()
            return false
        }
        suspension?.cancel()
        suspension = nil
        backgroundDeadline = nil
        api.availability.backgrounded = false
        guard !imageOffline, !disabled, !retired else { return false }
        for feed in api.availability.sockets.allObjects { feed.checkAfterResume() }
        return connected
    }

    private func updateConnection(_ ready: Bool) {
        connected = ready
        if ready {
            warning?.cancel()
            warning = nil
            connectionDelayed = false
        } else if warning == nil && !connectionDelayed {
            warning = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, !connected else { return }
                connectionDelayed = true
                warning = nil
            }
        }
    }

    func start(localOnly: Bool = false) async {
        guard !disabled else { return }
        guard !retired, destinationAPI.accountID != nil else { return }
        resumeConnections()
        let wasSuspended = realtimeSuspended
        realtimeSuspended = false
        api.availability.backgrounded = false
        let changed = self.localOnly != localOnly
        self.localOnly = localOnly
        api.availability.localOnly = localOnly
        if wasSuspended || changed { recordingTeam?.updatePositionFeed() }
        if foreground {
            guard changed else { return }
            if localOnly {
                feedGeneration = UUID()
                socket?.stop()
                socket = nil
                updateConnection(false)
            } else {
                await connectivityRestored()
            }
            return
        }
        foreground = true
        updateConnection(false)
        let epoch = generation
        // Finish any local commits accepted immediately before backgrounding
        // before reading drafts and resuming the persistent outbox.
        for entry in staging.values { await entry.task.value }
        guard epoch == generation else { return }
        if localInbox == nil, let local = try? await cachedInbox(), epoch == generation, localInbox == nil {
            show(local)
        }
        guard epoch == generation else { return }
        if let room = backgroundRoom {
            backgroundRoom = nil
            let resumeGeneration = roomGeneration
            Task { [weak self] in
                guard let self, generation == epoch, roomGeneration == resumeGeneration else { return }
                do { try await open(room: room) }
                catch is CancellationError { return }
                catch { if epoch == generation, backgroundRoom != nil || activeRoom != nil { lastError = error.localizedDescription } }
            }
        }
        Task { [weak self] in
            guard let self, epoch == generation else { return }
            await flushAvatarStops()
            guard epoch == generation else { return }
            let expired = try? await store().prune()
            if epoch == generation { expiredImages.formUnion(expired ?? []) }
        }
        try? await refreshThreads()
        guard epoch == generation else { return }
        connect()
        maintenance = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                guard let self, generation == epoch else { return }
                if api.availability.backgrounded { continue }
                tick += 1
                if let activeRoom {
                    if !imageOffline && accessExpires <= Date() {
                        await refreshRoom(activeRoom)
                    }
                    if messages.contains(where: { message in
                        guard message.publishSeq != "0", let expiry = try? ChatWire.date(message.expiresAt) else { return false }
                        return expiry <= Date()
                    }) { try? await publish(activeRoom) }
                }
                let interval = hasMoreThreads || threads.count > 50 ? 10 : 50
                let expired = (localInbox?.expiresAt ?? .distantFuture) <= Date()
                if expired || !imageOffline && (!connected || tick.isMultiple(of: interval)) {
                    try? await refreshThreads()
                }
                if !imageOffline {
                    if !connected { await pull() }
                    if tick.isMultiple(of: 5) {
                        await resumeJobs()
                        try? await flushReads()
                    }
                }
            }
        }
        guard epoch == generation, !imageOffline else { return }
        await resumeJobs()
        try? await flushReads()
    }

    func stop(logout: Bool = false) {
        suspension?.cancel()
        suspension = nil
        backgroundDeadline = nil
        realtimeSuspended = true
        api.availability.backgrounded = true
        for feed in api.availability.sockets.allObjects { feed.stop() }
        warning?.cancel()
        warning = nil
        connectionDelayed = false
        interrupted = false
        if logout { verifiedPrivateRevision = nil; privateWindow.invalidate() }
        if logout || disabled { recordingTeam?.close() }
        else { recordingTeam?.updatePositionFeed() }
        if logout { imageMonitor.cancel(); ChatDiagnostics.shared.clear(destinationAPI) }
        for draft in imageDrafts.values {
            draft.cancel()
            draft.removed = logout
            if logout && draft.phase != .sending { releaseImage(draft.mediaID) }
        }
        imageDrafts = [:]
        imagePreviews = [:]
        thumbnailFrames.clear()
        generation = UUID()
        foreground = false
        inboxRead?.task.cancel()
        inboxRead = nil
        refreshingInbox?.cancel()
        refreshingInbox = nil
        lastInboxSync = nil
        api.availability.epoch = UUID()
        if !logout, let activeRoom { backgroundRoom = activeRoom }
        resetRoom()
        maintenance?.cancel()
        maintenance = nil
        feedGeneration = UUID()
        socket?.stop()
        socket = nil
        connected = false
        workers.values.forEach { $0.cancel() }
        workers = [:]
        workerRooms = [:]
        waitingJobs.removeAll()
        sendingTextRooms.removeAll()
        threads = []
        requestUnread = 0
        services = nil
        hasMoreThreads = false
        hasLocalThreads = false
        localInbox = nil
        inboxNeedsRepair = false
        nextInboxRepair = .distantPast
        threadLimit = 30
        anchors.removeAll()
        anchorOffsets.removeAll()
        inboxDirty = false
        if let database { Task { await database.purgeMemory() } }
        lastError = nil
        flushingReads = false
        moreReads = false
        drafts = [:]
        uploadMeters.removeAll()
        retryingJobs.removeAll()
        badge = 0
        if logout {
            avatarRetry?.cancel()
            avatarRetry = nil
            backgroundRoom = nil
            staging.values.forEach { $0.task.cancel() }
            staging.removeAll()
            draftVersions = [:]
            retireStore()
        }
    }

    func refreshThreads(ifStale: Bool = false) async throws {
        guard !disabled else { throw ChatFailure.disabled }
        if let refreshingInbox { return try await refreshingInbox.value }
        if ifStale, let lastInboxSync, Date().timeIntervalSince(lastInboxSync) < 3 { return }
        try await runInbox(more: false)
    }

    func retryInbox() async throws {
        nextInboxRepair = .distantPast
        try await refreshThreads()
    }

    func loadMoreThreads() async throws {
        if let refreshingInbox { try await refreshingInbox.value }
        guard hasMoreThreads, refreshingInbox == nil else { return }
        threadLimit += 30
        try await runInbox(more: true)
    }

    private func runInbox(more: Bool) async throws {
        let epoch = generation
        let task = Task { @MainActor in
            var pageOnly = more
            repeat {
                inboxDirty = false
                try await loadThreads(more: pageOnly)
                pageOnly = false
            } while inboxDirty && generation == epoch
        }
        refreshingInbox = task
        defer { if epoch == generation { refreshingInbox = nil } }
        try await task.value
        if epoch == generation { lastInboxSync = Date() }
    }

    private func show(_ local: LocalInbox) {
        localInbox = local
        if threads != local.threads { threads = local.threads }
        inboxNeedsRepair = local.needsRepair
        if !inboxNeedsRepair { nextInboxRepair = .distantPast }
        badge = local.complete ? local.visibleBadge : local.counters?.badge ?? local.visibleBadge
        requestUnread = local.counters?.requestUnread ?? 0
        services = local.services
        hasMoreThreads = local.more || local.bootstrap != nil
        hasLocalThreads = local.more
        for (id,text) in local.drafts where drafts[id] == nil { drafts[id] = text }
    }

    private func loadThreads(more: Bool) async throws {
        let span = performance.beginInterval("inbox_sync", id: performance.makeSignpostID())
        defer { performance.endInterval("inbox_sync", span) }
        try Task.checkCancellation()
        guard !retired else { throw DestinationAPIError.signIn }
        let epoch = generation
        let request = UUID()
        inboxRequest = request
        let store = try await store()
        if localInbox == nil || (more && localInbox?.more == true) || (localInbox?.expiresAt ?? .distantFuture) <= Date() {
            let local = try await cachedInbox()
            guard epoch == generation, inboxRequest == request else { return }
            show(local)
            if more { return }
        }
        guard !imageOffline else { return }
        var initial = localInbox?.token == nil
        var stream = initial || more ? "bootstrap" : "delta"
        var cursor = more ? localInbox?.bootstrap : localInbox?.delta
        var seen = Set<String>()
        var retried = false
        repeat {
            let page: ChatInboxSync
            do {
                page = try await api.syncInbox(mode: cursor == nil ? stream : "continue",
                    token: cursor == nil && !initial ? localInbox?.token : nil, cursor: cursor)
            } catch DestinationAPIError.http(410, _) where !retried {
                guard epoch == generation, inboxRequest == request else { return }
                stream = "bootstrap"
                cursor = nil
                initial = true
                retried = true
                continue
            }
            guard epoch == generation, inboxRequest == request else { return }
            try Task.checkCancellation()
            if let next = page.nextCursor, next == cursor || !seen.insert(next).inserted { throw ChatFailure.protocolMismatch }
            for removal in page.removals where removal.reason == "revoked" {
                hideRevoked(removal.roomId)
            }
            for invalid in page.invalidations {
                switch invalid.scope {
                case "media": thumbnailFrames.clear(media:invalid.targetId)
                case "room","relationship","team": thumbnailFrames.clear(room:invalid.targetId)
                case "all": thumbnailFrames.clear()
                default: break
                }
            }
            var revalidate: ChatRoom?
            if let room = activeRoom {
                let relevant = page.invalidations.filter {
                    $0.scope == "all" || $0.targetId == room.id ||
                    ($0.scope == "relationship" && $0.targetId == nil && room.type == "direct")
                }
                if relevant.contains(where: { $0.action == "drop" }) {
                    close()
                } else if !relevant.isEmpty || page.upserts.contains(where: {
                    $0.id == room.id && ($0.visibilityRevision != room.visibilityRevision ||
                        ($0.teamEnded == true && room.teamEnded != true) ||
                        (room.type == "team" && $0.membershipEpoch != nil && $0.membershipEpoch != room.team?.membershipEpoch))
                }) {
                    // Stop live features as soon as the summary reports closure. A second
                    // request for the room may fail offline and cannot extend read access.
                    if room.type == "team", room.teamEnded != true,
                       page.upserts.contains(where: { $0.id == room.id && $0.teamEnded == true }) {
                        var ended = room
                        ended.teamEnded = true
                        ended.state = "read_only"
                        ended.capabilities = ["read"]
                        ended.team?.members = []
                        ended.team?.routeVersionId = nil
                        ended.writeValidUntil = page.serverTime
                        activeRoom = ended
                        publicShare?.stop()
                        removeImage(in: room.id)
                    }
                    revalidate = room
                }
                if page.invalidations.contains(where: { $0.scope == "media" }) {
                    cancelMedia()
                    invalidateArchive()
                }
            }
            if !initial, !inboxNeedsRepair, page.state == "unchanged", page.nextToken == localInbox?.token,
               page.upserts.isEmpty, page.removals.isEmpty, page.invalidations.isEmpty,
               page.counters == nil, page.services == nil, !page.hasMore, cursor == nil,
               let verified = localInbox?.verifiedAt, Date().timeIntervalSince(verified) < 600,
               localInbox?.counters != nil { return }
            let local = try await store.apply(page, stream: stream, initial: initial, limit: threadLimit)
            guard epoch == generation, inboxRequest == request else { return }
            show(local)
            if let revalidate { await refreshRoom(revalidate) }
            guard epoch == generation, inboxRequest == request else { return }
            if local.needsRepair, local.complete, !retried, Date() >= nextInboxRepair {
                // A lost local projection cannot be reconstructed from an unchanged delta.
                // Rebuild summaries once, never erase history or page through an invalid response forever.
                performance.emitEvent("inbox_repair")
                nextInboxRepair = Date().addingTimeInterval(60)
                initial = true
                retried = true
                stream = "bootstrap"
                cursor = nil
                continue
            }
            cursor = page.nextCursor
            if stream == "bootstrap" || !page.hasMore { break }
        } while true
    }

    func draft(for roomID: String) -> String { drafts[roomID] ?? "" }

    func saveDraft(_ text: String, for roomID: String) {
        guard !retired, drafts[roomID] != text else { return }
        drafts[roomID] = text
        let version = UUID()
        draftVersions[roomID] = version
        let precedingSend = staging[roomID]?.task
        Task {
            await precedingSend?.value
            guard draftVersions[roomID] == version else { return }
            do { try await store().saveDraft(text, room: roomID) }
            catch { lastError = error.localizedDescription }
        }
    }

    /// Consume this edit synchronously. Later keystrokes (even identical text)
    /// belong to a new edit, never to the network acknowledgement.
    func submitText(_ command: ChatSend, in room: ChatRoom) throws {
        let id = room.id
        guard let current = activeRoom, current.id == id, current.chatAllowsSend,
              current.visibilityRevision == room.visibilityRevision, current.team?.membershipEpoch == room.team?.membershipEpoch,
              imageDrafts[id] == nil,
              command.kind == "text", command.mediaId == nil else { throw ChatFailure.stale }
        let original = draft(for: id)
        guard !original.isEmpty, command.body == original.trimmingCharacters(in: .whitespacesAndNewlines)
        else { throw ChatFailure.stale }
        var command = command
        command.clientMessageId = command.clientMessageId.lowercased()
        let localID = command.clientMessageId
        guard !transcript.contains(where: { $0.mine && $0.clientMessageId == localID }) else { throw ChatFailure.stale }
        let date = Date().addingTimeInterval(timelineClockOffset).ISO8601Format()
        var echo = ChatJob(room: id, command: command).localMessage(in: current, date: date)
        if let reply = command.replyToId {
            let original = messages.first { $0.id == reply }
            echo.replyTo = ChatReply(id: reply, available: original != nil,
                                     excerpt: original?.body.map { String($0.prefix(64)) })
        }
        stagingRows.append(echo)
        let edit = UUID()
        let chain = staging[id]?.chain ?? UUID()
        let previous = staging[id]?.task
        let epoch = generation
        drafts[id] = ""
        draftVersions[id] = edit
        let task = Task { @MainActor in
            defer { if staging[id]?.id == edit { staging[id] = nil } }
            await previous?.value
            guard staging[id]?.chain == chain, !retired, !Task.isCancelled else { return }
            do {
                try await enqueueText(command, in: current, consumeDraft: true, epoch: epoch)
            } catch {
                guard staging[id]?.chain == chain, !retired else { return }
                stagingRows.removeAll { $0.id == localID }
                // Preserve both edits if local persistence fails while typing the next one.
                let next = draft(for: id)
                saveDraft(next.isEmpty ? original : original + "\n" + next, for: id)
                lastError = error.localizedDescription
            }
        }
        staging[id] = (chain, edit, task)
    }

    private func resetRoom() {
        publicShare?.stop()
        publicShare = nil
        refreshAccess?.cancel()
        refreshAccess = nil
        roomLoad?.task.cancel()
        roomLoad = nil
        cancelMedia()
        thumbnailFrames.leave()
        roomGeneration = UUID()
        timelineRequest = UUID()
        mentionTarget = nil
        activeRoom = nil
        messages = []
        for cancel in cancelPreparation.values { cancel() }
        cancelPreparation.removeAll()
        stagingRows.removeAll()
        timelineClockOffset = 0
        acknowledgedRead = 0
        historyUnreadID = nil
        pending = [:]
        imagePreviews = [:]
        cursor = nil
        after = 0
        limit = 50
        hasEarlier = false
        hasLocalHistory = false
        pulling = false
        needsPull = false
        loadingEarlier = false
    }

    func prepareForInbox() {
        backgroundRoom = nil
        if activeRoom != nil || roomLoad != nil { close() }
        else { roomGeneration = UUID() }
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
        if let loading = roomLoad, loading.id == roomID { return try await loading.task.value }
        if activeRoom?.id == roomID && (imageOffline || accessExpires > Date()) { return }
        resetRoom()
        let token = roomGeneration
        let task = Task { try await enter(roomID: roomID, token: token) }
        roomLoad = (roomID,token,task)
        defer { if token == roomGeneration { roomLoad = nil } }
        try await task.value
    }

    private func enter(roomID: String, token: UUID) async throws {
        let span = performance.beginInterval("thread_open", id: performance.makeSignpostID())
        defer { performance.endInterval("thread_open", span) }
        let store = try await store()
        do {
            let current: ChatRoom
            if let cached = try await store.room(roomID, offline: imageOffline) {
                performance.emitEvent("room_local_hit")
                current = cached
            } else {
                guard !imageOffline else { throw URLError(.notConnectedToInternet) }
                let remote: ChatRoom?
                do { remote = try await api.get("rooms/\(roomID)/") }
                catch let error as URLError where [.notConnectedToInternet, .timedOut, .networkConnectionLost].contains(error.code) {
                    remote = nil
                }
                if let remote {
                    current = remote
                } else if let saved = try await store.room(roomID, offline: true) {
                    current = saved
                } else { throw URLError(.notConnectedToInternet) }
                guard roomGeneration == token else { throw CancellationError() }
                guard current.id == roomID, current.capabilities.contains("read") else { throw ChatFailure.permission }
                if remote != nil, try await store.renew(current) == false {
                    guard roomGeneration == token else { throw CancellationError() }
                    performance.emitEvent("room_history_fetch")
                    let first: ChatHistory = try await api.get("rooms/\(roomID)/messages/", query: ["limit": "30"])
                    guard roomGeneration == token else { throw CancellationError() }
                    try await store.history(first, in: current)
                    if roomGeneration == token { historyUnreadID = first.firstUnreadId }
                }
            }
            let saved = try await store.draft(roomID)
            let anchor = try await store.anchor(roomID)
            let restoredLimit = try await store.restoreLimit(roomID, anchor: anchor?.id)
            guard roomGeneration == token else { throw CancellationError() }
            if drafts[roomID] == nil { drafts[roomID] = saved }
            anchors[roomID] = anchor?.id
            anchorOffsets[roomID] = anchor?.offset
            limit = restoredLimit
            activeRoom = current
            accessExpires = try current.readValidUntil.map(ChatWire.date)
                ?? Date().addingTimeInterval(current.type == "destination" ? 86400 : 7200)
            try await publish(current)
            guard roomGeneration == token else { throw CancellationError() }
            connect()
            if let target = current.eventWatermark.flatMap(Int64.init), target > after, !imageOffline {
                Task {
                    guard roomGeneration == token, after < target else { return }
                    await pull()
                }
            }
            await restoreImage(in: current)
            if expiredImages.remove(current.id) != nil { lastError = L10n.ui("图片已过期，请重新选图。") }
        } catch {
            if roomGeneration == token {
                if isRevocation(error) { await invalidate(roomID) }
                else { connect() }
            }
            throw error
        }
    }

    private func resync(_ room: ChatRoom) async {
        guard room.id == activeRoom?.id else { return }
        resetRoom()
        let token = roomGeneration
        do {
            try await store().resetCoverage(room.id)
            guard token == roomGeneration else { return }
            try await open(roomID: room.id)
        } catch { lastError = error.localizedDescription }
    }

    func publish(_ room: ChatRoom) async throws {
        let span = performance.beginInterval("timeline_projection", id: performance.makeSignpostID())
        defer { performance.endInterval("timeline_projection", span) }
        guard activeRoom?.id == room.id else { return }
        let request = UUID()
        timelineRequest = request
        let snapshot = try await store().timeline(room, limit: limit)
        guard timelineRequest == request, activeRoom?.id == room.id else { return }
        thumbnailFrames.project(room:room, messages:snapshot.messages, senderHandoffs:snapshot.senderHandoffs)
        timelineClockOffset = snapshot.clockOffset
        if !stagingRows.isEmpty {
            let persisted = Set(snapshot.messages.filter(\.mine).compactMap(\.clientMessageId))
            stagingRows.removeAll { persisted.contains($0.id) }
        }
        if messages != snapshot.messages { messages = snapshot.messages }
        if pending != snapshot.pending { pending = snapshot.pending }
        imagePreviews = imagePreviews.filter {
            let id = String($0.key.prefix(36))
            return snapshot.pending[id] != nil || snapshot.senderHandoffs.contains($0.key) ||
                stagingRows.contains(where: { $0.id == id })
        }
        for (id, bytes) in snapshot.previews where imagePreviews[id] == nil { imagePreviews[id] = UIImage(data: bytes) }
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
            let avatarLook: TrailLook?
        }
        let items: [Item]
    }

    func refreshPortraits(in room: ChatRoom) async {
        let token = roomGeneration
        let authors = Dictionary(messages.suffix(150).compactMap { $0.author }.map { ($0.id, $0) },
                                 uniquingKeysWith: { _, latest in latest })
        let ids = authors.values.filter {
            guard let stamp = $0.avatarExpiresAt, let expiry = try? ChatWire.date(stamp) else { return true }
            return ($0.avatarUrl == nil && $0.avatarLook == nil) || expiry.timeIntervalSinceNow < 30
        }.map(\.id).sorted()
        for start in stride(from: 0, to: ids.count, by: 50) {
            let query = PortraitQuery(authorIds: Array(ids.dropFirst(start).prefix(50)))
            guard let page: PortraitPage = try? await api.post("rooms/\(room.id)/avatar-links/", body: query),
                  !Task.isCancelled, token == roomGeneration, activeRoom?.id == room.id else { return }
            let refreshed = page.items.compactMap { row -> ChatAuthor? in
                guard var author = authors[row.authorId] else { return nil }
                author.avatarUrl = row.available ? row.avatarUrl : nil
                author.avatarLook = row.available ? row.avatarLook : nil
                author.avatarRevision = row.avatarRevision
                author.avatarExpiresAt = row.avatarExpiresAt
                return author
            }
            try? await store().refreshPortraits(room.id, authors: refreshed)
        }
        if !ids.isEmpty, token == roomGeneration { try? await publish(room) }
    }

    func loadEarlier() async throws {
        let span = performance.beginInterval("thread_earlier", id: performance.makeSignpostID())
        defer { performance.endInterval("thread_earlier", span) }
        guard let room = activeRoom, !loadingEarlier, hasEarlier else { return }
        let token = roomGeneration
        loadingEarlier = true
        defer { if token == roomGeneration { loadingEarlier = false } }
        if hasLocalHistory {
            limit += 30
            try await publish(room)
            return
        }
        guard let cursor else { return }
        do {
            let page: ChatHistory
            do {
                page = try await api.get("rooms/\(room.id)/messages/", query: ["cursor": cursor, "limit": "30"])
            } catch DestinationAPIError.http(410, _) {
                guard let before = try await store().before(room.id) else { throw ChatFailure.stale }
                page = try await api.get("rooms/\(room.id)/messages/", query: ["before_seq": before, "limit": "30"])
            }
            guard token == roomGeneration else { return }
            try await store().history(page, in: room, earlier: true)
            guard token == roomGeneration else { return }
            limit += page.items.count
            try await publish(room)
        } catch {
            if case DestinationAPIError.http(410, _) = error { throw ChatFailure.stale }
            if token == roomGeneration, isRevocation(error) { await invalidate(room.id) }
            throw error
        }
    }

    func read(through visible: Int64? = nil) async throws {
        guard let room = activeRoom, let last = messages.last(where: { $0.publishSeq != "0" }) else { return }
        let latest = try ChatWire.sequence(last.publishSeq)
        let seq = min(visible ?? latest, latest)
        guard seq > 0 else { return }
        if let thread = threads.first(where: { $0.id == room.id }), (Int64(thread.lastReadSeq) ?? 0) >= seq { return }
        guard acknowledgedRead < seq else { return }
        let epoch = generation
        try await store().markRead(seq, room: room.id)
        // A subsequent bubble invalidates SwiftUI's visibility task. Once persisted,
        // finish its request independently of the lifetime of that particular view.
        try await Task { @MainActor in
            guard generation == epoch, !retired else { return }
            try await flushReads()
        }.value
    }

    private func flushReads() async throws {
        guard !imageOffline else { return }
        guard !flushingReads else { moreReads = true; return }
        let epoch = generation
        flushingReads = true
        defer { if generation == epoch { flushingReads = false } }
        repeat {
            moreReads = false
            try await submitReadBatch(epoch: epoch)
        } while generation == epoch && moreReads && !imageOffline
    }

    private func submitReadBatch(epoch: UUID) async throws {
        let store = try await store()
        for (room, seq, requestID) in try await store.reads() {
            guard epoch == generation else { return }
            let value: ChatThread
            do { value = try await api.patch("rooms/\(room)/me/", body: ChatSetThreadBody(readThrough: seq), key: requestID) }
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
                badge = max(0, badge - (threads[i].muted ? 0 : threads[i].unread) + (value.muted ? 0 : value.unread))
                threads[i] = value
            }
            if epoch == generation, let session = NoticeHub.shared.current,
               session.account == destinationAPI.accountID, let through = Int64(value.lastReadSeq) {
                session.reconcileRead(room:room, through:through)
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

    private func hideRevoked(_ id: String) {
        thumbnailFrames.clear(room:id)
        recordingTeam?.accessRevoked(roomID: id)
        removeImage(in: id)
        if activeRoom?.id == id { close() }
        if backgroundRoom?.id == id { backgroundRoom = nil }
        if roomLoad?.id == id { resetRoom() }
        anchors[id] = nil
        anchorOffsets[id] = nil
        staging[id]?.task.cancel()
        staging[id] = nil
        waitingJobs.removeAll { $0.job.room == id }
        for (key, room) in workerRooms where room == id { workers[key]?.cancel() }
        draftVersions[id] = nil
        drafts[id] = nil
        if let old = threads.first(where: { $0.id == id }), !old.muted { badge = max(0, badge - old.unread) }
        threads.removeAll { $0.id == id }
    }

    func invalidate(_ id: String) async {
        inboxRequest = UUID()
        hideRevoked(id)
        try? await store().forget(id)
    }

    /// The socket is a low-latency hint. Only the server's scanned-through watermark can
    /// advance a checkpoint because the visible events may have gaps.
    func refreshOutingMessages(in roomID: String) async {
        guard activeRoom?.id == roomID else { return }
        await pull()
    }

    enum AnchorPosition {
        case timeline(ChatMessage), archive, missing
    }

    /// A push may be ahead of both the last cached page and the socket watermark.
    func locate(_ id: String, in roomID: String, published: Int64?) async -> AnchorPosition {
        guard activeRoom?.id == roomID else { return .missing }
        let token = roomGeneration
        func position() -> AnchorPosition? {
            if let item = messages.first(where: { $0.id == id }) { return .timeline(item) }
            if hasEarlier, let seq = published, seq > 0,
               let first = messages.compactMap({ Int64($0.publishSeq) }).min(), seq < first {
                return .archive
            }
            return nil
        }
        if let known = position() { return known }
        guard !imageOffline else { return .missing }
        if pulling {
            let (stream, signal) = AsyncStream<Void>.makeStream()
            pullWaiters[token, default: []].append(signal)
            for await _ in stream {}
            guard roomGeneration == token, !Task.isCancelled else { return .missing }
            if let known = position() { return known }
        }
        await pull()
        guard roomGeneration == token, !Task.isCancelled else { return .missing }
        if let known = position() { return known }
        if published == nil, hasEarlier, let thread = threads.first(where: { $0.id == roomID }),
           thread.firstUnreadId == id, let latest = thread.latestSeq.flatMap(Int64.init), latest <= after {
            return .archive
        }
        return .missing
    }

    private func pull() async {
        let span = performance.beginInterval("thread_delta", id: performance.makeSignpostID())
        defer { performance.endInterval("thread_delta", span) }
        guard let room = activeRoom else { return }
        guard !pulling else { needsPull = true; return }
        let token = roomGeneration
        pulling = true
        defer {
            if roomGeneration == token { pulling = false }
            pullWaiters.removeValue(forKey: token)?.forEach { $0.finish() }
        }
        do {
            let store = try await store()
            var start = after
            var through: String?
            repeat {
                needsPull = false
                let page: ChatEvents = try await api.get("rooms/\(room.id)/events/", query: [
                    "after": String(start), "through": through, "visibility_revision": String(room.visibilityRevision), "limit": "200"
                ])
                guard roomGeneration == token else { return }
                if through == nil { through = page.watermark }
                if page.scannedThrough == String(start), page.events.isEmpty, !page.hasMore { return }
                try await store.events(page, in: room, after: start)
                guard roomGeneration == token else { return }
                if page.events.contains(where: { ["message.updated", "message.removed", "message.location_removed"].contains($0.kind) }) {
                    invalidateArchive()
                }
                start = try ChatWire.sequence(page.scannedThrough)
                if page.events.isEmpty {
                    after = start
                    socket?.after = String(start)
                } else { try await publish(room) }
                if !page.hasMore {
                    through = nil
                    if !needsPull { break }
                }
            } while roomGeneration == token
        } catch {
            guard roomGeneration == token else { return }
            switch error {
            case ChatFailure.stale, DestinationAPIError.http(409, _), DestinationAPIError.http(410, _):
                await resync(room)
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
        guard foreground, !imageOffline else { return }
        if let socket {
            socket.select(activeRoom, after: String(after))
            return
        }
        updateConnection(false)
        let feed = UUID()
        feedGeneration = feed
        let socket = ChatSocket(api: api, room: activeRoom, after: String(after))
        self.socket = socket
        socket.start { [weak self] frame in
            guard let self, feedGeneration == feed else { return }
            await handle(frame)
        }
    }

    func refreshComposerAccess(_ id: String) async {
        guard !imageOffline, let room = activeRoom, room.id == id, room.teamEnded != true else { return }
        let token = roomGeneration
        guard (try? await store().needsWriteRefresh(id)) != false,
              roomGeneration == token, !imageOffline, !Task.isCancelled else { return }
        await refreshRoom(room)
    }

    private func refreshRoom(_ room: ChatRoom) async {
        if let refreshAccess { return await refreshAccess.value }
        let token = roomGeneration
        let task = Task { @MainActor in
            do {
                let current: ChatRoom = try await api.get("rooms/\(room.id)/")
                guard roomGeneration == token, current.id == room.id else { return }
                guard current.capabilities.contains("read") else { throw ChatFailure.permission }
                if current.visibilityRevision != room.visibilityRevision ||
                    current.team?.membershipEpoch != room.team?.membershipEpoch {
                    await resync(current)
                } else {
                    if activeRoom?.teamEnded == true && current.teamEnded != true { return }
                    if current.teamEnded == true { publicShare?.stop() }
                    activeRoom = current
                    if !current.chatAllowsSend || !current.capabilities.contains("image") { removeImage(in: current.id) }
                    try await store().updateAccess(current)
                    if let expiry = current.readValidUntil { accessExpires = try ChatWire.date(expiry) }
                }
            } catch {
                if roomGeneration == token, isRevocation(error) { await invalidate(room.id) }
            }
        }
        refreshAccess = task
        defer { if roomGeneration == token { refreshAccess = nil } }
        await task.value
    }

    // A head is reusable only after a successful delta for this runtime.
    // Missing hints (older servers), explicit changes and expiry always sync.
    func verifyPrivateChanges(revision: String?) async {
        if let revision, revision == verifiedPrivateRevision, privateWindow.remaining() > 0 { return }
        let epoch = generation
        verifiedPrivateRevision = nil
        do {
            try await syncPrivateChanges(epoch: epoch)
            guard generation == epoch else { return }
            verifiedPrivateRevision = revision
            privateWindow.recordSuccess()
        } catch { /* A failed delta must be retried on the next hint or reconnect. */ }
    }

    private func handle(_ frame: ChatFrame) async {
        let room = activeRoom
        switch frame.type {
        case "notice.changed","notice.removed","counter.changed","policy.changed","endpoint.revoked":
            guard let service = NoticeHub.shared.current,service.account == destinationAPI.accountID,
                  frame.bindingRev == nil || frame.bindingRev == service.binding else { return }
            let scene = frame.scene ?? ""
            if frame.type == "notice.changed",let event = frame.eventRef,let route = frame.routeRef {
                Task { await service.present(event:event,route:route,room:frame.roomId,claim:true,scene:scene) }
            }
            service.changeHint(reminders:scene.hasPrefix("plan.") || frame.type == "notice.removed")
            if frame.type == "policy.changed" { Task { await service.refreshPreferences() } }
            if frame.type == "endpoint.revoked" { service.stopEndpoint() }
            if frame.type == "notice.removed" || frame.type == "counter.changed" {
                if let ref = frame.eventRef, frame.type == "notice.removed" || frame.scene == nil {
                    service.seenEvents.insert(ref)
                    NoticeHub.shared.dismissBanner(ref)
                }
                if let room = frame.roomId, let seq = frame.readThrough.flatMap(Int64.init) {
                    Task { await service.clearRead(room:room,through:seq) }
                }
            }
            if frame.type == "counter.changed" { try? await refreshThreads() }
        case "ready":
            let epoch = generation
            let reconnect = interrupted
            interrupted = false
            updateConnection(true)
            if reconnect, let service = NoticeHub.shared.current,
               service.account == destinationAPI.accountID {
                service.changeHint()
            }
            await flushAvatarStops()
            guard generation == epoch else { return }
            await verifyPrivateChanges(revision: frame.privateRevision)
            guard generation == epoch else { return }
            // A real gap requires a delta even if the preceding sync was recent.
            try? await refreshThreads(ifStale: !reconnect)
            await resumeJobs()
            try? await flushReads()
        case "disconnected":
            interrupted = interrupted || connected
            updateConnection(false)
        case "subscribed", "room.event", "pong":
            if let event = frame.event, event.kind == "message.published", event.message?.attachments?.isEmpty == false {
                ChatPhotoTiming.mark("socket_received", event.subjectId)
            }
            guard let room, frame.roomId == room.id else { return }
            if let revision = frame.visibilityRevision, revision != room.visibilityRevision { await resync(room) }
            else if let seq = frame.event?.seq, let number = Int64(seq), number <= after { return }
            else if frame.watermark != String(after) { await pull() }
        case "personal.changed":
            await verifyPrivateChanges(revision: nil)
        case "inbox.changed", "services.changed":
            inboxDirty = true
            updateRevision += 1
            try? await refreshThreads()
        case "receipt.changed":
            if let id = frame.clientMessageId?.lowercased(), workers[id] == nil { await resumeJobs() }
        case "access.revoked", "permission.changed", "room.closed":
            if let id = frame.roomId ?? room?.id { await invalidate(id) }
            try? await refreshThreads()
        case "quota.changed", "relationship.changed", "room.changed":
            updateRevision += 1
            guard let room, frame.roomId == nil || frame.roomId == room.id else { return }
            await refreshRoom(room)
        case "resync_required":
            if let room, frame.roomId == nil || frame.roomId == room.id { await resync(room) }
        case "presence.changed", "avatar.changed":
            updateRevision += 1
        default: break
        }
    }
}
