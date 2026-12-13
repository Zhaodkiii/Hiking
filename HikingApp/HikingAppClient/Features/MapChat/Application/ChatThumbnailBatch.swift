import Foundation

/// One instance per account. Only simultaneously visible, explicitly revealed images participate.
@MainActor final class ChatThumbnailBatch {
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
