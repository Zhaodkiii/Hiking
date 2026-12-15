import Foundation

nonisolated struct ChatJob: Codable, Sendable {
    let room: String
    var command: ChatSend
    var media: ChatAllocateMediaBody? = nil
    var imageDraftID: String? = nil
    var preview: Data? = nil
    var phase = "sending"
    var attempts = 0
    var acceptedId: String? = nil
    var membershipEpoch: Int? = nil
    var itineraryRevision: Int? = nil
    var visibilityRevision: Int? = nil

    var id: String { command.clientMessageId }

    func verifyReplay(in current: ChatRoom, at date: Date = Date()) throws {
        guard current.id == room, current.capabilities.contains("send") else { throw ChatFailure.permission }
        if let visibilityRevision, visibilityRevision != current.visibilityRevision { throw ChatFailure.stale }
        guard current.team?.membershipEpoch == membershipEpoch, current.team?.itineraryRevision == itineraryRevision
        else { throw ChatFailure.stale }
        if let snapshot = command.presenceSnapshot, snapshot.identity != "unknown",
           snapshot.boundaryRevision != current.boundaryRevision { throw ChatFailure.stale }
        if let stamp = command.presenceSnapshot?.sampledAt ?? command.pin?.sampledAt {
            let age = date.timeIntervalSince(try ChatWire.date(stamp))
            guard (-10...60).contains(age) else { throw ChatFailure.stale }
        }
    }
}

nonisolated struct ChatTimeline: Sendable {
    let messages: [ChatMessage]
    let pending: [String: String]
    let previews: [String: Data]
    let after: Int64
    let cursor: String?
    let hasLocalHistory: Bool
}

actor ChatStore {
    private let db: ChatDatabase
    private var clockOffset: TimeInterval = 0
    private var portraits: [String: [String: ChatAuthor]] = [:]
    private var now: Int64 { ChatWire.milliseconds(Date().addingTimeInterval(clockOffset)) }

    init(directory: URL?) throws { db = try ChatDatabase(directory: directory) }

    func erase() {
        portraits = [:]
        db.erase()
    }

    func saveImage(_ record: ChatImageRecord, bytes: Data? = nil) throws {
        let expiry = String(ChatWire.milliseconds(record.expires))
        if let bytes {
            try db.rows("INSERT OR REPLACE INTO image_draft VALUES(?,?,?,?,?)",
                        [record.room, record.selection, try db.seal(record), try db.seal(bytes), expiry])
        } else {
            try db.rows("UPDATE image_draft SET info=?,expires_ms=? WHERE room=? AND selection=?",
                        [try db.seal(record), expiry, record.room, record.selection])
        }
    }

    func image(_ room: String) throws -> (ChatImageRecord, Data)? {
        guard let row = try db.rows("SELECT info,bytes FROM image_draft WHERE room=?", [room]).first else { return nil }
        return (try db.unseal(row[0]), try db.unseal(row[1]))
    }

    func removeImage(_ room: String, selection: String) throws {
        try db.rows("DELETE FROM image_draft WHERE room=? AND selection=?", [room, selection])
    }

    func prune() throws -> Set<String> {
        let expired = Set(try db.rows("SELECT room FROM image_draft WHERE expires_ms<=?", [String(now)]).map { $0[0] })
        try db.transaction {
            try db.rows("DELETE FROM image_draft WHERE expires_ms<=?", [String(now)])
            try db.rows("DELETE FROM message WHERE expires_ms<=?", [String(now)])
            try db.rows("DELETE FROM tombstone WHERE purge_after_ms<=?", [String(now)])
        }
        guard let directory = db.directory else { return expired }
        let references = Set(try db.rows("SELECT file_rel FROM transfer").map { $0[0] })
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        for url in files where url.pathExtension == "jpg" && !references.contains(url.lastPathComponent) {
            if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               date.timeIntervalSinceNow < -3600 {
                try? FileManager.default.removeItem(at: url)
            }
        }
        return expired
    }

    func refreshPortraits(_ room: String, authors: [ChatAuthor]) {
        for author in authors {
            portraits[room, default: [:]][author.id] = author.avatarUrl == nil ? nil : author
        }
    }

    private func remember(_ item: ChatMessage) {
        if let author = item.author, author.avatarUrl != nil {
            portraits[item.roomId, default: [:]][author.id] = author
        }
        if item.mine, let id = item.clientMessageId { removeFile(id) }
    }

    func forget(_ room: String) throws {
        portraits[room] = nil
        let files = try db.rows("SELECT client_id FROM outbox WHERE room=?", [room])
        try db.rows("DELETE FROM thread WHERE room=?", [room])
        for file in files { removeFile(file[0]) }
    }

    func draft(_ room: String) throws -> String {
        guard let row = try db.rows("SELECT content FROM draft WHERE room=?", [room]).first else { return "" }
        return try db.unseal(row[0])
    }

    func saveDraft(_ text: String, room: String) throws {
        if text.isEmpty {
            try db.rows("DELETE FROM draft WHERE room=?", [room])
        } else {
            try db.rows("INSERT OR REPLACE INTO draft(room,content,edited_ms) VALUES(?,?,?)", [room, try db.seal(text), String(now)])
        }
    }

    private func check(_ room: ChatRoom) throws {
        let rows = try db.rows("SELECT visibility_rev FROM thread WHERE room=?", [room.id])
        guard rows.first?.first == String(room.visibilityRevision) else { throw ChatFailure.stale }
    }

    /// A history refresh replaces only the published window. Pending rows retain their stable local IDs.
    func history(_ page: ChatHistory, in room: ChatRoom, earlier: Bool = false) throws {
        guard page.visibilityRevision == room.visibilityRevision else { throw ChatFailure.stale }
        clockOffset = try ChatWire.date(page.serverTime).timeIntervalSinceNow
        let watermark = try ChatWire.sequence(page.watermark)
        try db.transaction {
            if earlier {
                try check(room)
            } else {
                try db.rows("""
                    INSERT INTO thread(room,type,title,folder,revision,visibility_rev,permission_checked_ms)
                    VALUES(?,?,?,'main',?,?,?) ON CONFLICT(room) DO UPDATE SET
                    title=excluded.title,revision=excluded.revision,visibility_rev=excluded.visibility_rev,
                    permission_checked_ms=excluded.permission_checked_ms
                    """, [room.id, room.type, room.title, String(room.revision), String(room.visibilityRevision), String(now)])
                try db.rows("DELETE FROM message WHERE room=? AND publish_seq IS NOT NULL", [room.id])
                try db.rows("INSERT OR REPLACE INTO checkpoint VALUES(?,?,?,1,?)",
                            [room.id, String(watermark), String(page.visibilityRevision), String(now)])
            }
            try db.rows("INSERT OR REPLACE INTO history_page VALUES(?,'all',?,?,?)",
                        [room.id, page.nextCursor, String(watermark), String(page.visibilityRevision)])
            for item in page.items { try merge(item, room: room.id) }
        }
        if !earlier { portraits = [:] }
        for item in page.items { remember(item) }
    }

    private func merge(_ value: ChatMessage, room: String) throws {
        guard value.roomId == room else { throw ChatFailure.protocolMismatch }
        let seq = try ChatWire.sequence(value.publishSeq)
        guard seq > 0 else { throw ChatFailure.protocolMismatch }
        let id = value.mine ? value.clientMessageId : nil
        if let id { try db.rows("DELETE FROM outbox WHERE client_id=? AND room=?", [id, room]) }
        if try !db.rows("SELECT 1 FROM tombstone WHERE room=? AND server_id=?", [room, value.id]).isEmpty {
            if let id { try db.rows("DELETE FROM message WHERE room=? AND client_id=?", [room, id]) }
            return
        }
        var item = value
        // Signed avatars are transient. Never persist a reusable media credential.
        item.author?.avatarUrl = nil
        item.author?.avatarExpiresAt = nil
        if let reply = item.replyTo, try !db.rows("SELECT 1 FROM tombstone WHERE room=? AND server_id=?", [room, reply.id]).isEmpty {
            item.replyTo = ChatReply(id: reply.id, available: false)
        }
        try db.rows("""
            INSERT INTO message(local_id,room,client_id,server_id,publish_seq,version,kind,author_id,mine,state,
            submitted_ms,published_ms,expires_ms,reply_to,payload) VALUES(?,?,?,?,?,?,?,?,?,'published',?,?,?,?,?)
            ON CONFLICT(local_id) DO UPDATE SET server_id=excluded.server_id,publish_seq=excluded.publish_seq,
            version=excluded.version,author_id=excluded.author_id,state='published',published_ms=excluded.published_ms,
            expires_ms=excluded.expires_ms,reply_to=excluded.reply_to,payload=excluded.payload
            WHERE message.version<=excluded.version AND message.room=excluded.room
            """, [id ?? item.id, room, id, item.id, String(seq), String(item.version), item.kind, item.author?.id,
                   item.mine ? "1" : "0", String(ChatWire.milliseconds(try ChatWire.date(item.submittedAt))),
                   String(ChatWire.milliseconds(try ChatWire.date(item.publishedAt))),
                   String(ChatWire.milliseconds(try ChatWire.date(item.expiresAt))), item.replyTo?.id, try db.seal(item)])
    }

    private func remove(_ serverId: String, room: String, version: Int) throws {
        try db.rows("INSERT OR REPLACE INTO tombstone VALUES(?,?,?,'removed',?)",
                    [room, serverId, String(version), String(now + 90 * 86400000)])
        try db.rows("DELETE FROM message WHERE room=? AND server_id=?", [room, serverId])
        for row in try db.rows("SELECT local_id,payload FROM message WHERE room=? AND reply_to=?", [room, serverId]) {
            var item: ChatMessage = try db.unseal(row[1])
            item.replyTo = ChatReply(id: serverId, available: false)
            try db.rows("UPDATE message SET payload=? WHERE local_id=?", [try db.seal(item), row[0]])
        }
    }

    func events(_ page: ChatEvents, in room: ChatRoom, after: Int64) throws {
        let next = try ChatWire.sequence(page.scannedThrough)
        guard page.visibilityRevision == room.visibilityRevision, next >= after, next <= (try ChatWire.sequence(page.watermark)),
              !page.hasMore || next > after else { throw ChatFailure.stale }
        try db.transaction {
            try check(room)
            guard try db.rows("SELECT scanned_seq FROM checkpoint WHERE room=?", [room.id]).first?.first == String(after)
            else { throw ChatFailure.stale }
            var previous = after
            for event in page.events {
                let seq = try ChatWire.sequence(event.seq)
                guard previous < seq, seq <= next else { throw ChatFailure.protocolMismatch }
                previous = seq
                switch event.kind {
                case "message.removed":
                    try remove(event.subjectId, room: room.id, version: event.version)
                case "message.location_removed", "message.published", "message.updated":
                    guard let item = event.message, item.id == event.subjectId else { throw ChatFailure.stale }
                    try merge(item, room: room.id)
                default:
                    throw ChatFailure.stale
                }
            }
            try db.rows("UPDATE checkpoint SET scanned_seq=?, verified_ms=? WHERE room=?", [String(next), String(now), room.id])
        }
        for event in page.events {
            if let item = event.message { remember(item) }
        }
    }

    func timeline(_ room: ChatRoom, limit: Int = 100) throws -> ChatTimeline {
        try check(room)
        let rows = try db.rows("""
            SELECT payload,client_id,state FROM message WHERE room=? AND (expires_ms IS NULL OR expires_ms>?)
            ORDER BY publish_seq IS NULL DESC,publish_seq DESC,submitted_ms DESC,rowid DESC LIMIT ?
            """, [room.id, String(now), String(limit + 1)])
        var states = [String: String]()
        let items: [ChatMessage] = try rows.prefix(limit).reversed().map { row in
            if row[2] != "published" { states[row[1]] = row[2] }
            var item: ChatMessage = try db.unseal(row[0])
            if let id = item.author?.id, let author = portraits[room.id]?[id],
               let expiry = author.avatarExpiresAt, let date = try? ChatWire.date(expiry), ChatWire.milliseconds(date) > now {
                item.author?.avatarUrl = author.avatarUrl
                item.author?.avatarExpiresAt = expiry
                item.author?.avatarRevision = author.avatarRevision
            }
            return item
        }
        let after = try db.rows("SELECT scanned_seq FROM checkpoint WHERE room=?", [room.id]).first?.first ?? "0"
        let cursor = try db.rows("SELECT cursor FROM history_page WHERE room=? AND filter_hash='all'", [room.id]).first?.first
        var previews = [String: Data]()
        if !states.isEmpty {
            for row in try db.rows("SELECT client_id,request_blob FROM outbox WHERE room=?", [room.id]) where states[row[0]] != nil {
                let job: ChatJob = try db.unseal(row[1])
                previews[job.id] = job.preview
            }
        }
        return ChatTimeline(messages: items, pending: states, previews: previews, after: try ChatWire.sequence(after), cursor: cursor == "" ? nil : cursor,
                            hasLocalHistory: rows.count > limit)
    }

    func enqueue(_ job: ChatJob, in room: ChatRoom, bytes: Data? = nil) throws {
        try check(room)
        guard room.id == job.room, UUID(uuidString: job.id) != nil else { throw ChatFailure.protocolMismatch }
        let date = Date().addingTimeInterval(clockOffset).ISO8601Format()
        let item = ChatMessage(id: job.id, roomId: room.id, version: 0, publishSeq: "0", mine: true, clientMessageId: job.id,
                               kind: job.command.kind, schemaVersion: 1, body: job.command.body, pin: job.command.pin,
                               sticker: job.command.sticker, submittedAt: date, publishedAt: date, expiresAt: Date.distantFuture.ISO8601Format())
        if let bytes {
            guard let url = file(job.id) else { throw ChatFailure.storage }
            try bytes.write(to: url, options: [.withoutOverwriting, .completeFileProtection])
        }
        do {
            try db.transaction {
                try db.rows("""
                    INSERT INTO message(local_id,room,client_id,kind,mine,state,submitted_ms,payload)
                    VALUES(?,?,?,?,1,'sending',?,?)
                    """, [job.id, room.id, job.id, item.kind, String(now), try db.seal(item)])
                try db.rows("""
                    INSERT INTO outbox(client_id,local_id,room,request_blob,request_digest,phase,generation,created_ms)
                    VALUES(?,?,?,?,?,?,1,?)
                    """, [job.id, job.id, room.id, try db.seal(job), try digest(job), job.phase, String(now)])
                if let selection = job.imageDraftID {
                    guard let info = try db.rows("SELECT info FROM image_draft WHERE room=? AND selection=? AND expires_ms>?",
                                                 [room.id, selection, String(now)]).first else { throw ChatFailure.stale }
                    let record: ChatImageRecord = try db.unseal(info[0])
                    guard record.mediaID != nil, record.mediaID == job.command.mediaId else { throw ChatFailure.stale }
                    try removeImage(room.id, selection: selection)
                    try saveDraft("", room: room.id)
                }
                if let media = job.media {
                    try db.rows("INSERT INTO transfer(client_media_id,client_id,file_rel,sha256,byte_count,state) VALUES(?,?,?,?,?,'queued')",
                                [media.clientMediaId, job.id, job.id + ".jpg", media.sha256, String(media.bytes)])
                }
            }
        } catch {
            if bytes != nil { removeFile(job.id) }
            throw error
        }
    }

    private func digest(_ job: ChatJob) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return ChatDatabase.fingerprint(try encoder.encode(job.command))
    }

    func file(_ id: String) -> URL? {
        guard UUID(uuidString: id) != nil else { return nil }
        return db.directory?.appending(path: id + ".jpg")
    }

    private func removeFile(_ id: String) {
        if let url = file(id) { try? FileManager.default.removeItem(at: url) }
    }

    func jobs() throws -> [ChatJob] {
        try db.rows("SELECT request_blob,request_digest FROM outbox ORDER BY created_ms").map {
            let job: ChatJob = try db.unseal($0[0])
            guard try digest(job) == $0[1] else { throw ChatFailure.storage }
            return job
        }
    }

    func update(_ job: ChatJob) throws {
        guard try !db.rows("SELECT 1 FROM outbox WHERE client_id=?", [job.id]).isEmpty else { throw CancellationError() }
        try db.transaction {
            try db.rows("UPDATE outbox SET phase=?,request_blob=?,request_digest=?,retry_count=? WHERE client_id=?",
                        [job.phase, try db.seal(job), try digest(job), String(job.attempts), job.id])
            try db.rows("UPDATE message SET state=?,server_id=? WHERE local_id=?", [job.phase, job.acceptedId, job.id])
            try db.rows("UPDATE transfer SET state=?,media_id=? WHERE client_id=?", [job.phase, job.command.mediaId, job.id])
        }
    }

    func discard(_ job: ChatJob) throws {
        try db.rows("DELETE FROM message WHERE room=? AND client_id=? AND publish_seq IS NULL", [job.room, job.id])
        removeFile(job.id)
    }

    func settle(_ receipt: ChatReceipt, room: String) throws {
        try db.transaction {
            if receipt.state == "published" {
                guard let item = receipt.message, item.mine, item.id == receipt.messageId, item.clientMessageId == receipt.clientMessageId
                else { throw ChatFailure.protocolMismatch }
                try merge(item, room: room)
            } else {
                try remove(receipt.messageId, room: room, version: receipt.version)
                try db.rows("DELETE FROM message WHERE room=? AND client_id=?", [room, receipt.clientMessageId])
            }
        }
        removeFile(receipt.clientMessageId)
    }

    func markRead(_ seq: Int64, room: String) throws {
        try db.rows("""
            INSERT INTO pending_read VALUES(?,?,?,0) ON CONFLICT(room) DO UPDATE SET
            target_seq=excluded.target_seq,request_id=excluded.request_id WHERE target_seq<excluded.target_seq
            """, [room, String(seq), UUID().uuidString])
    }

    func reads() throws -> [(String, String)] {
        try db.rows("SELECT room,target_seq FROM pending_read").map { ($0[0], $0[1]) }
    }

    func acknowledge(_ thread: ChatThread, requested: String) throws {
        // A withdrawn message may leave lastReadSeq below our submitted target.
        try db.rows("DELETE FROM pending_read WHERE room=? AND target_seq<=?", [thread.id, String(try ChatWire.sequence(requested))])
    }
}
