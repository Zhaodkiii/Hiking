import UIKit

/// The gallery has its own small budget: opening a large photo must not evict a screen of bubbles.
@MainActor final class ChatViewerCache {
    typealias Scope = ChatThumbnailFrames.Scope
    nonisolated struct Key: Hashable, Sendable {
        let scope: Scope
        let variant: String
    }
    private struct Frame {
        let key: Key
        let image: UIImage
        let until: Date
        let deadline: ContinuousClock.Instant
        let cost: Int
    }
    private var frames: [Frame] = []
    let local = HikingImageFlights<Key, UIImage?>()
    let downloads = HikingImageFlights<Key, UIImage>()
    private(set) var decodes = 0
    var scopes: [Scope] { frames.map { $0.key.scope } }

    func hit(_ key: Key) -> UIImage? {
        frames.removeAll { $0.until <= Date() || $0.deadline <= .now }
        guard let i = frames.firstIndex(where: { $0.key == key }) else { return nil }
        let frame = frames.remove(at: i)
        frames.append(frame)
        return frame.image
    }

    func decoded(_ image: UIImage, key: Key, until: Date?) {
        decodes += 1
        guard let until, until > Date(), let cg = image.cgImage else { return }
        let frame = Frame(key: key, image: image, until: until,
                          deadline: .now.advanced(by: .seconds(until.timeIntervalSinceNow)),
                          cost: cg.bytesPerRow * cg.height)
        frames.removeAll { $0.key == key }
        frames.append(frame)
        while frames.count > 3 || frames.reduce(0, { $0 + $1.cost }) > 64 * 1024 * 1024 {
            frames.removeFirst()
        }
    }

    func invalidate(_ scopes: Set<Scope>) { frames.removeAll { scopes.contains($0.key.scope) } }
    func cancelReads() { local.cancelAll(); downloads.cancelAll() }
    func release() { frames.removeAll() }
}

extension ChatAttachment {
    var galleryVariant: String {
        availableVariants?.contains("high") == true ? "high" : "display"
    }
}

extension ChatRuntime {
    private func viewerKey(_ photo: ChatAttachment) -> ChatThumbnailFrames.Key? {
        thumbnailFrames.key(photo, pixels: 640, room: activeRoom, variant: photo.galleryVariant)
    }

    func cachedViewerImage(_ photo: ChatAttachment) -> UIImage? {
        guard let key = viewerKey(photo) else { return nil }
        return thumbnailFrames.viewer.hit(.init(scope: key.scope, variant: photo.galleryVariant))
    }

    /// Resolve a tap before presentation. Never sign or fetch anything in this path.
    func localViewerImage(_ photo: ChatAttachment) async throws -> UIImage? {
        guard let room = activeRoom, let token = viewerKey(photo) else { return nil }
        let cache = thumbnailFrames.viewer
        let key = ChatViewerCache.Key(scope: token.scope, variant: photo.galleryVariant)
        if let hit = cache.hit(key) { return hit }
        let image = try await cache.local.value(for: key) { [self] in
            let store = try await store()
            var source = key.variant
            var data = try await store.media(photo.id, variant: source, room: room.id, version: key.scope.mediaVersion)
            if data == nil, source == "display" || imageOffline {
                let alternate = source == "display" ? "high" : "display"
                data = try await store.media(photo.id, variant: alternate, room: room.id, version: key.scope.mediaVersion)
                if data != nil { source = alternate }
            }
            if data == nil, key.scope.mine, key.scope.senderAuthorized {
                source = "sender"
                data = try await store.senderRendition(id: photo.id, room: room, variant: key.variant)
            }
            guard let data, let image = await HikingImageDecoder.shared.image(data, pixels: 4096) else { return nil }
            let until = try await store.mediaLease(id: photo.id, variant: source, room: room,
                serverID: key.scope.message, messageVersion: key.scope.messageVersion, mediaVersion: key.scope.mediaVersion)
            try Task.checkCancellation()
            guard viewerKey(photo) == token else { throw CancellationError() }
            guard let until, until > Date() else { return nil }
            cache.decoded(image, key: key, until: until)
            return image
        }
        guard viewerKey(photo) == token else { throw CancellationError() }
        return image
    }

    func viewerImage(_ photo: ChatAttachment) async throws -> UIImage {
        if let local = try await localViewerImage(photo) { return local }
        guard let room = activeRoom, let token = viewerKey(photo) else { throw ChatFailure.stale }
        let cache = thumbnailFrames.viewer
        let key = ChatViewerCache.Key(scope: token.scope, variant: photo.galleryVariant)
        let image = try await cache.downloads.value(for: key) { [self] in
            if let hit = cache.hit(key) { return hit }
            let bytes = try await ChatPublishedImage.load(key.variant, id: photo.id, runtime: self, checkedLocal: true)
            guard let image = await HikingImageDecoder.shared.image(bytes, pixels: 4096) else { throw ChatFailure.image }
            let until = try? await store().mediaLease(id: photo.id, variant: key.variant, room: room,
                serverID: key.scope.message, messageVersion: key.scope.messageVersion, mediaVersion: key.scope.mediaVersion)
            try Task.checkCancellation()
            guard viewerKey(photo) == token else { throw CancellationError() }
            cache.decoded(image, key: key, until: until)
            return image
        }
        guard viewerKey(photo) == token else { throw CancellationError() }
        return image
    }
}
