import Foundation
import UIKit

/// One instance per account. Only simultaneously visible, explicitly revealed images participate.
@MainActor final class ChatThumbnailBatch {
    private(set) var batchRequests = 0
    private(set) var objectRequests = 0
    private(set) var receivedBytes = 0
    func recordRequest() { objectRequests += 1 }
    func recordBody(_ count: Int) { receivedBytes += count }
    private typealias Waiter = CheckedContinuation<ChatLink, Error>
    private var pending: [String: [Waiter]] = [:]
    private var scheduled = false

    func link(for id: String, api: ChatAPI) async throws -> ChatLink {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { waiter in
            pending[id, default: []].append(waiter)
            guard !scheduled else { return }
            scheduled = true
            Task {
                try? await Task.sleep(for: .milliseconds(30))
                while !pending.isEmpty {
                    let ids = Array(pending.keys.prefix(20))
                    let batch = ids.map { ($0, pending.removeValue(forKey: $0) ?? []) }
                    do {
                        batchRequests += 1
                        let page: ChatLinks = try await api.post("media/access-batch/", body: ChatBatchLinksBody(mediaIds: ids))
                        for (key, group) in batch {
                            let link = page.items.first { $0.mediaId == key && $0.variant == "thumb" }
                            for item in group {
                                if let link { item.resume(returning: link) }
                                else { item.resume(throwing: ChatFailure.permission) }
                            }
                        }
                    } catch {
                        for (_, group) in batch { group.forEach { $0.resume(throwing: error) } }
                    }
                }
                scheduled = false
            }
        }
    }
}

/// The transcript owns one bounded local reader. It never requests signed links.
@MainActor final class ChatThumbnailPrefetch {
    private var work: Task<Void, Never>?
    private var planned: [ChatThumbnailFrames.Key] = []
    private var queue: [ChatAttachment] = []
    private var generation: UUID?
    isolated deinit { work?.cancel() }

    static func candidates(in messages: [ChatMessage], visible: ClosedRange<Int>,
                           room: String, direction: Int) -> [ChatAttachment] {
        guard messages.indices.contains(visible.lowerBound),
              messages.indices.contains(visible.upperBound) else { return [] }
        var result: [ChatAttachment] = []
        var seen = Set<String>()
        let ahead = direction > 0 ? 1 : -1
        let depth = min(24, max(6, visible.count * 2))
        for step in [ahead, -ahead] {
            let edge = step > 0 ? visible.upperBound : visible.lowerBound
            let limit = result.count + (step == ahead ? 8 : 2)
            for distance in 1...(step == ahead ? depth : min(6, depth)) {
                let index = edge + step * distance
                guard messages.indices.contains(index), result.count < limit else { break }
                let row = messages[index]
                guard row.roomId == room, row.publishSeq != "0", row.kind != "withdrawn",
                      row.kind != "revoked", let photos = row.attachments else { continue }
                let count = row.presentation == "stack" ? 3 : photos.count
                for photo in photos.prefix(count) where result.count < limit && photo.visibility == "visible"
                    && photo.version != nil && photo.availableVariants?.contains("thumb") != false {
                    if seen.insert(photo.id).inserted { result.append(photo) }
                }
            }
        }
        return result
    }

    func cancel() {
        work?.cancel()
        work = nil
        planned = []
        queue = []
        generation = nil
    }

    private static var available: Bool {
        HikingCacheConfiguration.chatLocalPrefetchEnabled && UIApplication.shared.applicationState == .active &&
            !ProcessInfo.processInfo.isLowPowerModeEnabled &&
            ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
    }

    func schedule(in messages: [ChatMessage], visible: ClosedRange<Int>, direction: Int, runtime: ChatRuntime) {
        guard Self.available, let active = runtime.activeRoom, active.peer?.foldMedia != true,
              active.capabilities.contains("read") else { cancel(); return }
        if generation != runtime.generation { cancel(); generation = runtime.generation }
        let photos = Self.candidates(in: messages, visible: visible, room: active.id, direction: direction)
        let keys = photos.compactMap { runtime.thumbnailFrames.key($0, pixels: 640, room: active) }
        guard keys != planned else { return }
        planned = keys
        // Preserve a read already joined by a visible cell. Drop obsolete queued work immediately.
        queue = photos
        guard work == nil else { return }
        work = Task(priority: .utility) { [weak self, weak runtime] in
            defer { if !Task.isCancelled { self?.work = nil } }
            while !Task.isCancelled, let self, let runtime, !queue.isEmpty, Self.available,
                  runtime.generation == generation, runtime.activeRoom?.id == active.id,
                  runtime.activeRoom?.peer?.foldMedia != true,
                  runtime.activeRoom?.visibilityRevision == active.visibilityRevision {
                let photo = queue.removeFirst()
                await runtime.warmThumbnail(photo, pixels: 640)
            }
        }
    }
}

extension HikingCacheConfiguration {
    nonisolated static let chatLocalPrefetchEnabled = true
}
