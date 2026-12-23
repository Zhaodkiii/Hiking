import Foundation

nonisolated struct ChatJob: Codable, Sendable {
    let room: String
    var command: ChatSend
    var parts: [ChatAllocateMediaBody] = []
    var imageDraftID: String? = nil
    var preview: Data? = nil
    var phase = "sending"
    var attempts = 0
    var acceptedId: String? = nil
    var membershipEpoch: Int? = nil
    var itineraryRevision: Int? = nil
    var visibilityRevision: Int? = nil

    var id: String { command.clientMessageId }

    func localMessage(in room: ChatRoom, date: String) -> ChatMessage {
        var item = ChatMessage(id: id, roomId: room.id, version: 0, publishSeq: "0", mine: true, clientMessageId: id,
                               kind: command.kind, schemaVersion: 1, body: command.body, pin: command.pin,
                               sticker: command.sticker, submittedAt: date, publishedAt: date, expiresAt: Date.distantFuture.ISO8601Format())
        item.presentation = command.presentation
        item.resource = command.resource
        if !parts.isEmpty {
            item.attachments = parts.enumerated().map { index, part in
                ChatAttachment(id: part.clientMediaId, source: part.source, width: part.width ?? 1,
                               height: part.height ?? 1, ordinal: index, quality: part.quality)
            }
        }
        if room.type == "destination" { item.identity = command.presenceSnapshot?.identity }
        if let place = room.places?.first(where: { $0.id == command.topicPlaceId }) {
            item.topic = ChatTopic(id: place.id, name: place.name)
        }
        return item
    }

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
    let senderHandoffs: Set<String>
    let after: Int64
    let cursor: String?
    let hasLocalHistory: Bool
    let clockOffset: TimeInterval
}

actor ChatStore {
    private let db: ChatDatabase
    private var clockOffset: TimeInterval = 0
    private var decoded: [String: (Int, ChatMessage)] = [:]
    private var decodedThreads: [String: ChatThread] = [:]
    private var pins: [String: ChatPin] = [:]
    private var portraits: [String: [String: ChatAuthor]] = [:]
    private var now: Int64 { ChatWire.milliseconds(Date().addingTimeInterval(clockOffset)) }

    init(directory: URL?) throws {
        db = try ChatDatabase(directory: directory)
        if let raw = try db.rows("SELECT clock_delta FROM account_sync").first?.first, let delta = Double(raw) {
            clockOffset = delta / 1000
        }
    }

    func purgeMemory() {
        portraits.removeAll()
        decoded.removeAll()
        decodedThreads.removeAll()
        pins.removeAll()
    }

    func erase() {
        purgeMemory()
        db.erase()
    }

    func saveAlbum(_ data: Data?, room: String) throws {
        if let data {
            guard data.count <= 24 * 1024 * 1024, try self.room(room) != nil else { throw ChatFailure.storage }
            try db.rows("INSERT OR REPLACE INTO attachment_draft VALUES(?,?,?)",
                        [room, try db.seal(data), now + 900_000])
        } else {
            try db.rows("DELETE FROM attachment_draft WHERE room=?", [room])
        }
    }

    func restoreAlbum(_ room: String) throws -> Data? {
        guard let current = try self.room(room), current.capabilities.contains("image"),
              let value = try db.rows("SELECT info FROM attachment_draft WHERE room=? AND expires_ms>?", [room,now]).first?.first
        else { return nil }
        return try db.unseal(value)
    }

    func saveImage(_ record: ChatImageRecord, bytes: Data? = nil) throws {
        let expiry = String(ChatWire.milliseconds(record.expires))
        if let bytes {
            let path = try db.stage(bytes, outbound: true)
            try db.transaction {
                _ = try db.rows("INSERT OR REPLACE INTO image_draft VALUES(?,?,?,?,?,?)",
                            [record.room, record.selection, try db.seal(record), path, bytes.count, expiry])
            }
        } else {
            try db.rows("UPDATE image_draft SET info=?,expires_ms=? WHERE room=? AND selection=?",
                        [try db.seal(record), expiry, record.room, record.selection])
        }
    }

    func image(_ room: String) throws -> (ChatImageRecord, Data)? {
        guard let row = try db.rows("SELECT info,path FROM image_draft WHERE room=? AND expires_ms>?", [room,now]).first else { return nil }
        return (try db.unseal(row[0]), try db.readFile(row[1]))
    }

    func removeImage(_ room: String, selection: String) throws {
        try db.rows("DELETE FROM image_draft WHERE room=? AND selection=?", [room, selection])
        try db.reclaim()
    }

    func prune() throws -> Set<String> {
        let expired = Set(try db.rows("SELECT room FROM image_draft WHERE expires_ms<=?", [String(now)]).map { $0[0] })
        try db.transaction {
            try db.rows("DELETE FROM media_cache WHERE expires_ms<=?", [now])
            try db.rows("DELETE FROM attachment_draft WHERE expires_ms<=?", [now])
            try db.rows("DELETE FROM scheduled_job WHERE valid_ms<=?", [now])
            try db.rows("DELETE FROM card_state WHERE valid_ms<=?", [now])
            try db.rows("DELETE FROM image_draft WHERE expires_ms<=?", [String(now)])
            try db.rows("DELETE FROM message WHERE expires_ms<=?", [String(now)])
            try db.rows("DELETE FROM tombstone WHERE purge_after_ms<=?", [String(now)])
        }
        return expired
    }

    func refreshPortraits(_ room: String, authors: [ChatAuthor]) {
        for author in authors {
            portraits[room, default: [:]][author.id] = author.avatarUrl == nil ? nil : author
        }
    }

    private func remember(_ item: ChatMessage) {
        pins[item.id] = item.pin
        if let author = item.author, author.avatarUrl != nil {
            portraits[item.roomId, default: [:]][author.id] = author
        }
    }

    func forget(_ room: String) throws {
        portraits[room] = nil
        decodedThreads[room] = nil
        decoded = decoded.filter { $0.value.1.roomId != room }
        pins.removeAll()
        try db.rows("DELETE FROM thread WHERE room=?", [room])
        try db.reclaim()
    }

    func draft(_ room: String) throws -> String {
        guard let row = try db.rows("SELECT content FROM draft WHERE room=?", [room]).first else { return "" }
        return try db.unseal(row[0])
    }

    func saveDraft(_ text: String, room: String) throws {
        if text.isEmpty {
            try db.rows("DELETE FROM draft WHERE room=?", [room])
        } else {
            try db.rows("INSERT INTO draft(room,content,edited_ms) VALUES(?,?,?) ON CONFLICT(room) DO UPDATE SET content=excluded.content,edited_ms=excluded.edited_ms,edit_version=edit_version+1", [room, try db.seal(text), String(now)])
        }
    }

    private func check(_ room: ChatRoom) throws {
        let rows = try db.rows("SELECT visibility_rev FROM thread WHERE room=?", [room.id])
        guard rows.first?.first == String(room.visibilityRevision) else { throw ChatFailure.stale }
    }

    func room(_ id: String) throws -> ChatRoom? {
        guard let row = try db.rows("""
            SELECT info FROM room_access AS a JOIN checkpoint AS c USING(room)
            JOIN thread AS t USING(room) WHERE room=? AND read_until>? AND c.visibility_rev=t.visibility_rev
            AND t.permission_checked_ms<=?
            """, [id, now, now + 60000]).first else { return nil }
        return try db.unseal(row[0])
    }

    /// Renew authority separately from the timeline. A matching scope keeps its cursor after expiry.
    func renew(_ room: ChatRoom) throws -> Bool {
        guard let row = try db.rows("""
            SELECT c.scanned_seq,c.visibility_rev,coalesce(a.membership_epoch,0)
            FROM checkpoint c LEFT JOIN room_access a USING(room) WHERE room=?
            """, [room.id]).first else { return false }
        guard let seq = Int64(row[0]), row[1] == String(room.visibilityRevision),
              row[2] == String(room.team?.membershipEpoch ?? 0),
              seq >= (Int64(room.minAfter ?? "0") ?? 0),
              seq <= (Int64(room.eventWatermark ?? "") ?? Int64.max) else {
            try resetCoverage(room.id)
            return false
        }
        clockOffset = try ChatWire.date(room.serverTime).timeIntervalSinceNow
        try db.transaction {
            try db.rows("UPDATE thread SET permission_checked_ms=? WHERE room=?", [now,room.id])
            try db.rows("UPDATE account_sync SET clock_delta=?", [Int64(clockOffset * 1000)])
            try updateAccess(room)
        }
        return true
    }

    func updateAccess(_ room: ChatRoom) throws {
        try check(room)
        var copy = room
        copy.pinnedCards = nil  // Never persist precise meeting points or a stale action grant.
        copy.peer?.author.avatarUrl = nil
        copy.peer?.author.avatarExpiresAt = nil
        copy.team?.members = room.team?.members.map { member in
            var value = member
            value.avatarUrl = nil
            value.avatarExpiresAt = nil
            return value
        } ?? []
        let expiry = try room.readValidUntil.map { ChatWire.milliseconds(try ChatWire.date($0)) }
            ?? (now + (room.type == "destination" ? 86400000 : 7200000))
        let write = room.teamEnded == true ? 0 : try room.writeValidUntil.map { ChatWire.milliseconds(try ChatWire.date($0)) } ?? (now + 300000)
        try db.rows("INSERT OR REPLACE INTO room_access VALUES(?,?,?,?,?)",
                    [room.id, try db.seal(copy), expiry, write, room.team?.membershipEpoch])
    }

    func resetCoverage(_ id: String) throws {
        try db.transaction {
            for table in ["history_span", "history_page", "checkpoint", "room_access", "reading_anchor"] {
                try db.rows("DELETE FROM \(table) WHERE room=?", [id])
            }
            // Only revoke the invalid generation. Local pending sends still require receipt reconciliation.
            try db.rows("DELETE FROM message WHERE room=? AND publish_seq IS NOT NULL", [id])
        }
        decoded = decoded.filter { $0.value.1.roomId != id }
        portraits[id] = nil
        pins.removeAll()
    }

    func history(_ page: ChatHistory, in room: ChatRoom, earlier: Bool = false) throws {
        guard page.visibilityRevision == room.visibilityRevision else { throw ChatFailure.stale }
        clockOffset = try ChatWire.date(page.serverTime).timeIntervalSinceNow
        let watermark = try ChatWire.sequence(page.watermark)
        if !earlier, let row = try db.rows("""
            SELECT visibility_rev,coalesce(membership_epoch,0) FROM thread LEFT JOIN room_access USING(room)
            WHERE room=?
            """, [room.id]).first, row[0] != String(room.visibilityRevision) || row[1] != String(room.team?.membershipEpoch ?? 0) {
            try resetCoverage(room.id)
        }
        try db.transaction {
            if earlier {
                try check(room)
            } else {
                try db.rows("""
                    INSERT INTO thread(room,type,folder,revision,visibility_rev,permission_checked_ms)
                    VALUES(?,?,'main',?,?,?) ON CONFLICT(room) DO UPDATE SET
                    visibility_rev=excluded.visibility_rev,permission_checked_ms=excluded.permission_checked_ms
                    """, [room.id, room.type, room.revision, room.visibilityRevision, now])
                try db.rows("""
                    INSERT INTO checkpoint VALUES(?,?,?,1,?) ON CONFLICT(room) DO NOTHING
                    """, [room.id, watermark, page.visibilityRevision, now])
                try db.rows("UPDATE account_sync SET clock_delta=?", [Int64(clockOffset * 1000)])
                try updateAccess(room)
            }
            if let proof = page.coverage {
                let lo = try ChatWire.sequence(proof.lo)
                let hi = try ChatWire.sequence(proof.hi)
                guard lo <= hi, hi <= watermark else { throw ChatFailure.protocolMismatch }
                if let row = try db.rows("SELECT lo,hi,generation_hint FROM history_span WHERE room=?", [room.id]).first {
                    guard let oldLo = Int64(row[0]), let oldHi = Int64(row[1]), row[2] == proof.generationHint,
                          lo - 1 <= oldHi, hi >= oldLo - 1 else { throw ChatFailure.stale }
                }
                try db.rows("""
                    INSERT INTO history_span VALUES(?,?,?,?,?) ON CONFLICT(room) DO UPDATE SET
                    lo=min(lo,excluded.lo), hi=max(hi,excluded.hi),reached_start=max(reached_start,excluded.reached_start)
                    """, [room.id,lo,hi,proof.reachedStart ? 1 : 0,proof.generationHint])
            }
            if try earlier || db.rows("SELECT 1 FROM history_page WHERE room=?", [room.id]).isEmpty {
                try db.rows("INSERT OR REPLACE INTO history_page VALUES(?,'all',?,?,?)",
                            [room.id, page.nextCursor, watermark, page.visibilityRevision])
            }
            for item in page.items { try merge(item, room: room.id) }
        }
        for item in page.items { remember(item) }
    }

    func before(_ room: String) throws -> String? {
        try db.rows("SELECT lo FROM history_span WHERE room=? AND reached_start=0", [room]).first?.first
    }

    private func merge(_ value: ChatMessage, room: String) throws {
        guard value.roomId == room else { throw ChatFailure.protocolMismatch }
        if try !db.rows("SELECT 1 FROM hidden_ref WHERE room=? AND server_id=?", [room, value.id]).isEmpty { return }
        let seq = try ChatWire.sequence(value.publishSeq)
        guard seq > 0 else { throw ChatFailure.protocolMismatch }
        let id = value.mine ? value.clientMessageId : nil
        if try !db.rows("SELECT 1 FROM tombstone WHERE room=? AND server_id=?", [room, value.id]).isEmpty {
            if let id { try db.rows("DELETE FROM message WHERE room=? AND client_id=?", [room, id]) }
            return
        }
        if let old = try db.rows("SELECT version FROM message WHERE room=? AND server_id=? AND publish_seq IS NOT NULL", [room,value.id]).first,
           let version = Int(old[0]), version >= value.version {
            if version == value.version, value.mine, value.clientMessageId != nil,
               value.attachments != nil || ["image","image_text","album"].contains(value.kind) {
                try reconcileSenderCopies(value, promote: false)
            }
            return
        }
        decoded[value.id] = nil
        var item = value
        item.pin = nil
        item.card?.payload?.pin = nil
        item.card?.myState = nil
        item.card?.allowedActions = nil
        if let card = item.card {
            try db.rows("DELETE FROM card_state WHERE card_id=? AND room=? AND (version<? OR (version=? AND progress<?) OR (version=? AND ?<>'active'))",
                [card.id,room,card.version,card.version,card.progressRevision ?? 0,card.version,card.state])
        }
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
            WHERE (message.version<excluded.version OR message.publish_seq IS NULL) AND message.room=excluded.room
            """, [id ?? item.id, room, id, item.id, String(seq), String(item.version), item.kind, item.author?.id,
                   item.mine ? "1" : "0", String(ChatWire.milliseconds(try ChatWire.date(item.submittedAt))),
                   String(ChatWire.milliseconds(try ChatWire.date(item.publishedAt))),
                   String(ChatWire.milliseconds(try ChatWire.date(item.expiresAt))), item.replyTo?.id, try db.seal(item)])
        // Move ownership inside this same transaction. The deletion trigger queues the transfer
        // for GC, which preserves it only while media_cache still references its encrypted path.
        if let id {
            if value.attachments != nil { try reconcileSenderCopies(value, promote: true) }
            else if ["image","image_text","album"].contains(value.kind) {
                try db.rows("DELETE FROM media_cache WHERE server_id=? AND variant='sender'", [item.id])
            }
            try db.rows("DELETE FROM outbox WHERE client_id=? AND room=?", [id, room])
        }
    }

    private func reconcileSenderCopies(_ message: ChatMessage, promote: Bool) throws {
        guard let clientID = message.clientMessageId, message.mine else { return }
        let room = message.roomId
        let existing = try db.rows("""
          SELECT media_id,version FROM media_cache WHERE room=? AND server_id=? AND variant='sender'
          """, [room, message.id])
        var retained = Set<String>()
        for (index, image) in (message.attachments ?? []).enumerated() {
            guard HikingCacheConfiguration.uploadReuseEnabled,
                  let proof = image.senderPreview, image.visibility == "visible",
                  let version = image.version, image.ordinal == index,
                  let deadline = try? ChatWire.date(proof.readValidUntil),
                  let end = try? ChatWire.date(message.expiresAt),
                  proof.byteCount > 0 else { continue }
            let expiry = min(ChatWire.milliseconds(min(deadline, end)), now + 300_000)
            guard expiry > now else { continue }
            if existing.contains(where: { $0[0] == image.id && $0[1] == String(version) }) {
                // A replay can renew the lease only for the same immutable upload.
                guard let row = try db.rows("SELECT payload FROM message WHERE server_id=? AND room=?", [message.id,room]).first,
                      let previous: ChatMessage = try? db.unseal(row[0]),
                      let old = previous.attachments?.first(where: { $0.id == image.id })?.senderPreview,
                      old.clientMediaId == proof.clientMediaId, old.sha256 == proof.sha256,
                      old.byteCount == proof.byteCount else { continue }
                try db.rows("UPDATE media_cache SET expires_ms=? WHERE media_id=? AND variant='sender' AND server_id=?",
                            [expiry, image.id, message.id])
                retained.insert(image.id)
            } else if promote {
                try db.rows("""
                    INSERT OR IGNORE INTO media_cache
                    SELECT t.media_id,'sender',o.room,?, ?,t.path,t.byte_count,?,?
                    FROM transfer t JOIN outbox o USING(client_id)
                    JOIN room_access a ON a.room=o.room
                    WHERE o.client_id=? AND o.room=? AND t.ordinal=? AND t.state='ready'
                      AND t.client_media_id=? AND t.media_id=? AND t.sha256=? AND t.byte_count=? AND a.read_until>?
                    """, [message.id,version,now,expiry,clientID,room,index,proof.clientMediaId,image.id,
                          proof.sha256,proof.byteCount,now])
            }
        }
        for row in existing where !retained.contains(row[0]) {
            try db.rows("DELETE FROM media_cache WHERE media_id=? AND server_id=? AND variant='sender'",[row[0],message.id])
        }
        if promote { try trimMediaCache() }
    }

    /// Return only a resized, metadata-free rendition. The original never reaches the preview exporter.
    func senderRendition(id: String, room: ChatRoom, variant: String) async throws -> Data? {
        guard HikingCacheConfiguration.uploadReuseEnabled, room.capabilities.contains("read") else { return nil }
        try check(room)
        guard let row = try db.rows("""
            SELECT m.payload FROM message m JOIN media_cache c ON c.server_id=m.server_id AND m.room=c.room
            JOIN room_access a ON a.room=m.room
            WHERE c.room=? AND c.media_id=? AND c.variant='sender' AND c.expires_ms>?
              AND a.read_until>? AND coalesce(a.membership_epoch,0)=?
            """, [room.id,id,now,now,room.team?.membershipEpoch ?? 0]).first,
              let message: ChatMessage = try? db.unseal(row[0]),
              let image = message.attachments?.first(where: { $0.id == id }),
              message.mine, image.visibility == "visible",
              let proof = image.senderPreview, let version = image.version,
              image.availableVariants?.contains(variant) == true, ["thumb","display","high"].contains(variant),
              message.attachments?.contains(image) == true else { return nil }
        func path() throws -> String? {
            try db.rows("""
                SELECT c.path FROM media_cache c JOIN room_access a USING(room)
                JOIN message m ON m.server_id=c.server_id AND m.room=c.room
                WHERE c.room=? AND c.media_id=? AND c.variant='sender' AND c.server_id=?
                  AND c.version=? AND m.version=? AND m.mine=1 AND m.state='published'
                  AND c.expires_ms>? AND m.expires_ms>? AND a.read_until>?
                """, [room.id,image.id,message.id,version,message.version,now,now,now]).first?.first
        }
        guard let file = try path() else { return nil }
        guard let data = try? db.readFile(file),
              HikingUploadReuse.matches(data, sha256:proof.sha256, byteCount:proof.byteCount) else {
            try db.rows("DELETE FROM media_cache WHERE path=?", [file])
            try db.reclaim()
            return nil
        }
        // The uploaded high-quality JPEG already has orientation baked in and metadata removed.
        // Keep the exact bytes once the sender lease, attachment version and digest match.
        let projected: Data
        if variant == "high" {
            projected = data
        } else {
            projected = try await ChatMediaTransfer.jpeg(data, edge: variant == "thumb" ? 320 : 2048)
        }
        try Task.checkCancellation()
        try check(room)
        guard try path() == file else { throw ChatFailure.stale }
        try db.rows("UPDATE media_cache SET used_ms=? WHERE path=?", [now,file])
        return projected
    }

    func rememberCard(_ item: ChatTeamCard, in room: ChatRoom) throws {
        guard let current = try self.room(room.id), current.visibilityRevision == room.visibilityRevision,
              current.team?.membershipEpoch == room.team?.membershipEpoch else { return }
        let progress = item.progressRevision ?? 0
        try db.transaction {
            if item.state != "active" {
                try db.rows("DELETE FROM card_state WHERE card_id=? AND room=? AND version<=?", [item.id,room.id,item.version])
                return
            }
            var summary = item
            summary.myState = nil
            summary.allowedActions = nil
            summary.payload?.pin = nil
            if let old = try db.rows("SELECT version,progress FROM card_state WHERE card_id=?", [item.id]).first,
               let version = Int(old[0]), let prior = Int(old[1]),
               version > item.version || (version == item.version && prior > progress) { return }
            try db.rows("""
              INSERT INTO card_state VALUES(?,?,?,?,?,?,?,?)
              ON CONFLICT(card_id) DO UPDATE SET version=excluded.version,progress=excluded.progress,
              visibility_rev=excluded.visibility_rev,membership_epoch=excluded.membership_epoch,
              valid_ms=excluded.valid_ms,summary=excluded.summary WHERE card_state.room=excluded.room
              """, [item.id,room.id,item.version,progress,room.visibilityRevision,room.team?.membershipEpoch ?? 0,now+60000,try db.seal(summary)])
            try db.rows("DELETE FROM card_personal WHERE card_id=? AND version<>?", [item.id,item.version])
            if let personal = item.myState {
                try db.rows("""
                  INSERT INTO card_personal VALUES(?,?,?,?) ON CONFLICT(card_id) DO UPDATE SET
                  revision=excluded.revision,payload=excluded.payload WHERE excluded.revision>=card_personal.revision
                  """, [item.id,item.version,personal.personalRevision ?? 0,try db.seal(personal)])
            } else {
                try db.rows("DELETE FROM card_personal WHERE card_id=?", [item.id])
            }
        }
    }

    func cachedCard(_ item: ChatTeamCard, in room: ChatRoom) throws -> ChatTeamCard? {
        guard item.state == "active", let current = try self.room(room.id), current.visibilityRevision == room.visibilityRevision,
              current.team?.membershipEpoch == room.team?.membershipEpoch,
              let row = try db.rows("""
              SELECT s.summary,coalesce(p.payload,'') FROM card_state s LEFT JOIN card_personal p USING(card_id,version)
              WHERE s.card_id=? AND s.room=? AND s.version=? AND s.progress>=? AND s.valid_ms>?
                AND s.visibility_rev=? AND s.membership_epoch=?
              """, [item.id,room.id,item.version,item.progressRevision ?? 0,now,room.visibilityRevision,room.team?.membershipEpoch ?? 0]).first
        else { return nil }
        var card: ChatTeamCard = try db.unseal(row[0])
        if !row[1].isEmpty { card.myState = try db.unseal(row[1]) as ChatTeamCard.Personal }
        return card
    }

    func privateCursor() throws -> String? {
        guard let blob = try db.rows("SELECT cursor FROM personal_checkpoint").first?.first else { return nil }
        return try db.unseal(blob)
    }

    func applyPrivate(_ delta: ChatPrivateChanges, after cursor: String?) throws {
        try db.transaction {
            guard try privateCursor() == cursor else { throw ChatFailure.stale }
            for change in delta.changes {
                guard let room = change.roomId else { throw ChatFailure.protocolMismatch }
                switch change.kind {
                case "hidden": try hide(change.entityId, room: room)
                case "saved":
                    if change.op == "remove" {
                        try db.rows("DELETE FROM saved_ref WHERE saved_id=?", [change.entityId])
                    } else {
                        try db.rows("INSERT OR IGNORE INTO saved_ref(saved_id,room) VALUES(?,?)", [change.entityId,room])
                    }
                case "schedule":
                    try db.rows("DELETE FROM scheduled_job WHERE schedule_id=?", [change.entityId])
                default: throw ChatFailure.protocolMismatch
                }
            }
            try db.rows("INSERT OR REPLACE INTO personal_checkpoint VALUES(1,?)", [try db.seal(delta.cursor)])
        }
    }

    func resetPrivate(after cursor: String) throws {
        try db.transaction {
            guard try privateCursor() == cursor else { throw ChatFailure.stale }
            // Never unhide a message while rebuilding a private cursor.
            try db.rows("DELETE FROM personal_checkpoint")
            try db.rows("DELETE FROM scheduled_job")
            try db.rows("DELETE FROM saved_ref")
        }
    }

    // Saved content is always authorized on read. Only index the source reference.
    func indexSaved(_ items: [ChatSaved], after cursor: String?) throws {
        try db.transaction {
            guard try privateCursor() == cursor else { throw ChatFailure.stale }
            for row in items {
                guard let room = row.roomId, row.message == nil || row.message?.roomId == room else {
                    throw ChatFailure.protocolMismatch
                }
                try db.rows("INSERT OR REPLACE INTO saved_ref VALUES(?,?,?)", [row.id,room,row.message?.id])
            }
        }
    }

    func storeSchedules(_ items: [ChatScheduled], in room: ChatRoom, after cursor: String?, replace: Bool) throws {
        try db.transaction {
            guard try privateCursor() == cursor else { throw ChatFailure.stale }
            guard let current = try self.room(room.id), current.visibilityRevision == room.visibilityRevision,
                  current.team?.membershipEpoch == room.team?.membershipEpoch else { return }
            if replace { try db.rows("DELETE FROM scheduled_job WHERE room=?", [room.id]) }
            for item in items {
                guard item.roomId == room.id else { throw ChatFailure.protocolMismatch }
                try db.rows("""
                 INSERT INTO scheduled_job VALUES(?,?,?,?,?,?,?,?)
                 ON CONFLICT(schedule_id) DO UPDATE SET version=excluded.version,send_at=excluded.send_at,
                 payload=excluded.payload,valid_ms=excluded.valid_ms,visibility_rev=excluded.visibility_rev,
                 membership_epoch=excluded.membership_epoch
                 WHERE excluded.version>=scheduled_job.version AND scheduled_job.room=excluded.room
                 """, [item.id,room.id,item.version,item.sendAt,try db.seal(item),now+60000,room.visibilityRevision,room.team?.membershipEpoch ?? 0])
            }
        }
    }

    func cachedSchedules(in room: ChatRoom) throws -> [ChatScheduled] {
        guard let current = try self.room(room.id), current.visibilityRevision == room.visibilityRevision,
              current.team?.membershipEpoch == room.team?.membershipEpoch else { return [] }
        return try db.rows("""
          SELECT payload FROM scheduled_job WHERE room=? AND valid_ms>? AND visibility_rev=? AND membership_epoch=?
          ORDER BY send_at LIMIT 50
          """, [room.id,now,room.visibilityRevision,room.team?.membershipEpoch ?? 0]).map { try db.unseal($0[0]) }
    }

    private func hide(_ id: String, room: String) throws {
        try db.rows("INSERT OR IGNORE INTO hidden_ref VALUES(?,?)", [room, id])
        try remove(id, room: room, version: 0)
    }

    func hide(_ ids: [String], room: String) throws {
        try db.transaction { for id in ids { try hide(id, room: room) } }
    }

    private func remove(_ serverId: String, room: String, version: Int) throws {
        decoded.removeAll()
        pins[serverId] = nil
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
                case "card.progress", "card.closed", "card.updated", "card.created":
                    // Card events carry card identity. The message event carries its permission-filtered projection.
                    break
                case "message.location_removed", "message.published", "message.updated":
                    guard let item = event.message, item.id == event.subjectId else { throw ChatFailure.stale }
                    try merge(item, room: room.id)
                default:
                    throw ChatFailure.stale
                }
            }
            try db.rows("UPDATE history_span SET hi=max(hi,?) WHERE room=?", [next, room.id])
            try db.rows("UPDATE checkpoint SET scanned_seq=?, verified_ms=? WHERE room=?", [String(next), String(now), room.id])
        }
        for event in page.events {
            if let item = event.message { remember(item) }
        }
    }

    func timeline(_ room: ChatRoom, limit: Int = 100) throws -> ChatTimeline {
        try check(room)
        let rows = try db.rows("""
            SELECT payload,client_id,state,server_id,version FROM message WHERE room=? AND (expires_ms IS NULL OR expires_ms>?)
            ORDER BY publish_seq IS NULL DESC,publish_seq DESC,submitted_ms DESC,rowid DESC LIMIT ?
            """, [room.id, String(now), String(limit + 1)])
        var states = [String: String]()
        let items: [ChatMessage] = try rows.prefix(limit).reversed().map { row in
            if row[2] != "published" { states[row[1]] = row[2] }
            var item: ChatMessage
            if row[2] == "published", let saved = decoded[row[3]], saved.0 == Int(row[4]) {
                item = saved.1
            } else {
                item = try db.unseal(row[0])
                if row[2] == "published" { decoded[item.id] = (item.version, item) }
            }
            if let pin = pins[item.id] { item.pin = pin }
            if let id = item.author?.id, let author = portraits[room.id]?[id],
               let expiry = author.avatarExpiresAt, let date = try? ChatWire.date(expiry), ChatWire.milliseconds(date) > now {
                item.author?.avatarUrl = author.avatarUrl
                item.author?.avatarExpiresAt = expiry
                item.author?.avatarRevision = author.avatarRevision
            }
            return item
        }
        if decoded.count > 300 { decoded = decoded.filter { $0.value.1.roomId == room.id && $0.value.1.publishSeq != "0" } }
        if decoded.count > 300 {
            let keep = Set(items.suffix(200).map(\.id))
            decoded = decoded.filter { keep.contains($0.key) }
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
        var handoffs = Set<String>()
        if HikingCacheConfiguration.uploadReuseEnabled, items.contains(where: { $0.mine && $0.media?.senderPreview != nil }) {
            let authorized = try db.rows("""
                SELECT c.media_id FROM media_cache c JOIN room_access a USING(room)
                JOIN message m ON m.server_id=c.server_id AND m.room=c.room
                WHERE c.room=? AND c.variant='sender' AND c.expires_ms>? AND m.expires_ms>? AND a.read_until>?
                """, [room.id,now,now,now])
            let ids = Set(authorized.map { $0[0] })
            for item in items where item.mine {
                guard let id = item.clientMessageId else { continue }
                for image in item.attachments ?? [] where ids.contains(image.id) {
                    handoffs.insert(image.localPreviewKey(id))
                }
            }
        }
        return ChatTimeline(messages: items, pending: states, previews: previews, senderHandoffs: handoffs, after: try ChatWire.sequence(after), cursor: cursor == "" ? nil : cursor,
                            hasLocalHistory: rows.count > limit, clockOffset: clockOffset)
    }

    func enqueue(_ job: ChatJob, in room: ChatRoom, bytes: Data? = nil, files: [Data] = [], consumeDraft: Bool = false) throws {
        try check(room)
        guard room.id == job.room, UUID(uuidString: job.id) != nil else { throw ChatFailure.protocolMismatch }
        let date = Date().addingTimeInterval(clockOffset).ISO8601Format()
        var item = job.localMessage(in: room, date: date)
        if let target = job.command.replyToId {
            let row = try db.rows("SELECT payload FROM message WHERE room=? AND server_id=? AND expires_ms>?",
                                  [room.id, target, now]).first
            let original: ChatMessage? = try row.map { try db.unseal($0[0]) }
            item.replyTo = ChatReply(id: target, available: original != nil,
                                     excerpt: original?.body.map { String($0.prefix(64)) })
        }
        guard files.count == (job.imageDraftID == nil ? job.parts.count : 0), files.count <= 9,
              Set(job.parts.map(\.clientMediaId)).count == job.parts.count else { throw ChatFailure.image }
        // Journal every protected file before BEGIN. Failed batches leave only reclaimable orphans.
        defer { if !files.isEmpty { try? db.reclaim() } }
        let paths = try zip(files, job.parts).map { data, part in
            guard data.count == part.bytes, ChatDatabase.fingerprint(data) == part.sha256 else { throw ChatFailure.image }
            return try db.stage(data, outbound: true)
        }
        try db.transaction {
                if consumeDraft { try db.rows("DELETE FROM draft WHERE room=?", [room.id]) }
                if !job.parts.isEmpty { try db.rows("DELETE FROM attachment_draft WHERE room=?", [room.id]) }
                try db.rows("""
                    INSERT INTO message(local_id,room,client_id,kind,mine,state,submitted_ms,reply_to,payload)
                    VALUES(?,?,?,?,1,'sending',?,?,?)
                    """, [job.id, room.id, job.id, item.kind, String(now), job.command.replyToId, try db.seal(item)])
                try db.rows("""
                    INSERT INTO outbox(client_id,local_id,room,request_blob,request_digest,phase,generation,created_ms)
                    VALUES(?,?,?,?,?,?,1,?)
                    """, [job.id, job.id, room.id, try db.seal(job), try digest(job), job.phase, String(now)])
                for (index, part) in job.parts.enumerated() where job.imageDraftID == nil {
                    try db.rows("""
                        INSERT INTO transfer(client_media_id,client_id,ordinal,path,sha256,byte_count,state)
                        VALUES(?,?,?,?,?,?,'queued')
                        """, [part.clientMediaId, job.id, index, paths[index], part.sha256, part.bytes])
                }
                if job.imageDraftID != nil {
                    guard job.parts.count == 1, let media = job.parts.first else { throw ChatFailure.image }
                    guard let bytes, bytes.count == media.bytes, ChatDatabase.fingerprint(bytes) == media.sha256,
                          let selection = job.imageDraftID,
                          let info = try db.rows("""
                            SELECT info,path FROM image_draft WHERE room=? AND selection=? AND expires_ms>?
                            """, [room.id, selection, now]).first else { throw ChatFailure.stale }
                    let record: ChatImageRecord = try db.unseal(info[0])
                    guard record.selection == selection, record.media == media else { throw ChatFailure.stale }
                    // The same protected file changes owners atomically. Rollback retains its original selection.
                    try db.rows("INSERT INTO transfer(client_media_id,client_id,path,sha256,byte_count,state) VALUES(?,?,?,?,?,'queued')",
                                [media.clientMediaId, job.id, info[1], media.sha256, media.bytes])
                    try removeImage(room.id, selection: selection)
                }
        }
    }

    private func digest(_ job: ChatJob) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return ChatDatabase.fingerprint(try encoder.encode(job.command))
    }

    func transferState(_ clientID: String, ordinal: Int) throws -> (id: String?, ready: Bool, allocation: String) {
        guard let row = try db.rows("SELECT coalesce(media_id,''),state,client_media_id FROM transfer WHERE client_id=? AND ordinal=?",
                                    [clientID, ordinal]).first else { throw ChatFailure.stale }
        return (row[0].isEmpty ? nil : row[0], row[1] == "ready", row[2])
    }

    // Keep the encrypted file and its position. Persist the replacement ID before any network request.
    func replaceExpiredTransfer(_ clientID: String, ordinal: Int, allocation: String) throws -> String {
        let next = UUID().uuidString.lowercased()
        let changed = try db.rows("""
          UPDATE transfer SET client_media_id=?,media_id=NULL,state='queued'
          WHERE client_id=? AND ordinal=? AND client_media_id=?
            AND EXISTS(SELECT 1 FROM outbox WHERE client_id=? AND phase='uploading')
          RETURNING client_media_id
          """, [next,clientID,ordinal,allocation,clientID])
        guard !changed.isEmpty else { throw CancellationError() }
        return next
    }

    func progress(_ clientID: String, ordinal: Int, mediaID: String, ready: Bool) throws {
        try db.rows("UPDATE transfer SET state=?,media_id=? WHERE client_id=? AND ordinal=?",
                    [ready ? "ready" : "uploading", mediaID, clientID, ordinal])
    }

    func transferBytes(_ clientID: String, ordinal: Int = 0) throws -> Data {
        guard let row = try db.rows("SELECT path,sha256 FROM transfer WHERE client_id=? AND ordinal=?", [clientID, ordinal]).first else { throw ChatFailure.image }
        let data = try db.readFile(row[0])
        guard ChatDatabase.fingerprint(data) == row[1] else { throw ChatFailure.image }
        return data
    }

    /// Claim by compare-and-set. Process death releases ownership through the short lease,
    /// while a live transfer renews independently of network callbacks.
    func claim(_ id: String, owner: Int64) throws -> Bool {
        let time = ChatWire.milliseconds()
        return try !db.rows("""
            UPDATE outbox SET generation=?,lease_until_ms=? WHERE client_id=? AND
            (lease_until_ms IS NULL OR lease_until_ms<=? OR lease_until_ms>? OR generation=?)
            RETURNING client_id
            """, [owner,time + 45000,id,time,time + 60000,owner]).isEmpty
    }

    func release(_ id: String, owner: Int64) throws {
        try db.rows("UPDATE outbox SET lease_until_ms=NULL WHERE client_id=? AND generation=?", [id,owner])
    }

    func jobs() throws -> [ChatJob] {
        try db.rows("SELECT request_blob,request_digest FROM outbox ORDER BY created_ms,rowid").map {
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
        }
    }

    func discard(_ job: ChatJob) throws {
        try db.rows("DELETE FROM message WHERE room=? AND client_id=? AND publish_seq IS NULL", [job.room, job.id])
        try db.reclaim()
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
    }

    func markRead(_ seq: Int64, room: String) throws {
        try db.rows("""
            INSERT INTO pending_read VALUES(?,?,?,0) ON CONFLICT(room) DO UPDATE SET
            target_seq=excluded.target_seq,request_id=excluded.request_id WHERE target_seq<excluded.target_seq
            """, [room, String(seq), UUID().uuidString])
    }

    func reads() throws -> [(String, String, String)] {
        try db.rows("SELECT room,target_seq,request_id FROM pending_read").map { ($0[0], $0[1], $0[2]) }
    }

    func acknowledge(_ thread: ChatThread, requested: String) throws {
        // A withdrawn message may leave lastReadSeq below our submitted target.
        try db.transaction {
            try db.rows("DELETE FROM pending_read WHERE room=? AND target_seq<=?", [thread.id, try ChatWire.sequence(requested)])
            if let row = try db.rows("SELECT projection_rev,revision,folder,muted,unread FROM thread WHERE room=? AND listed=1", [thread.id]).first,
               let revision = Int(row[1]), revision <= thread.revision {
                var copy = thread
                copy.projectionRev = Int(row[0])
                try project(copy)
                // Keep a read receipt and its local badge adjustment in the same commit.
                if row[2] == "main", thread.folder == "main", let previous = Int(row[4]),
                   let data = try db.rows("SELECT counters FROM account_sync WHERE counters IS NOT NULL").first {
                    var counts: ChatCounters = try db.unseal(data[0])
                    counts.badge = max(0, counts.badge - (row[3] == "0" ? previous : 0) + (thread.muted ? 0 : thread.unread))
                    counts.unreadThreads = max(0, counts.unreadThreads - (previous > 0 ? 1 : 0) + (thread.unread > 0 ? 1 : 0))
                    try db.rows("UPDATE account_sync SET counters=?", [try db.seal(counts)])
                }
            }
        }
    }
}

nonisolated struct LocalInbox: Sendable {
    var token: String?
    var bootstrap: String?
    var delta: String?
    var threads: [ChatThread] = []
    var drafts: [String: String] = [:]
    var counters: ChatCounters?
    var services: ChatServices?
    var more = false
    var verifiedAt: Date?
    var expiresAt: Date?
    var hasExpiredRows = false

    // A server total covers every page. Compare only after both streams and local paging are complete.
    var complete: Bool { !more && bootstrap == nil && delta == nil }
    var visibleBadge: Int { threads.reduce(0) { $0 + ($1.muted ? 0 : $1.unread) } }
    var needsRepair: Bool {
        if hasExpiredRows { return true }
        guard complete, let counters else { return false }
        return counters.badge != visibleBadge || counters.unreadThreads != threads.count(where: { $0.unread > 0 })
    }
}

extension ChatStore {
    private func cursor(_ stream: String) throws -> String? {
        guard let value = try db.rows("SELECT cursor FROM sync_batch WHERE stream=?", [stream]).first else { return nil }
        return try db.unseal(value[0])
    }

    func inbox(limit: Int) throws -> LocalInbox {
        var result = LocalInbox()
        guard let account = try db.rows("SELECT token,counters,services,verified_ms FROM account_sync").first else {
            throw ChatFailure.storage
        }
        if !account[0].isEmpty { result.token = try db.unseal(account[0]) }
        if let stamp = Int64(account[3]), stamp > now - 7200000, stamp <= now + 60000 {
            result.verifiedAt = Date(timeIntervalSince1970: Double(stamp) / 1000 - clockOffset)
            if !account[1].isEmpty { result.counters = try db.unseal(account[1]) }
            if !account[2].isEmpty { result.services = try db.unseal(account[2]) }
        }
        result.bootstrap = try cursor("bootstrap")
        result.delta = try cursor("delta")
        let stamp = now
        let rows = try db.rows("""
            SELECT t.room,projection,projection_rev,d.content,t.valid_ms FROM thread t LEFT JOIN draft d ON d.room=t.room
            WHERE listed=1 AND folder='main' AND valid_ms>? AND permission_checked_ms<=?
            ORDER BY pinned DESC, latest_ms DESC, t.room LIMIT ?
            """, [stamp, stamp + 60000, limit + 1])
        result.more = rows.count > limit
        if result.complete {
            result.hasExpiredRows = try !db.rows("""
                SELECT 1 FROM thread WHERE listed=1 AND folder='main'
                    AND (valid_ms<=? OR permission_checked_ms>?) LIMIT 1
                """, [stamp,stamp + 60000]).isEmpty
        }
        if let deadline = rows.prefix(limit).compactMap({ Int64($0[4]) }).min() {
            result.expiresAt = Date(timeIntervalSince1970: Double(deadline) / 1000 - clockOffset)
        }
        for row in rows.prefix(limit) {
            let item: ChatThread
            if let existing = decodedThreads[row[0]], existing.projectionRev == Int(row[2]) {
                item = existing
            } else {
                item = try db.unseal(row[1])
                decodedThreads[item.id] = item
            }
            result.threads.append(item)
            if !row[3].isEmpty { result.drafts[item.id] = try db.unseal(row[3]) }
        }
        return result
    }

    private func project(_ item: ChatThread) throws {
        let rev = item.projectionRev ?? item.revision
        if try !db.rows("SELECT 1 FROM suppressed_thread WHERE room=? AND projection_rev>=?", [item.id,rev]).isEmpty { return }
        let latest = try item.latestAt.map { ChatWire.milliseconds(try ChatWire.date($0)) }
        var valid = now + (item.type == "destination" ? 86400000 : 7200000)
        for stamp in [item.validUntil,item.nextExpiryAt].compactMap({ $0 }) {
            valid = min(valid, ChatWire.milliseconds(try ChatWire.date(stamp)))
        }
        if let row = try db.rows("SELECT projection_rev,visibility_rev,revision,read_seq,listed FROM thread WHERE room=?", [item.id]).first {
            guard let old = Int(row[0]), old <= rev else { return }
            // A delta issued before a successful read may arrive after its ACK.
            // Do not bring back unread messages while still in the same visibility epoch.
            if row[4] == "1", row[1] == String(item.visibilityRevision), item.type == "direct",
               let previousRevision = Int(row[2]), item.revision <= previousRevision,
               let previousRead = Int64(row[3]), let incoming = Int64(item.lastReadSeq), incoming < previousRead {
                return
            }
            if row[1] != String(item.visibilityRevision) {
                try db.rows("DELETE FROM history_page WHERE room=?", [item.id])
                try db.rows("DELETE FROM history_span WHERE room=?", [item.id])
                try db.rows("DELETE FROM checkpoint WHERE room=?", [item.id])
                try db.rows("DELETE FROM message WHERE room=? AND publish_seq IS NOT NULL", [item.id])
                try db.rows("DELETE FROM room_access WHERE room=?", [item.id])
                try db.rows("DELETE FROM media_cache WHERE room=?", [item.id])
            }
        }
        // A team can finish without changing the membership epoch or the visibility revision.
        // Expire the old writable grant, keeping the epoch and history for a metadata-only renewal.
        if item.teamEnded == true {
            try db.rows("UPDATE room_access SET read_until=0,write_until=0 WHERE room=? AND write_until>0", [item.id])
        }
        var copy = item
        copy.avatarUrl = nil
        copy.coverUrl = nil
        try db.rows("""
            INSERT INTO thread(room,type,folder,projection,projection_rev,valid_ms,latest_ms,unread,
             pinned,muted,followed,read_seq,revision,visibility_rev,permission_checked_ms,listed)
            VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,1) ON CONFLICT(room) DO UPDATE SET listed=1,
            folder=excluded.folder,projection=excluded.projection,projection_rev=excluded.projection_rev,
            valid_ms=excluded.valid_ms,latest_ms=excluded.latest_ms,unread=excluded.unread,pinned=excluded.pinned,
            muted=excluded.muted,followed=excluded.followed,read_seq=excluded.read_seq,revision=excluded.revision,
            visibility_rev=excluded.visibility_rev,permission_checked_ms=excluded.permission_checked_ms
            """, [item.id,item.type,item.folder,try db.seal(copy),rev,valid,latest,item.unread,
                  item.pinned ? 1 : 0,item.muted ? 1 : 0,item.followed ? 1 : 0,try ChatWire.sequence(item.lastReadSeq),
                  item.revision,item.visibilityRevision,now])
        decodedThreads[item.id] = item
    }

    func apply(_ page: ChatInboxSync, stream: String, initial: Bool, limit: Int) throws -> LocalInbox {
        guard ["snapshot","changed","unchanged"].contains(page.state), page.hasMore == (page.nextCursor != nil)
        else { throw ChatFailure.protocolMismatch }
        clockOffset = try ChatWire.date(page.serverTime).timeIntervalSinceNow
        var success = false
        defer { if !success { purgeMemory() } }
        try db.transaction {
            if initial {
                try db.rows("UPDATE thread SET listed=0 WHERE listed=1")
                try db.rows("DELETE FROM sync_batch")
                try db.rows("UPDATE account_sync SET services=NULL,counters=NULL,counter_rev=-1,token=NULL")
            }
            for removal in page.removals {
                try db.rows("""
                    INSERT INTO suppressed_thread VALUES(?,?) ON CONFLICT(room) DO UPDATE SET
                    projection_rev=max(projection_rev,excluded.projection_rev)
                    """, [removal.roomId,removal.projectionRev])
                try db.rows("UPDATE thread SET listed=0,projection=NULL WHERE room=? AND projection_rev<=?",
                            [removal.roomId,removal.projectionRev])
                decodedThreads[removal.roomId] = nil
                if removal.reason == "revoked" { try forget(removal.roomId) }
            }
            for invalid in page.invalidations {
                if invalid.scope == "media", let id = invalid.targetId {
                    try db.rows("DELETE FROM media_cache WHERE media_id=?", [id])
                } else if invalid.scope == "service" {
                    try db.rows("UPDATE account_sync SET services=NULL")
                } else if ["relationship","room","team"].contains(invalid.scope), let id = invalid.targetId {
                    try db.rows("DELETE FROM room_access WHERE room=?", [id])
                    try db.rows("DELETE FROM media_cache WHERE room=?", [id])
                    if invalid.action == "drop" { try db.rows("UPDATE thread SET listed=0 WHERE room=?", [id]) }
                } else if invalid.scope == "relationship" {
                    try db.rows("DELETE FROM room_access WHERE room IN (SELECT room FROM thread WHERE type='direct')")
                    try db.rows("DELETE FROM media_cache WHERE room IN (SELECT room FROM thread WHERE type='direct')")
                } else if invalid.scope == "all" {
                    try db.rows("DELETE FROM room_access")
                    try db.rows("DELETE FROM media_cache")
                    if invalid.action == "drop" {
                        try db.rows("UPDATE thread SET listed=0")
                        try db.rows("DELETE FROM history_span")
                        try db.rows("DELETE FROM checkpoint")
                        try db.rows("DELETE FROM history_page")
                        try db.rows("DELETE FROM message WHERE publish_seq IS NOT NULL")
                    }
                    purgeMemory()
                }
            }
            for item in page.upserts { try project(item) }
            if let counters = page.counters {
                try db.rows("UPDATE account_sync SET counters=?,counter_rev=? WHERE counter_rev<=?",
                            [try db.seal(counters),counters.counterRev,counters.counterRev])
            }
            if var services = page.services {
                if !services.unavailable.isEmpty,
                   let existing = try db.rows("SELECT services FROM account_sync WHERE services IS NOT NULL").first {
                    let old: ChatServices = try db.unseal(existing[0])
                    if services.unavailable.contains("plan") { services.plan = old.plan }
                    if services.unavailable.contains("outing") { services.outing = old.outing }
                }
                try db.rows("UPDATE account_sync SET services=?", [try db.seal(services)])
            }
            if let cursor = page.nextCursor {
                try db.rows("INSERT OR REPLACE INTO sync_batch VALUES(?,?)", [stream, try db.seal(cursor)])
            } else {
                try db.rows("DELETE FROM sync_batch WHERE stream=?", [stream])
            }
            if initial || (stream == "delta" && !page.hasMore) {
                guard let token = page.nextToken, !token.isEmpty else { throw ChatFailure.protocolMismatch }
                try db.rows("UPDATE account_sync SET token=?", [try db.seal(token)])
            }
            try db.rows("UPDATE account_sync SET clock_delta=?,verified_ms=?", [Int64(clockOffset * 1000),now])
        }
        success = true
        return try inbox(limit: limit)
    }

    func restoreLimit(_ room: String, anchor: String?) throws -> Int {
        guard let anchor, let seq = try db.rows("""
            SELECT publish_seq FROM message WHERE room=? AND server_id=? AND expires_ms>?
            """, [room, anchor, now]).first?.first else { return 50 }
        // Reopen the visible anchor without querying the entire room or replaying online pagination.
        let rows = try db.rows("""
            SELECT count(*) FROM (SELECT 1 FROM message WHERE room=? AND publish_seq>=? LIMIT 300)
            """, [room, seq])
        return min(300, max(50, (Int(rows.first?.first ?? "") ?? 0) + 15))
    }

    func anchor(_ room: String) throws -> (id: String, offset: Double)? {
        guard let row = try db.rows("SELECT message_id,offset FROM reading_anchor WHERE room=?", [room]).first else { return nil }
        return (row[0], Double(row[1]) ?? 0)
    }

    func saveAnchor(_ room: String, messageID: String?, offset: Double) throws {
        if let messageID {
            try db.rows("INSERT OR REPLACE INTO reading_anchor VALUES(?,?,?)", [room,messageID,offset])
        } else {
            try db.rows("DELETE FROM reading_anchor WHERE room=?", [room])
        }
    }

    func cacheBytes() throws -> Int64 {
        Int64(try db.rows("SELECT coalesce(sum(byte_count),0) FROM media_cache").first?.first ?? "0") ?? 0
    }

    func usage(room: String? = nil) throws -> ChatStorageUsage {
        let grouping = try db.rows("""
            SELECT variant,sum(byte_count) FROM media_cache WHERE ? IS NULL OR room=? GROUP BY variant
            UNION ALL SELECT 'transfer',sum(t.byte_count) FROM transfer t JOIN outbox o USING(client_id)
              WHERE ? IS NULL OR o.room=?
            UNION ALL SELECT 'draft',sum(byte_count) FROM image_draft WHERE ? IS NULL OR room=?
            """, [room,room,room,room,room,room])
        var usage = ChatStorageUsage()
        for row in grouping {
            let bytes = Int64(row[1]) ?? 0
            switch row[0] {
            case "thumb": usage.thumbnails = bytes
            case "display", "high", "sender": usage.pictures += bytes
            default: usage.pending += bytes
            }
        }
        return usage
    }

    func clearCache(room: String? = nil, variant: String? = nil) throws {
        try db.rows("""
            DELETE FROM media_cache WHERE (? IS NULL OR room=?) AND
              (? IS NULL OR variant=? OR (?='display' AND variant IN ('sender','high')))
            """, [room,room,variant,variant,variant])
        try db.reclaim(all: true)
    }

    /// The decoded cache may never outlive the exact bytes it rendered, the message, or room access.
    func mediaLease(id: String, variant: String, room: ChatRoom, serverID: String,
                        messageVersion: Int, mediaVersion: Int) throws -> Date? {
        guard ["thumb", "sender", "display", "high"].contains(variant), room.capabilities.contains("read") else { return nil }
        try check(room)
        guard let result = try db.rows("""
            SELECT min(c.expires_ms,m.expires_ms,a.read_until) FROM media_cache c
            JOIN room_access a USING(room) JOIN message m ON m.room=c.room AND c.server_id=m.server_id
            WHERE c.room=? AND c.media_id=? AND c.variant=? AND c.version=?
              AND m.server_id=? AND m.version=? AND m.state='published'
              AND coalesce(a.membership_epoch,0)=? AND (?<>'sender' OR m.mine=1)
            """, [room.id,id,variant,mediaVersion,serverID,messageVersion,room.team?.membershipEpoch ?? 0,variant]).first,
              let expiry = Int64(result[0]), expiry > now else { return nil }
        return Date(timeIntervalSince1970: Double(expiry)/1000 - clockOffset)
    }

    func media(_ id: String, variant: String, room: String, version: Int? = nil) throws -> Data? {
        guard ["thumb","display","high"].contains(variant) else { return nil }
        guard let row = try db.rows("""
            SELECT c.path FROM media_cache c JOIN room_access a USING(room)
            JOIN message m ON m.server_id=c.server_id AND m.room=c.room
            WHERE c.room=? AND c.media_id=? AND c.variant=? AND c.expires_ms>? AND m.expires_ms>? AND a.read_until>? AND m.state='published'
              AND (? IS NULL OR c.version=?)
            """, [room,id,variant,now,now,now,version,version]).first else { return nil }
        guard let bytes = try? db.readFile(row[0]) else {
            try db.rows("DELETE FROM media_cache WHERE path=?", [row[0]])
            try db.reclaim()
            return nil
        }
        try db.rows("UPDATE media_cache SET used_ms=? WHERE media_id=? AND variant=?", [now,id,variant])
        return bytes
    }

    /// A fresh access response can extend a still-present encrypted derivative. Never extend
    /// sender originals, retain expired data past normal pruning, or grant access from a URL alone.
    func renewMedia(_ link: ChatLink, room: ChatRoom, message: ChatMessage) throws -> Data? {
        guard link.available, ["thumb", "display", "high"].contains(link.variant),
              let version = link.resourceRev, let deadline = link.readValidUntil,
              room.capabilities.contains("read"), message.roomId == room.id,
              message.mine || room.peer?.foldMedia != true,
              message.attachments?.contains(where: {
                  $0.id == link.mediaId && $0.visibility == "visible" && $0.version == version
              }) == true else { return nil }
        try check(room)
        let expiry = ChatWire.milliseconds(try ChatWire.date(deadline))
        guard expiry > now, let row = try db.rows("""
            SELECT c.path,c.byte_count FROM media_cache c JOIN room_access a USING(room)
            JOIN message m ON m.server_id=c.server_id AND m.room=c.room
            WHERE c.room=? AND c.server_id=? AND c.media_id=? AND c.variant=? AND c.version=?
              AND c.expires_ms<=? AND m.state='published' AND m.version=? AND m.expires_ms>?
              AND a.read_until>? AND coalesce(a.membership_epoch,0)=?
            """, [room.id,message.id,link.mediaId,link.variant,version,now,message.version,now,now,
                  room.team?.membershipEpoch ?? 0]).first,
              let bytes = try? db.readFile(row[0]), bytes.count == Int(row[1]), !bytes.isEmpty
        else { return nil }
        try db.rows("UPDATE media_cache SET expires_ms=?,used_ms=? WHERE path=?", [expiry,now,row[0]])
        return bytes
    }

    func saveMedia(_ bytes: Data, link: ChatLink, room: String, messageID: String,
                   expected: ChatRoom? = nil, messageVersion: Int? = nil) throws {
        try Task.checkCancellation()
        if let expected {
            guard expected.id == room, expected.capabilities.contains("read"),
                  link.resourceRev != nil, link.readValidUntil != nil else { return }
            try check(expected)
        }
        guard let expires = link.readValidUntil ?? link.expiresAt else { return }
        let expiry = ChatWire.milliseconds(try ChatWire.date(expires))
        guard expiry > now, ["thumb", "display", "high"].contains(link.variant), link.available else { return }
        let path = try db.stage(bytes, outbound: false)
        try db.transaction {
            try db.rows("""
                INSERT OR REPLACE INTO media_cache SELECT ?,?,?,server_id,?,?,?,?,?
                FROM message m JOIN room_access a USING(room)
                WHERE m.server_id=? AND m.room=? AND m.expires_ms>? AND m.state='published'
                  AND a.read_until>? AND (? IS NULL OR m.version=?)
                  AND (? IS NULL OR coalesce(a.membership_epoch,0)=?)
                """, [link.mediaId,link.variant,room,link.resourceRev ?? 0,path,bytes.count,now,expiry,
                       messageID,room,now,now,messageVersion,messageVersion,expected?.id,expected?.team?.membershipEpoch ?? 0])
            try trimMediaCache()
        }
    }

    private func trimMediaCache() throws {
        if try cacheBytes() > 256 * 1024 * 1024 {
            try db.rows("""
                DELETE FROM media_cache WHERE rowid IN (SELECT rowid FROM
                (SELECT rowid,sum(byte_count) OVER (ORDER BY used_ms DESC,rowid DESC) AS used FROM media_cache)
                WHERE used>?)
                """, [192 * 1024 * 1024])
        }
    }
}

nonisolated struct ChatStorageUsage: Sendable, Equatable {
    var thumbnails: Int64 = 0
    var pictures: Int64 = 0
    var pending: Int64 = 0
    var total: Int64 { thumbnails + pictures }
}

/// Only searches authorized local history. A bounded batch avoids holding the writer
/// while scrolling, sending or cancelling a query. Never write an index of plaintext.
nonisolated struct ChatArchiveQuery: Sendable {
    var term: String
    var day: String?
    var kind: String
    var scope: String
    var place: String?
}

extension ChatStore {
    /// Fetch at most 15 visible messages on either side without growing the live timeline.
    func localContext(_ room: ChatRoom, anchor: String) throws -> [ChatMessage] {
        guard let access = try self.room(room.id), access.visibilityRevision == room.visibilityRevision,
              access.team?.membershipEpoch == room.team?.membershipEpoch else { throw ChatFailure.stale }
        let stamp = now
        guard let row = try db.rows("""
            SELECT publish_seq FROM message WHERE room=? AND server_id=? AND state='published' AND expires_ms>?
            """, [room.id,anchor,stamp]).first, let seq = Int64(row[0]) else { return [] }
        let rows = try db.rows("""
            WITH earlier AS (
                SELECT publish_seq,payload FROM message WHERE room=? AND state='published' AND expires_ms>?
                AND publish_seq<? ORDER BY publish_seq DESC LIMIT 15
            ), later AS (
                SELECT publish_seq,payload FROM message WHERE room=? AND state='published' AND expires_ms>?
                AND publish_seq>=? ORDER BY publish_seq LIMIT 16
            )
            SELECT * FROM earlier UNION ALL SELECT * FROM later ORDER BY publish_seq
            """, [room.id,stamp,seq,room.id,stamp,seq])
        let messages: [ChatMessage] = try rows.map { row in
            let item: ChatMessage = try db.unseal(row[1])
            guard item.roomId == room.id, item.publishSeq == row[0] else { throw ChatFailure.stale }
            return item
        }
        guard messages.contains(where: { $0.id == anchor }) else { throw ChatFailure.stale }
        return messages
    }

    func archive(_ room: ChatRoom, query: ChatArchiveQuery, before: Int64? = nil) async throws
        -> (items: [ChatMessage], next: Int64?) {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: room.timezone)
        format.dateFormat = "yyyy-MM-dd"
        var cursor = before ?? Int64.max
        var results: [ChatMessage] = []
        let needle = query.term.precomposedStringWithCompatibilityMapping
        let scope = try db.rows("SELECT scanned_seq FROM checkpoint WHERE room=?", [room.id]).first?.first
        repeat {
            try Task.checkCancellation()
            guard let access = try self.room(room.id), access.visibilityRevision == room.visibilityRevision,
                  access.team?.membershipEpoch == room.team?.membershipEpoch,
                  try db.rows("SELECT scanned_seq FROM checkpoint WHERE room=?", [room.id]).first?.first == scope
            else { throw ChatFailure.stale }
            let rows = try db.rows("""
                SELECT m.publish_seq,m.server_id,m.version,m.payload FROM message AS m
                WHERE m.room=? AND m.publish_seq<? AND m.state='published' AND m.expires_ms>?
                  AND (? != 'mine' OR m.mine=1)
                  AND (? != 'replies' OR EXISTS(SELECT 1 FROM message t WHERE t.room=m.room
                      AND t.server_id=m.reply_to AND t.mine=1 AND t.state='published' AND t.expires_ms>?))
                ORDER BY m.publish_seq DESC LIMIT 96
                """, [room.id,cursor,now,query.scope,query.scope,now])
            for row in rows {
                guard let sequence = Int64(row[0]), sequence < cursor else { throw ChatFailure.protocolMismatch }
                cursor = sequence
                let item: ChatMessage
                if let hit = decoded[row[1]], hit.0 == Int(row[2]) { item = hit.1 }
                else { item = try db.unseal(row[3]) }
                guard item.roomId == room.id else { throw ChatFailure.stale }
                if query.kind == "location" && item.location == nil { continue }
                if query.kind == "media" && item.media == nil { continue }
                if let place = query.place, item.topic?.id != place { continue }
                if let day = query.day, format.string(from: try ChatWire.date(item.publishedAt)) != day { continue }
                if !needle.isEmpty && item.body?.precomposedStringWithCompatibilityMapping
                    .range(of: needle, options: [.caseInsensitive, .widthInsensitive]) == nil { continue }
                if results.count == 30 { return (results, Int64(results[29].publishSeq)) }
                results.append(item)
            }
            if rows.count < 96 { return (results, nil) }
            await Task.yield()
        } while true
    }
}
