import Foundation
import Observation

/// Each attempt owns its meter. Late callbacks cannot update a replacement attempt.
@MainActor @Observable final class ChatUploadMeter {
    private let sizes: [Double]
    private var sent: [Double]
    private var finished: Set<Int> = []

    init(bytes: [Int]) {
        sizes = bytes.map { Double(max(1, $0)) }
        sent = Array(repeating: 0, count: bytes.count)
    }

    func record(_ fraction: Double, at index: Int) {
        guard sent.indices.contains(index), fraction.isFinite, !finished.contains(index) else { return }
        let next = min(1, fraction) * sizes[index]
        guard next > sent[index] else { return }
        sent[index] = next
    }

    func complete(_ index: Int) {
        guard sent.indices.contains(index) else { return }
        sent[index] = sizes[index]
        finished.insert(index)
    }

    func display(_ ordinal: Int?) -> ChatUploadDisplay {
        if let ordinal, sizes.indices.contains(ordinal) {
            return finished.contains(ordinal) ? .hidden : .transferring(sent[ordinal] / sizes[ordinal])
        }
        if finished.count == sizes.count { return .hidden }
        return .transferring(sent.reduce(0, +) / sizes.reduce(0, +))
    }
}

extension ChatRuntime {
    func send(_ body: ChatSend) async throws {
        guard let room = activeRoom, room.capabilities.contains("send") else { throw ChatFailure.permission }
        guard body.mediaId == nil, !["image", "image_text", "album"].contains(body.kind),
              imageDrafts[room.id] == nil else { throw ChatFailure.image }
        try await enqueueText(body, in: room, consumeDraft: false, epoch: generation)
    }

    func enqueueText(_ body: ChatSend, in room: ChatRoom, consumeDraft: Bool, epoch: UUID) async throws {
        var command = body
        command.clientMessageId = command.clientMessageId.lowercased()
        try await queue(ChatJob(room: room.id, command: command), room: room, bytes: nil, epoch: epoch, consumeDraft: consumeDraft)
    }

    func sendPreparedImage(metadata: ChatSend, draftID: String) async throws {
        guard let room = activeRoom, room.chatAllowsSend, room.capabilities.contains("image"),
              let draft = imageDrafts[room.id], draft.id == draftID, draft.canSend,
              let media = draft.record?.media, let bytes = draft.bytes, metadata.pin == nil, metadata.sticker == nil else { throw ChatFailure.stale }
        let caption = metadata.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard caption.count <= 500, caption.utf8.count <= 8192, !caption.contains("\0"),
              caption.components(separatedBy: .newlines).count <= 8 else { throw ChatFailure.protocolMismatch }
        var command = metadata
        command.clientMessageId = command.clientMessageId.lowercased()
        command.mediaId = nil
        command.body = caption.isEmpty ? nil : caption
        command.kind = caption.isEmpty ? "image" : "image_text"
        draft.phase = .sending
        let job = ChatJob(room: room.id, command: command, parts: [media], imageDraftID: draft.id,
                          preview: draft.thumbnail)
        let epoch = generation
        if let preview = draft.preview {
            stagePhotos(job.localMessage(in: room, date: Date().ISO8601Format()), previews: [preview])
        }
        do {
            try await queue(job, room: room, bytes: bytes, epoch: epoch)
            draft.cancel()
            if imageDrafts[room.id] === draft { imageDrafts[room.id] = nil }
        } catch {
            discardStagedPhotos(job.id)
            draft.phase = .ready
            if imageDrafts[room.id] === draft, draft.record?.expires ?? .distantPast <= Date() {
                removeImage(in: room.id)
            }
            throw error
        }
    }

    func submitAlbum(_ photos: [Data], sources: [String], highQuality: Bool, grouped: Bool,
                     metadata: ChatSend, room: ChatRoom, originalDraft: String, epoch: UUID,
                     preserveNewDraft: Bool = false) async throws {
        let caption = (metadata.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !photos.isEmpty, photos.count <= room.chatImageLimit, sources.count == photos.count,
              caption.count <= 500, caption.utf8.count <= 8192, !caption.contains("\0"),
              caption.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline }).count <= 8
        else { throw ChatFailure.protocolMismatch }
        var command = metadata
        command.clientMessageId = command.clientMessageId.lowercased()
        command.body = caption.isEmpty ? nil : caption
        command.kind = photos.count == 1 ? (caption.isEmpty ? "image" : "image_text") : "album"
        command.presentation = photos.count == 1 ? nil : grouped ? (photos.count == 4 ? "grid" : "stack") : "rows"
        ChatPhotoTiming.mark("describe", command.clientMessageId)
        let parts = try await ChatMediaTransfer.describe(photos, sources: sources, high: highQuality)
        ChatPhotoTiming.mark("thumb_begin", command.clientMessageId)
        let thumbnail = try await ChatMediaTransfer.jpeg(photos[0], edge: 480)
        ChatPhotoTiming.mark("thumb_done", command.clientMessageId)
        try Task.checkCancellation()
        guard epoch == generation, let current = activeRoom, current.id == room.id,
              current.visibilityRevision == room.visibilityRevision, current.team?.membershipEpoch == room.team?.membershipEpoch,
              current.chatAllowsSend, current.chatImageLimit >= parts.count, preserveNewDraft || draft(for: room.id) == originalDraft
        else { throw ChatFailure.stale }
        try await queue(ChatJob(room: room.id, command: command, parts: parts, preview: thumbnail),
                        room: current, bytes: nil, epoch: epoch, files: photos, consumeDraft: draft(for: room.id) == originalDraft)
        if epoch == generation, draft(for: room.id) == originalDraft { saveDraft("", for: room.id) }
    }

    private func queue(_ original: ChatJob, room: ChatRoom, bytes: Data?, epoch: UUID, files: [Data] = [],
                       consumeDraft: Bool = false) async throws {
        var job = original
        job.membershipEpoch = room.team?.membershipEpoch
        job.itineraryRevision = room.team?.itineraryRevision
        job.visibilityRevision = room.visibilityRevision
        if room.type == "destination" {
            if job.command.presenceSnapshot == nil { job.command.presenceSnapshot = ChatPresenceInput(identity: "unknown") }
            if job.command.location == nil { job.command.location = ChatLocationInput(state: "omitted") }
        }
        // submitText has already consumed the edit synchronously. A background transition
        // stops network workers, but must still finish the chained local transaction.
        if !job.parts.isEmpty || !consumeDraft {
            guard epoch == generation, activeRoom?.id == room.id else { throw ChatFailure.stale }
        }
        if !job.parts.isEmpty { ChatPhotoTiming.mark("persist_begin", job.id) }
        try await store().enqueue(job, in: room, bytes: bytes, files: files, consumeDraft: consumeDraft)
        if !job.parts.isEmpty { ChatPhotoTiming.mark("persist_done", job.id) }
        guard epoch == generation else { return }
        try? await publish(room)
        if !job.parts.isEmpty { ChatPhotoTiming.mark("projected", job.id) }
        if epoch == generation, !imageOffline { schedule(job) }
    }

    func retry(_ message: ChatMessage) async throws {
        guard message.mine, let id = message.clientMessageId, message.roomId == activeRoom?.id,
              retryingJobs.insert(id).inserted else { throw ChatFailure.stale }
        defer { retryingJobs.remove(id) }
        let epoch = generation
        let database = try await store()
        guard var job = try await database.jobs().first(where: { $0.id == id && $0.room == message.roomId }),
              job.phase == "failed" else { throw ChatFailure.stale }
        // The failed row can become visible just before its previous worker releases the lease.
        await workers[id]?.value
        guard generation == epoch, activeRoom?.id == job.room, workers[id] == nil,
              !waitingJobs.contains(where: { $0.job.id == id }),
              try await database.jobs().contains(where: { $0.id == id && $0.phase == "failed" }),
              generation == epoch, activeRoom?.id == job.room else { throw ChatFailure.stale }
        job.attempts = 0
        job.phase = "sending"
        try await database.update(job)
        guard generation == epoch else { return }
        schedule(job, recovering: true)
        if let room = activeRoom { try await publish(room) }
    }

    func cancel(_ message: ChatMessage) async throws {
        guard let id = message.clientMessageId, message.mine, let room = activeRoom, message.roomId == room.id else {
            throw ChatFailure.permission
        }
        let epoch = generation
        waitingJobs.removeAll { $0.job.id == id }
        let worker = workers[id]
        worker?.cancel()
        await worker?.value
        guard epoch == generation else { return }
        let database = try await store()
        guard var job = try await database.jobs().first(where: { $0.id == id && $0.room == room.id }) else {
            if let current = messages.first(where: { $0.clientMessageId == id && $0.publishSeq != "0" }) {
                try await revoke(current)
            }
            return
        }
        if job.phase == "rejected" {
            try await database.discard(job)
            try await publish(room)
            return
        }
        job.phase = "cancel_requested"
        try await database.update(job)
        try await publish(room)
        schedule(job, recovering: true)
    }

    private func finishCancellation(_ job: ChatJob, store: ChatStore) async throws {
        if let receipt = try await lookup(job) {
            var result = receipt
            if receipt.state == "published" {
                result = try await api.delete("rooms/\(job.room)/messages/\(receipt.messageId)/")
            }
            try await store.settle(result, room: job.room)
        } else {
            var ids = Set(job.command.mediaIds ?? [])
            for index in job.parts.indices {
                if let id = try await store.transferState(job.id, ordinal: index).id { ids.insert(id) }
            }
            for id in ids {
                do { let _: ChatMedia = try await api.delete("media/\(id)/") }
                catch DestinationAPIError.http(404, _) {}
            }
            try await store.discard(job)
        }
        if let room = activeRoom, room.id == job.room { try await publish(room) }
    }

    func revoke(_ message: ChatMessage) async throws {
        guard let room = activeRoom, room.id == message.roomId, message.mine else { throw ChatFailure.permission }
        let receipt: ChatReceipt = try await api.delete("rooms/\(room.id)/messages/\(message.id)/")
        guard activeRoom?.id == room.id else { return }
        try await store().settle(receipt, room: room.id)
        invalidateArchive()
        try await publish(room)
        try? await refreshThreads()
    }

    func resumeJobs() async {
        guard !imageOffline else { return }
        let epoch = generation
        guard let jobs = try? await store().jobs(), epoch == generation else { return }
        for job in jobs where !["failed", "rejected"].contains(job.phase) {
            schedule(job, recovering: true)
        }
    }

    private func schedule(_ job: ChatJob, recovering: Bool = false) {
        guard workers[job.id] == nil, !waitingJobs.contains(where: { $0.job.id == job.id }) else { return }
        waitingJobs.append((job, recovering))
        drainJobs()
    }

    // Publish in local order within a room. Parts of an album and unrelated rooms can run concurrently.
    private func drainJobs() {
        guard !imageOffline else { waitingJobs.removeAll(); return }
        while workers.count < 4, let index = waitingJobs.firstIndex(where: {
            !sendingTextRooms.contains($0.job.room)
        }) {
            let next = waitingJobs.remove(at: index)
            startWorker(next.job, recovering: next.recovering)
        }
    }

    private func startWorker(_ job: ChatJob, recovering: Bool) {
        let epoch = generation
        sendingTextRooms.insert(job.room)
        workerRooms[job.id] = job.room
        workers[job.id] = Task { [weak self] in
            guard let self else { return }
            defer {
                if epoch == generation {
                    workers[job.id] = nil
                    workerRooms[job.id] = nil
                    uploadMeters[job.id] = nil
                    sendingTextRooms.remove(job.room)
                    drainJobs()
                }
            }
            let owner = Int64.random(in: 2...Int64.max)
            guard let database = try? await store(),
                  (try? await database.claim(job.id, owner: owner)) == true else { return }
            let heartbeat = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                    guard let self, generation == epoch else { return }
                    if (try? await database.claim(job.id, owner: owner)) != true {
                        workers[job.id]?.cancel()
                        return
                    }
                }
            }
            await deliver(job, recovering: recovering, epoch: epoch)
            heartbeat.cancel()
            try? await database.release(job.id, owner: owner)
        }
    }

    private func lookup(_ job: ChatJob) async throws -> ChatReceipt? {
        do { return try await api.get("rooms/\(job.room)/receipts/\(job.id)/") }
        catch DestinationAPIError.http(404, _) { return nil }
    }

    private func deliver(_ initial: ChatJob, recovering: Bool, epoch: UUID) async {
        var job = initial
        var checkReceipt = recovering
        let delays = [1, 2, 4, 8, 16, 30]
        while generation == epoch && !Task.isCancelled {
            do {
                let store = try await store()
                if job.phase == "cancel_requested" {
                    try await finishCancellation(job, store: store)
                    return
                }
                var receipt = checkReceipt ? try await lookup(job) : nil
                if receipt == nil {
                    if checkReceipt {
                        // A missing receipt never authorizes replay into a revoked room.
                        let room: ChatRoom = try await api.get("rooms/\(job.room)/")
                        try job.verifyReplay(in: room, at: ChatWire.date(room.serverTime))
                        if !room.chatAllowsSend || (!job.parts.isEmpty && !room.capabilities.contains("image")) {
                            throw ChatFailure.permission
                        }
                    }
                    if !job.parts.isEmpty {
                        job.phase = "uploading"
                        try await store.update(job)
                        ChatPhotoTiming.mark("worker", job.id)
                        let uploads = try await uploadParts(job, database: store, epoch: epoch)
                        let ids = uploads.map(\.id)
                        job.command.uploadGenerations = uploads.map(\.generation)
                        guard ids.count == job.parts.count, Set(ids).count == ids.count else { throw ChatFailure.protocolMismatch }
                        job.command.mediaIds = ids
                        job.phase = "sending"
                        try await store.update(job)
                    }
                    try Task.checkCancellation()
                    guard epoch == generation else { return }
                    if !job.parts.isEmpty { ChatPhotoTiming.mark("submit", job.id) }
                    receipt = try await api.post("rooms/\(job.room)/messages/", body: job.command, key: job.id)
                }
                guard let receipt, receipt.clientMessageId == job.id, epoch == generation else { throw ChatFailure.protocolMismatch }
                if !job.parts.isEmpty {
                    ChatPhotoTiming.mark("receipt", job.id, link: receipt.messageId)
                }
                if activeRoom?.id == job.room, let remaining = receipt.remaining {
                    activeRoom?.peer?.remaining = remaining
                    activeRoom?.peer?.canSend = remaining > 0
                }
                guard receipt.state != "pending" else { throw ChatFailure.protocolMismatch }
                if !job.parts.isEmpty { ChatPhotoTiming.mark("settle", job.id, link: receipt.messageId) }
                if receipt.state == "rejected", job.imageDraftID != nil || !job.parts.isEmpty {
                    job.phase = "rejected"
                    try await store.update(job)
                } else {
                    try await store.settle(receipt, room: job.room)
                }
                guard epoch == generation else { return }
                if receipt.state == "rejected" { lastError = job.parts.isEmpty ? receipt.reasonCode ?? ChatFailure.rejected.localizedDescription : L10n.ui("图片未通过校验，请重新选择") }
                if let room = activeRoom, room.id == job.room { try await publish(room) }
                if !job.parts.isEmpty { ChatPhotoTiming.mark("settled", job.id) }
                // Release the sending lane immediately. One inbox update suffices for a burst.
                if !waitingJobs.contains(where: { $0.job.room == job.room }) {
                    Task { [weak self] in
                        guard let self, self.generation == epoch else { return }
                        try? await self.refreshThreads()
                    }
                }
                return
            } catch {
                guard epoch == generation, !Task.isCancelled, !(error is CancellationError) else { return }
                if imageOffline { return }
                if job.phase == "cancel_requested" {
                    lastError = error.localizedDescription
                    return
                }
                checkReceipt = true
                job.attempts += 1
                if !job.parts.isEmpty { ChatPhotoTiming.mark("retry", job.id, n: job.attempts) }
                let transient: Bool
                switch error {
                case let DestinationAPIError.http(status, _): transient = status >= 500 || status == 429 || status == 408
                case is URLError, ChatFailure.upload: transient = true
                default: transient = false
                }
                if !transient || job.attempts > delays.count {
                    job.phase = "failed"
                    if job.parts.isEmpty { lastError = error.localizedDescription }
                }
                try? await store().update(job)
                if let room = activeRoom, room.id == job.room { try? await publish(room) }
                if job.phase == "failed" { return }
                try? await Task.sleep(for: .seconds(Double(delays[job.attempts - 1]) * Double.random(in: 0.85...1.15)))
            }
        }
    }

}

extension ChatRoom {
    var chatImageLimit: Int {
        guard chatAllowsSend, capabilities.contains("image") else { return 0 }
        if let count = limits?.photosPerSend { return max(0, min(9, count)) }
        if type == "direct", peer?.isMutual != true && peer?.hasDialogue != true { return 1 }
        return 9
    }
}

extension ChatRuntime {
    private struct Uploaded: Sendable { let id: String; let generation: Int }
    private struct BatchBody: Encodable { let items: [ChatAllocateMediaBody] }
    private struct BatchGrant: Decodable { let items: [ChatMedia] }

    private func uploadParts(_ job: ChatJob, database: ChatStore, epoch: UUID) async throws -> [Uploaded] {
        let meter = ChatUploadMeter(bytes: job.parts.map(\.bytes))
        uploadMeters[job.id] = meter
        var fresh = [Int: ChatMedia]()
        var missing = [Int]()
        var parts = job.parts
        for i in parts.indices {
            let state = try await database.transferState(job.id, ordinal: i)
            parts[i].clientMediaId = state.allocation
            if state.id == nil { missing.append(i) }
        }
        if missing.count > 1 {
            ChatPhotoTiming.mark("allocate", job.id, n: missing.count)
            let batch: BatchGrant = try await api.post("rooms/\(job.room)/media-batch/",
                body: BatchBody(items: missing.map { parts[$0] }))
            guard generation == epoch, batch.items.count == missing.count,
                  Set(batch.items.map(\.id)).count == missing.count else { throw ChatFailure.protocolMismatch }
            for (index, item) in zip(missing, batch.items) {
                try Task.checkCancellation()
                try await database.progress(job.id, ordinal: index, mediaID: item.id, ready: false)
                fresh[index] = item
                ChatPhotoTiming.mark("allocated", job.id, link: item.id, n: index)
            }
        }
        var result = [Uploaded]()
        let grants = fresh
        for i in stride(from: 0, to: job.parts.count, by: 2) {
            try Task.checkCancellation()
            async let first = uploadPart(job, meter: meter, index: i, grant: grants[i], database: database, epoch: epoch)
            if i + 1 < job.parts.count {
                async let second = uploadPart(job, meter: meter, index: i + 1, grant: grants[i + 1], database: database, epoch: epoch)
                result += try await [first, second]
            } else { result.append(try await first) }
        }
        return result
    }

    private func uploadPart(_ job: ChatJob, meter: ChatUploadMeter, index: Int, grant: ChatMedia?, database: ChatStore, epoch: UUID) async throws -> Uploaded {
        var part = job.parts[index]
        let saved = try await database.transferState(job.id, ordinal: index)
        part.clientMediaId = saved.allocation
        guard epoch == generation else { throw CancellationError() }
        var media: ChatMedia
        do {
            if let grant {
                media = grant
            } else if let id = saved.id {
                // A lost PUT acknowledgement needs one reconciliation request. A
                // confirmed part only needs its current generation and expiry.
                if saved.ready {
                    media = try await api.get("media/\(id)/")
                } else {
                    media = try await api.post("media/\(id)/renew/")
                }
                guard media.id == id else { throw ChatFailure.protocolMismatch }
            } else {
                ChatPhotoTiming.mark("allocate", job.id, n: index)
                media = try await api.post("rooms/\(job.room)/media/", body: part)
                ChatPhotoTiming.mark("allocated", job.id, link: media.id, n: index)
                try await database.progress(job.id, ordinal: index, mediaID: media.id, ready: false)
            }
            _ = try media.verifiedExpiry(id: media.id)
        } catch DestinationAPIError.http(let status, let code)
                    where (status == 410 && code == "MEDIA_EXPIRED") ||
                          (status == 404 && code == "MEDIA_NOT_FOUND" && saved.id != nil) {
            try Task.checkCancellation()
            guard epoch == generation else { throw CancellationError() }
            part.clientMediaId = try await database.replaceExpiredTransfer(job.id, ordinal: index, allocation: saved.allocation)
            media = try await api.post("rooms/\(job.room)/media/", body: part)
            try await database.progress(job.id, ordinal: index, mediaID: media.id, ready: false)
        }
        let id = media.id
        _ = try media.verifiedExpiry(id: id)
        guard epoch == generation, let version = media.generation, version > 0 else { throw ChatFailure.stale }
        if media.state == "allocated", !saved.ready || media.upload != nil {
            guard let upload = media.upload else { throw ChatFailure.upload }
            ChatPhotoTiming.mark("upload_read", id, link: job.id, n: index)
            let bytes = try await database.transferBytes(job.id, ordinal: index)
            try Task.checkCancellation()
            guard epoch == generation else { throw CancellationError() }
            ChatPhotoTiming.mark("upload_begin", id, n: bytes.count)
            try await uploadImage(upload, part, bytes) { [weak meter] fraction in
                Task { @MainActor in meter?.record(fraction, at: index) }
            }
            ChatPhotoTiming.mark("upload_done", id)
        } else if !["allocated", "ready"].contains(media.state) {
            throw ChatFailure.rejected
        }
        try Task.checkCancellation()
        try await database.progress(job.id, ordinal: index, mediaID: id, ready: true)
        meter.complete(index)
        return Uploaded(id: id, generation: version)
    }
}
