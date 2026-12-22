import Foundation

extension ChatRuntime {
    func send(_ body: ChatSend) async throws {
        guard let room = activeRoom, room.capabilities.contains("send") else { throw ChatFailure.permission }
        guard body.mediaId == nil, !["image", "image_text"].contains(body.kind),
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
        do {
            try await queue(ChatJob(room: room.id, command: command, media: media, imageDraftID: draft.id,
                                    preview: draft.thumbnail), room: room, bytes: bytes, epoch: generation)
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

    private func queue(_ original: ChatJob, room: ChatRoom, bytes: Data?, epoch: UUID,
                       consumeDraft: Bool = false) async throws {
        var job = original
        job.membershipEpoch = room.team?.membershipEpoch
        job.itineraryRevision = room.team?.itineraryRevision
        job.visibilityRevision = room.visibilityRevision
        if room.type == "destination" {
            if job.command.presenceSnapshot == nil { job.command.presenceSnapshot = ChatPresenceInput(identity: "unknown") }
            if job.command.location == nil { job.command.location = ChatLocationInput(state: "omitted") }
        }
        try await store().enqueue(job, in: room, bytes: bytes, consumeDraft: consumeDraft)
        guard epoch == generation else { return }
        try? await publish(room)
        if epoch == generation, !imageOffline { schedule(job) }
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

    // Serialize text within a room only. Uploads and unrelated rooms remain parallel.
    private func drainJobs() {
        guard !imageOffline else { waitingJobs.removeAll(); return }
        while workers.count < 4, let index = waitingJobs.firstIndex(where: {
            $0.job.command.kind != "text" || !sendingTextRooms.contains($0.job.room)
        }) {
            let next = waitingJobs.remove(at: index)
            startWorker(next.job, recovering: next.recovering)
        }
    }

    private func startWorker(_ job: ChatJob, recovering: Bool) {
        let epoch = generation
        let text = job.command.kind == "text"
        if text { sendingTextRooms.insert(job.room) }
        workerRooms[job.id] = job.room
        workers[job.id] = Task { [weak self] in
            guard let self else { return }
            defer {
                if epoch == generation {
                    workers[job.id] = nil
                    workerRooms[job.id] = nil
                    uploadProgress[job.id] = nil
                    if text { sendingTextRooms.remove(job.room) }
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
        var polls = 0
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
                        if !room.chatAllowsSend || (job.media != nil && !room.capabilities.contains("image")) {
                            throw ChatFailure.permission
                        }
                    }
                    if ["image", "image_text"].contains(job.command.kind) {
                        guard let media = job.media else { throw ChatFailure.image }
                        var grant: ChatUpload?
                        var direct = false
                        var alreadyUploaded = false
                        if job.command.mediaId == nil {
                            let allocated: ChatMedia = try await api.post("rooms/\(job.room)/media/", body: media)
                            guard epoch == generation else { throw CancellationError() }
                            _ = try allocated.verifiedExpiry(id: allocated.mediaId)
                            job.command.mediaId = allocated.mediaId
                            grant = allocated.upload
                            direct = allocated.phase == "direct"
                            alreadyUploaded = allocated.state == "uploaded"
                            job.phase = "uploading"
                            try await store.update(job)
                        }
                        if !alreadyUploaded {
                            try await transfer(job, grant: grant, epoch: epoch, direct: direct)
                        }
                        job.phase = "sending"
                        try await store.update(job)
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
                    // Release the sending lane immediately. One inbox update suffices for a burst.
                    if !waitingJobs.contains(where: { $0.job.room == job.room }) {
                        Task { [weak self] in
                            guard let self, self.generation == epoch else { return }
                            try? await self.refreshThreads()
                        }
                    }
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
                if imageOffline { return }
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
                try? await Task.sleep(for: .seconds(Double(delays[job.attempts - 1]) * Double.random(in: 0.85...1.15)))
            }
        }
    }

    private func transfer(_ job: ChatJob, grant: ChatUpload?, epoch: UUID, direct: Bool = false) async throws {
        guard let media = job.media, let id = job.command.mediaId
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
        let bytes = try await store().transferBytes(job.id)
        try Task.checkCancellation()
        try await uploadImage(authorization, media, bytes) { [weak self] progress in
            Task { @MainActor in
                if let self, self.generation == epoch, self.workers[job.id] != nil { self.uploadProgress[job.id] = progress }
            }
        }
        guard epoch == generation else { throw CancellationError() }
        if direct { return }
        let _: ChatMedia = try await api.post("media/\(id)/complete/", body: completion)
    }
}
