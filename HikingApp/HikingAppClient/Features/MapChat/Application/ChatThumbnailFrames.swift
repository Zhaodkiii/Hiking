import UIKit
import Observation

struct ChatThumbnailMetrics {
    var memoryHits = 0, localHits = 0, misses = 0, decodes = 0, coalesced = 0
    var warmHits = 0, evictions = 0, count = 0, bytes = 0
}

/// Lives only as long as one account runtime. UI reads never enter SQLite or decode image data.
@MainActor @Observable
final class ChatThumbnailFrames {
    nonisolated struct Scope: Hashable, Sendable {
        let room, media, message: String
        let visibility, membership, mediaVersion, messageVersion: Int
        let mine, senderAuthorized: Bool
    }
    nonisolated struct Key: Hashable, Sendable {
        let scope: Scope
        let pixels: Int
        let revision: Int
    }
    private struct Frame {
        let image: UIImage
        let cost: Int
        var used: UInt64
        var warmed: Bool
    }
    private struct Deadline {
        let wall: Date
        let monotonic: ContinuousClock.Instant
        var valid: Bool { Date() < wall && ContinuousClock.now < monotonic }
    }
    @ObservationIgnored private var current: [String:Scope] = [:]
    @ObservationIgnored private var frames: [Key:Frame] = [:]
    @ObservationIgnored private var deadlines: [Scope:Deadline] = [:]
    @ObservationIgnored private var expiryTask: Task<Void,Never>?
    @ObservationIgnored private var nextExpiry: ContinuousClock.Instant?
    @ObservationIgnored private var counter: UInt64 = 0
    @ObservationIgnored private var stats = ChatThumbnailMetrics()
    @ObservationIgnored private var memoryObserver: NSObjectProtocol?
    @ObservationIgnored let viewer = ChatViewerCache()
    @ObservationIgnored let disk = HikingImageFlights<Key,UIImage?>()
    @ObservationIgnored let foreground = HikingImageFlights<Key,UIImage>()
    private(set) var revision = 0
    private var changes: [String:Int] = [:]
    private var serial = 0

    init() {
        memoryObserver = NotificationCenter.default.addObserver(forName:UIApplication.didReceiveMemoryWarningNotification,
            object:nil,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated { self?.releaseFrames() }
            }
    }
    isolated deinit {
        expiryTask?.cancel()
        if let memoryObserver { NotificationCenter.default.removeObserver(memoryObserver) }
    }
    var metrics: ChatThumbnailMetrics {
        var result = stats
        result.coalesced = disk.joined + foreground.joined
        result.count = frames.count
        return result
    }
    func stamp(_ media:String) -> Int { changes[media] ?? revision }
    func project(room:ChatRoom, messages:[ChatMessage], senderHandoffs:Set<String>) {
        var next = [String:Scope]()
        for message in messages where message.roomId == room.id && message.publishSeq != "0" {
            guard message.kind != "withdrawn", message.kind != "revoked",
                  message.mine || room.peer?.foldMedia != true else { continue }
            for photo in message.attachments ?? [] where photo.visibility != "folded" {
                next[photo.id] = Scope(room:room.id, media:photo.id, message:message.id,
                    visibility:room.visibilityRevision, membership:room.team?.membershipEpoch ?? 0,
                    mediaVersion:photo.version ?? 0, messageVersion:message.version, mine:message.mine,
                    senderAuthorized:message.clientMessageId.map { senderHandoffs.contains(photo.localPreviewKey($0)) } ?? false)
            }
        }
        let removed = current.values.filter { next[$0.media] != $0 }
        current = next
        if !removed.isEmpty { invalidate(Set(removed)) }
    }
    func key(_ image:ChatAttachment, pixels:Int, room:ChatRoom?, variant:String = "thumb") -> Key? {
        guard let room, room.capabilities.contains("read"), let scope = current[image.id],
              scope.room == room.id, scope.membership == room.team?.membershipEpoch ?? 0,
              scope.visibility == room.visibilityRevision, scope.mediaVersion == image.version ?? 0,
              image.visibility != "folded", scope.mine || room.peer?.foldMedia != true,
              image.availableVariants?.contains(variant) != false else { return nil }
        return Key(scope:scope,pixels:min(640,max(1,pixels)),revision:stamp(image.id))
    }
    func hit(_ key:Key, warm:Bool = false) -> UIImage? {
        guard var frame = frames[key], deadlines[key.scope]?.valid == true else { return nil }
        counter &+= 1
        frame.used = counter
        if !warm {
            stats.memoryHits += 1
            if frame.warmed { stats.warmHits += 1; frame.warmed = false }
        }
        frames[key] = frame
        return frame.image
    }
    func decoded(local:Bool) {
        stats.decodes += 1
        if local { stats.localHits += 1 }
    }
    func miss() { stats.misses += 1 }
    func insert(_ image:UIImage, key:Key, until:Date, warmed:Bool) {
        let remaining = until.timeIntervalSinceNow
        guard remaining > 0, let cg = image.cgImage else { return }
        let size = cg.bytesPerRow * cg.height
        counter &+= 1
        let frame = Frame(image:image,cost:size,used:counter,warmed:warmed)
        stats.bytes += size - (frames.updateValue(frame,forKey:key)?.cost ?? 0)
        deadlines[key.scope] = Deadline(wall:until,monotonic:.now.advanced(by:.seconds(remaining)))
        while stats.bytes > 20_000_000 || frames.count > 96 {
            guard let oldest = frames.min(by:{ $0.value.used < $1.value.used }) else { break }
            frames.removeValue(forKey:oldest.key)
            stats.bytes -= oldest.value.cost
            stats.evictions += 1
        }
        armTimer()
    }
    private func armTimer() {
        let earliest = deadlines.values.map(\.monotonic).min()
        guard earliest != nextExpiry else { return }
        expiryTask?.cancel()
        nextExpiry = earliest
        guard let earliest else { return }
        expiryTask = Task { [weak self] in
            do { try await Task.sleep(until:earliest,clock:.continuous) } catch { return }
            guard let self else { return }
            nextExpiry = nil
            invalidate(Set(deadlines.compactMap { $0.value.valid ? nil : $0.key }))
            armTimer()
        }
    }
    private func invalidate(_ scopes:Set<Scope>) {
        guard !scopes.isEmpty else { return }
        for key in frames.keys where scopes.contains(key.scope) {
            stats.bytes -= frames.removeValue(forKey:key)?.cost ?? 0
        }
        viewer.invalidate(scopes)
        for scope in scopes {
            deadlines[scope] = nil
            serial &+= 1
            changes[scope.media] = serial
        }
        armTimer()
    }
    private func releaseFrames() {
        viewer.release()
        frames.removeAll()
        stats.bytes = 0
    }
    func leave() {
        viewer.cancelReads()
        foreground.cancelAll()
        disk.cancelAll()
        serial &+= 1
        revision = serial
        changes.removeAll()
        current.removeAll()
        // Retain the authorized images without the old view's request generation.
        frames = Dictionary(uniqueKeysWithValues:frames.map {
            (Key(scope:$0.key.scope,pixels:$0.key.pixels,revision:revision),$0.value)
        })
    }
    func clear(room:String? = nil) {
        if let room {
            invalidate(Set((Array(deadlines.keys) + Array(current.values) + viewer.scopes).filter { $0.room == room }))
        } else {
            foreground.cancelAll()
            disk.cancelAll()
            releaseFrames()
            deadlines.removeAll()
            armTimer()
            serial &+= 1
            revision = serial
            changes.removeAll()
        }
    }
    func clear(media:String?) {
        guard let media else { clear(); return }
        invalidate(Set((Array(deadlines.keys) + Array(current.values) + viewer.scopes).filter { $0.media == media }))
    }
}

extension ChatRuntime {
    var thumbnailRevision:Int { thumbnailFrames.revision }
    func thumbnailRevision(for attachment:ChatAttachment) -> Int { thumbnailFrames.stamp(attachment.id) }
    var thumbnailMetrics:ChatThumbnailMetrics { thumbnailFrames.metrics }

    func cachedThumbnail(_ attachment:ChatAttachment, pixels:Int) -> UIImage? {
        guard let key = thumbnailFrames.key(attachment,pixels:pixels,room:activeRoom) else { return nil }
        return thumbnailFrames.hit(key)
    }

    func warmThumbnail(_ attachment:ChatAttachment,pixels:Int) async {
        _ = try? await localThumbnail(attachment,pixels:pixels,warm:true)
    }

    private func localThumbnail(_ attachment:ChatAttachment,pixels:Int,warm:Bool) async throws -> UIImage? {
        let cache = thumbnailFrames
        guard let room = activeRoom, let key = cache.key(attachment,pixels:pixels,room:room) else { return nil }
        if let hit = cache.hit(key,warm:warm) { return hit }
        let frame = try await cache.disk.value(for:key) { [self] in
            let store = try await store()
            let scope = key.scope
            var variant = "thumb"
            var data = try? await store.media(scope.media,variant:"thumb",room:room.id,version:scope.mediaVersion)
            // Clearing thumbnails must not force a GET when a larger local rendition exists.
            for source in ["display", "high"] where data == nil {
                variant = source
                data = try await store.media(scope.media, variant: source, room: room.id, version: scope.mediaVersion)
            }
            if data == nil && scope.mine && scope.senderAuthorized {
                variant = "sender"
                data = try? await store.senderRendition(id:scope.media,room:room,variant:"thumb")
            }
            try Task.checkCancellation()
            guard let data, let decoded = await HikingImageDecoder.shared.image(data,pixels:key.pixels) else { return nil }
            let until = try await store.mediaLease(id:scope.media,variant:variant,room:room,serverID:scope.message,
                messageVersion:scope.messageVersion,mediaVersion:scope.mediaVersion)
            try Task.checkCancellation()
            guard cache.key(attachment,pixels:pixels,room:activeRoom) == key else { throw CancellationError() }
            guard let until, until > Date() else { return nil }
            cache.decoded(local:true)
            cache.insert(decoded,key:key,until:until,warmed:warm)
            return decoded
        }
        guard cache.key(attachment,pixels:pixels,room:activeRoom) == key else { throw CancellationError() }
        return frame
    }

    func thumbnail(_ attachment:ChatAttachment,pixels:Int) async throws -> UIImage {
        if let hit = try await localThumbnail(attachment,pixels:pixels,warm:false) { return hit }
        let cache = thumbnailFrames
        guard let room = activeRoom, attachment.visibility != "folded" else { throw ChatFailure.permission }
        guard let key = cache.key(attachment,pixels:pixels,room:room) else { throw ChatFailure.stale }
        let frame = try await cache.foreground.value(for:key) { [self] in
            if let hit = cache.hit(key) { return hit }
            cache.miss()
            let bytes = try await ChatPublishedImage.load("thumb",id:attachment.id,runtime:self,checkedLocal:true)
            guard let image = await HikingImageDecoder.shared.image(bytes,pixels:key.pixels) else { throw ChatFailure.image }
            let scope = key.scope
            let until = try? await store().mediaLease(id:scope.media,variant:"thumb",room:room,
                serverID:scope.message,messageVersion:scope.messageVersion,mediaVersion:scope.mediaVersion)
            try Task.checkCancellation()
            guard cache.key(attachment,pixels:pixels,room:activeRoom) == key else { throw CancellationError() }
            cache.decoded(local:false)
            if let until { cache.insert(image,key:key,until:until,warmed:false) }
            return image
        }
        guard cache.key(attachment,pixels:pixels,room:activeRoom) == key else { throw CancellationError() }
        return frame
    }
}
