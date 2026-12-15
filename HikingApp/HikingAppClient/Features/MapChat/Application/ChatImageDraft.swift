import Foundation
import Observation
import UIKit

nonisolated struct ChatImageRecord: Codable, Sendable {
    let room: String
    let selection: String
    let media: ChatAllocateMediaBody
    var mediaID: String?
    var expires: Date
}

typealias ChatImageUpload = @Sendable (ChatUpload, ChatAllocateMediaBody, Data,
                                       @escaping @Sendable (Double) -> Void) async throws -> Void

@Observable @MainActor
final class ChatImageDraft: Identifiable {
    enum Phase { case preparing, uploading, confirming, ready, failed, sending }
    let id: String
    let room: String
    var phase = Phase.preparing
    var progress: Double = 0
    var preview: UIImage?
    var error: String?
    var offline = false
    var immediate: ChatSend?
    var record: ChatImageRecord?
    var mediaID: String? { record?.mediaID }
    var canSend: Bool {
        phase == .ready && !offline && mediaID != nil && (record?.expires ?? .distantPast) > Date()
    }
    @ObservationIgnored var thumbnail: Data?
    @ObservationIgnored var bytes: Data?
    @ObservationIgnored var operation: Task<Void, Never>?
    @ObservationIgnored var timer: Task<Void, Never>?
    @ObservationIgnored var removed = false

    init(room: String, id: String = UUID().uuidString.lowercased()) {
        self.id = id
        self.room = room
    }

    func cancel() {
        operation?.cancel()
        timer?.cancel()
    }
}

extension ChatMedia {
    nonisolated func verifiedExpiry(id: String) throws -> Date {
        guard mediaId == id, messageId == nil, let expiresAt else { throw ChatFailure.protocolMismatch }
        let date = try ChatWire.date(expiresAt)
        guard date > Date(), state != "expired" else { throw DestinationAPIError.http(410, "MEDIA_EXPIRED") }
        return date
    }
}

extension ChatRuntime {
    func imageDraft(for room: String) -> ChatImageDraft? { imageDrafts[room] }

    func imagePreview(for message: ChatMessage) -> UIImage? {
        guard message.mine, message.roomId == activeRoom?.id, let id = message.clientMessageId else { return nil }
        return imagePreviews[id]
    }

    func imageNetworkChanged(offline: Bool) {
        guard imageOffline != offline else { return }
        imageOffline = offline
        for draft in imageDrafts.values where draft.phase != .sending {
            draft.offline = offline
            if offline {
                draft.error = "等待网络"
            } else if draft.error == "等待网络" {
                draft.error = nil
                if draft.phase == .failed { retryImage(in: draft.room) }
            }
        }
    }

    func selectImage(_ data: Data, source: String, room: ChatRoom, sendOnUpload: Bool = false) {
        guard let current = activeRoom, room.id == current.id, current.chatAllowsSend,
              current.capabilities.contains("image"), imageDrafts[room.id]?.phase != .sending else { return }
        removeImage(in: room.id)
        let draft = ChatImageDraft(room: room.id)
        if sendOnUpload {
            // Snapshot only the photo. Unsubmitted text and location stay in the composer.
            let live = room.type == "destination"
            draft.immediate = ChatSend(clientMessageId: draft.id, kind: "image",
                presenceSnapshot: live ? ChatPresenceInput(identity: "unknown") : nil,
                location: live ? ChatLocationInput(state: "omitted") : nil)
        }
        draft.offline = imageOffline
        imageDrafts[room.id] = draft
        prepareImage(draft, source: source, input: data)
    }

    func restoreImage(in room: ChatRoom) async {
        let token = generation
        guard imageDrafts[room.id] == nil, let (record, bytes) = try? await store().image(room.id),
              token == generation, activeRoom?.id == room.id, imageDrafts[room.id] == nil else { return }
        let draft = ChatImageDraft(room: room.id, id: record.selection)
        draft.record = record
        draft.bytes = bytes
        draft.offline = imageOffline
        imageDrafts[room.id] = draft
        guard room.chatAllowsSend, room.capabilities.contains("image") else { removeImage(in: room.id); return }
        prepareImage(draft)
    }

    func retryImage(in room: String) {
        guard let draft = imageDrafts[room], draft.phase == .failed, draft.record != nil,
              activeRoom?.id == room, !imageOffline else { return }
        prepareImage(draft)
    }

    func removeImage(in room: String) {
        guard let draft = imageDrafts[room], draft.phase != .sending else { return }
        imageDrafts[room] = nil
        draft.removed = true
        draft.cancel()
        releaseImage(draft.mediaID)
        if let db = try? store() {
            Task { try? await db.removeImage(room, selection: draft.id) }
        }
    }

    func releaseImage(_ id: String?) {
        guard let id else { return }
        Task { [api] in let _: ChatMedia? = try? await api.delete("media/\(id)/") }
    }

    private func watchExpiry(_ date: Date, draft: ChatImageDraft) {
        draft.timer?.cancel()
        draft.timer = Task { [weak self, weak draft] in
            do { try await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow))) } catch { return }
            guard let self, let draft, imageDrafts[draft.room] === draft, draft.phase != .sending else { return }
            removeImage(in: draft.room)
            lastError = "图片已过期，请重新选图。"
        }
    }

    private func prepareImage(_ draft: ChatImageDraft, source: String = "album", input: Data? = nil) {
        draft.phase = .preparing
        draft.progress = 0
        draft.error = nil
        draft.operation = Task { [weak self, weak draft] in
            guard let self, let draft else { return }
            do {
                if draft.thumbnail == nil, let raw = input ?? draft.bytes {
                    let thumb = try await ChatMediaTransfer.jpeg(raw, sizes: [480])
                    try Task.checkCancellation()
                    draft.thumbnail = thumb
                    draft.preview = UIImage(data: thumb)
                }
                if let input {
                    let bytes = try await ChatMediaTransfer.jpeg(input)
                    try Task.checkCancellation()
                    guard let size = UIImage(data: bytes)?.size else { throw ChatFailure.image }
                    let media = ChatAllocateMediaBody(clientMediaId: draft.id, mime: "image/jpeg",
                                                       bytes: bytes.count, sha256: ChatDatabase.fingerprint(bytes), source: source,
                                                       width: Int(size.width), height: Int(size.height))
                    draft.record = ChatImageRecord(room: draft.room, selection: draft.id, media: media,
                                                   expires: Date().addingTimeInterval(900))
                    draft.bytes = bytes
                }
                guard let record = draft.record, let bytes = draft.bytes else { throw ChatFailure.image }
                watchExpiry(record.expires, draft: draft)
                try Task.checkCancellation()
                if record.mediaID == nil { try await store().saveImage(record, bytes: bytes) }
                try Task.checkCancellation()
                guard !imageOffline else { throw URLError(.notConnectedToInternet) }
                try await uploadDraft(draft, record: record, bytes: bytes)
                try Task.checkCancellation()
                draft.phase = .ready
                draft.progress = 1
                if let command = draft.immediate, activeRoom?.id == draft.room,
                   imageDrafts[draft.room] === draft, !imageOffline {
                    try await sendPreparedImage(metadata: command, draftID: draft.id)
                }
            } catch {
                guard !Task.isCancelled, imageDrafts[draft.room] === draft else { return }
                if case DestinationAPIError.http(410, _) = error {
                    removeImage(in: draft.room)
                    lastError = "图片已过期，请重新选图。"
                } else {
                    draft.phase = .failed
                    draft.error = imageOffline ? "等待网络" : error.localizedDescription
                }
            }
        }
    }

    // Upload and confirmation are deliberately independent of the message outbox.
    private func uploadDraft(_ draft: ChatImageDraft, record original: ChatImageRecord, bytes: Data) async throws {
        var record = original
        var value: ChatMedia
        if let id = record.mediaID {
            value = try await api.get("media/\(id)/")
        } else {
            // Finish an in-flight allocation so a discarded selection can release its object.
            let allocation = Task { [api] () -> ChatMedia in
                try await api.post("rooms/\(original.room)/media/", body: original.media)
            }
            value = try await allocation.value
            if draft.removed { releaseImage(value.mediaId) }
            try Task.checkCancellation()
            record.mediaID = value.mediaId
        }
        try Task.checkCancellation()
        guard let id = record.mediaID else { throw ChatFailure.protocolMismatch }
        record.expires = try value.verifiedExpiry(id: id)
        draft.record = record
        watchExpiry(record.expires, draft: draft)
        try await store().saveImage(record)
        let completion = ChatCompleteMediaBody(checksum: record.media.sha256)
        if value.state == "allocated" && (original.mediaID != nil || value.upload == nil) {
            try Task.checkCancellation()
            draft.phase = .confirming
            do {
                value = try await api.post("media/\(id)/complete/", body: completion)
            } catch DestinationAPIError.http(409, "OBJECT_NOT_UPLOADED") {
                try Task.checkCancellation()
                value = try await api.post("media/\(id)/renew/")
                _ = try value.verifiedExpiry(id: id)
            }
        }
        try Task.checkCancellation()
        if value.state == "allocated", let grant = value.upload {
            draft.phase = .uploading
            try await uploadImage(grant, record.media, bytes) { [weak draft] fraction in
                Task { @MainActor in
                    guard let draft, draft.phase == .uploading else { return }
                    draft.progress = max(draft.progress, min(1, fraction))
                }
            }
            try Task.checkCancellation()
            if value.phase == "direct" { return }
            draft.phase = .confirming
            value = try await api.post("media/\(id)/complete/", body: completion)
        }
        try Task.checkCancellation()
        guard value.state == "uploaded" else { throw ChatFailure.upload }
        record.expires = try value.verifiedExpiry(id: id)
        draft.record = record
        watchExpiry(record.expires, draft: draft)
        try await store().saveImage(record)
    }
}
