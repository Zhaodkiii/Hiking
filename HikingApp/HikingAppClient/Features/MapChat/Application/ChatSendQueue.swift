import Foundation

extension ChatRuntime {
    func send(_ body: ChatSend) async throws {
        guard let room = activeRoom, room.capabilities.contains("send") else { throw ChatFailure.permission }
        guard body.mediaId == nil, !["image", "image_text"].contains(body.kind),
              imageDrafts[room.id] == nil else { throw ChatFailure.image }
        var command = body
        command.clientMessageId = command.clientMessageId.lowercased()
        try await queue(ChatJob(room: room.id, command: command), room: room, bytes: nil)
    }

    func sendPreparedImage(metadata: ChatSend, draftID: String) async throws {
        guard let room = activeRoom, room.chatAllowsSend, room.capabilities.contains("image"),
              let draft = imageDrafts[room.id], draft.id == draftID, draft.canSend, !imageOffline,
              let id = draft.mediaID, metadata.pin == nil, metadata.sticker == nil else { throw ChatFailure.stale }
        let caption = metadata.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard caption.count <= 500, caption.utf8.count <= 8192, !caption.contains("\0"),
              caption.components(separatedBy: .newlines).count <= 8 else { throw ChatFailure.protocolMismatch }
        var command = metadata
        command.clientMessageId = command.clientMessageId.lowercased()
        command.mediaId = id
        command.body = caption.isEmpty ? nil : caption
        command.kind = caption.isEmpty ? "image" : "image_text"
        draft.phase = .sending
        do {
            try await queue(ChatJob(room: room.id, command: command, imageDraftID: draft.id,
                                    preview: draft.thumbnail), room: room, bytes: nil)
            draft.cancel()
            if imageDrafts[room.id] === draft { imageDrafts[room.id] = nil }
        } catch {
            draft.phase = .ready
            if imageDrafts[room.id] === draft, draft.record?.expires ?? .distantPast <= Date() {
                removeImage(in: room.id)
            }
            throw error
        }
    }

    private func queue(_ original: ChatJob, room: ChatRoom, bytes: Data?) async throws {
        var job = original
        job.membershipEpoch = room.team?.membershipEpoch
        job.itineraryRevision = room.team?.itineraryRevision
        job.visibilityRevision = room.visibilityRevision
        if room.type == "destination" {
            if job.command.presenceSnapshot == nil { job.command.presenceSnapshot = ChatPresenceInput(identity: "unknown") }
            if job.command.location == nil { job.command.location = ChatLocationInput(state: "omitted") }
        }
        let epoch = generation
        try await store().enqueue(job, in: room, bytes: bytes)
        guard epoch == generation else { return }
        schedule(job)
        try? await publish(room)
    }

    func retry(_ message: ChatMessage) async throws {
        guard let id = message.clientMessageId, var job = try await store().jobs().first(where: { $0.id == id }),
              job.room == activeRoom?.id, job.phase == "failed", workers[id] == nil else { throw ChatFailure.stale }
        job.attempts = 0
        job.phase = "sending"
        try await store().update(job)
        schedule(job, recovering: true)
        if let room = activeRoom { try await publish(room) }
    }

    func cancel(_ message: ChatMessage) async throws {
        guard let id = message.clientMessageId, message.mine, let room = activeRoom, message.roomId == room.id else {
            throw ChatFailure.permission
        }
        let epoch = generation
        let worker = workers[id]
        worker?.cancel()
        await worker?.value
        guard epoch == generation else { return }
        let database = try store()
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
            if ["published", "pending"].contains(receipt.state) {
                result = try await api.delete("rooms/\(job.room)/messages/\(receipt.messageId)/")
            }
            try await store.settle(result, room: job.room)
        } else {
            if let id = job.command.mediaId {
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
        let epoch = generation
        guard let jobs = try? await store().jobs(), epoch == generation else { return }
        for job in jobs where !["failed", "rejected"].contains(job.phase) && workers.count < 4 {
            schedule(job, recovering: true)
        }
    }

    private func schedule(_ job: ChatJob, recovering: Bool = false) {
        let epoch = generation
        guard workers[job.id] == nil else { return }
        workerRooms[job.id] = job.room
        workers[job.id] = Task { [weak self] in
            guard let self else { return }
            defer {
                if epoch == generation {
                    workers[job.id] = nil
                    workerRooms[job.id] = nil
                    uploadProgress[job.id] = nil
                }
            }
            await deliver(job, recovering: recovering, epoch: epoch)
        }
    }

    private func lookup(_ job: ChatJob) async throws -> ChatReceipt? {
        do { return try await api.get("rooms/\(job.room)/receipts/\(job.id)/") }
        catch DestinationAPIError.http(404, _) { return nil }
    }

    private func deliver(_ initial: ChatJob, recovering: Bool, epoch: UUID) async {
        var job = initial
        var checkReceipt = recovering
        let delays = [2, 5, 10, 30]
        var polls = 0
        while generation == epoch && !Task.isCancelled {
            do {
                let store = try store()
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
                        if job.command.mediaId != nil, !room.capabilities.contains("image") || !room.chatAllowsSend {
                            throw ChatFailure.permission
                        }
                    }
                    if ["image", "image_text"].contains(job.command.kind) {
                        guard let id = job.command.mediaId else { throw ChatFailure.image }
                        if checkReceipt {
                            let media: ChatMedia = try await api.get("media/\(id)/")
                            guard media.state == "uploaded" || (media.state == "allocated" && media.phase == "direct") else { throw ChatFailure.upload }
                            _ = try media.verifiedExpiry(id: id)
                        }
                    }
                    try Task.checkCancellation()
                    guard epoch == generation else { return }
                    receipt = try await api.post("rooms/\(job.room)/messages/", body: job.command, key: job.id)
                }
                guard let receipt, receipt.clientMessageId == job.id, epoch == generation else { throw ChatFailure.protocolMismatch }
                if activeRoom?.id == job.room, let remaining = receipt.remaining {
                    activeRoom?.peer?.remaining = remaining
                    activeRoom?.peer?.canSend = remaining > 0
                }
                if receipt.state != "pending" {
                    if receipt.state == "rejected", job.imageDraftID != nil {
                        job.phase = "rejected"
                        job.acceptedId = nil
                        try await store.update(job)
                    } else {
                        try await store.settle(receipt, room: job.room)
                    }
                    guard epoch == generation else { return }
                    if receipt.state == "rejected" { lastError = receipt.reasonCode ?? ChatFailure.rejected.localizedDescription }
                    if let room = activeRoom, room.id == job.room { try await publish(room) }
                    try? await refreshThreads()
                    return
                }
                job.acceptedId = receipt.messageId
                let upload = receipt.phase == "awaiting_upload"
                job.phase = upload ? "uploading" : "pending"
                try await store.update(job)
                if let room = activeRoom, room.id == job.room { try await publish(room) }
                if upload {
                    try await transfer(job, grant: nil, epoch: epoch)
                    job.phase = "pending"
                    try await store.update(job)
                    if let room = activeRoom, room.id == job.room { try await publish(room) }
                }
                checkReceipt = true
                try await Task.sleep(for: .seconds(delays[min(polls, delays.count - 1)]))
                polls += 1
            } catch {
                guard epoch == generation, !Task.isCancelled, !(error is CancellationError) else { return }
                if job.phase == "cancel_requested" {
                    lastError = error.localizedDescription
                    return
                }
                checkReceipt = true
                job.attempts += 1
                let transient: Bool
                switch error {
                case let DestinationAPIError.http(status, _): transient = status >= 500 || status == 429 || status == 408
                case is URLError, ChatFailure.upload: transient = true
                default: transient = false
                }
                if !transient || job.attempts > delays.count {
                    job.phase = "failed"
                    lastError = error.localizedDescription
                }
                try? await store().update(job)
                if let room = activeRoom, room.id == job.room { try? await publish(room) }
                if job.phase == "failed" { return }
                try? await Task.sleep(for: .seconds(delays[job.attempts - 1]))
            }
        }
    }

    private func transfer(_ job: ChatJob, grant: ChatUpload?, epoch: UUID) async throws {
        guard let media = job.media, let id = job.command.mediaId, let file = try await store().file(job.id)
        else { throw ChatFailure.image }
        let completion = ChatCompleteMediaBody(checksum: media.sha256)
        var authorization = grant
        if authorization == nil {
            // A previous PUT may have succeeded despite a timeout. Confirm it before renewing.
            do {
                let _: ChatMedia = try await api.post("media/\(id)/complete/", body: completion)
                return
            } catch DestinationAPIError.http(409, let reason) where reason == "OBJECT_NOT_UPLOADED" {
                let renewed: ChatMedia = try await api.post("media/\(id)/renew/")
                guard renewed.mediaId == id else { throw ChatFailure.protocolMismatch }
                authorization = renewed.upload
            }
        }
        guard let authorization, epoch == generation else { throw ChatFailure.upload }
        try await ChatMediaTransfer.put(authorization, media: media, file: file) { [weak self] progress in
            Task { @MainActor in
                if let self, self.generation == epoch, self.workers[job.id] != nil { self.uploadProgress[job.id] = progress }
            }
        }
        guard epoch == generation else { throw CancellationError() }
        let _: ChatMedia = try await api.post("media/\(id)/complete/", body: completion)
    }
}
