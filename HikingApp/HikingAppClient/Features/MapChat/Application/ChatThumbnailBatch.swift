import Foundation
import UIKit

/// One instance per account. Only simultaneously visible, explicitly revealed images participate.
@MainActor final class ChatThumbnailBatch {
    let prefetch = ChatThumbnailPrefetch()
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

/// Keep at most one low-priority neighbourhood per conversation. Never request a URL here.
@MainActor final class ChatThumbnailPrefetch {
    private var work: Task<Void, Never>?

    static func neighbours(of message: ChatMessage, in messages: [ChatMessage]) -> [ChatAttachment] {
        guard let index = messages.firstIndex(where: { $0.id == message.id && $0.roomId == message.roomId })
        else { return [] }
        return [-1, 1].compactMap { direction in
            for distance in 1...6 {
                let position = index + direction * distance
                guard messages.indices.contains(position) else { break }
                let next = messages[position]
                guard next.roomId == message.roomId, next.publishSeq != "0",
                      next.kind != "withdrawn", next.kind != "revoked",
                      let photos = next.attachments else { continue }
                let eligible = photos.filter { $0.visibility == "visible" && $0.version != nil }
                if let photo = direction < 0 ? eligible.last : eligible.first { return photo }
            }
            return nil
        }
    }

    func schedule(after message: ChatMessage, runtime: ChatRuntime) {
        work?.cancel()
        guard HikingCacheConfiguration.chatLocalPrefetchEnabled,
              let active = runtime.activeRoom, active.id == message.roomId, active.peer?.foldMedia != true,
              !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        let revision = runtime.thumbnailRevision
        let generation = runtime.generation
        work = Task(priority: .utility) { [weak runtime] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let runtime, UIApplication.shared.applicationState == .active,
                  ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else { return }
            for photo in Self.neighbours(of: message, in: runtime.messages) {
                guard !Task.isCancelled, runtime.generation == generation, runtime.thumbnailRevision == revision,
                      runtime.activeRoom?.id == active.id, runtime.activeRoom?.peer?.foldMedia != true,
                      runtime.activeRoom?.visibilityRevision == active.visibilityRevision else { return }
                await runtime.warmThumbnail(photo, pixels: 640)
            }
        }
    }
}

extension HikingCacheConfiguration {
    nonisolated static let chatLocalPrefetchEnabled = true
}
