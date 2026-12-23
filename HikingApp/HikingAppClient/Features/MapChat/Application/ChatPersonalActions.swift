import Foundation

extension ChatRoom {
    var canScheduleText: Bool {
        guard chatAllowsSend else { return false }
        guard limits?.canSchedule != false else { return false }

        if type == "team" { return true }
        guard type == "direct", let peer else { return false }
        if peer.isMutual == true { return true }
        return peer.hasDialogue == true
    }
}

extension ChatRuntime {
    struct MessageSelection: Encodable {
        let messageIds: [String]
        var roomId: String?
        var sourceRoomId: String?
        var note: String?
    }

    func saveMessages(_ items: [ChatMessage], room: ChatRoom) async throws {
        guard activeRoom?.id == room.id, items.allSatisfy({ $0.roomId == room.id }) else { throw ChatFailure.stale }
        let _: ChatWriteResult = try await api.post("me/saved/", body: MessageSelection(messageIds: items.map(\.id), roomId: room.id))
    }

    func hideMessages(_ ids: [String], room: ChatRoom) async throws {
        guard activeRoom?.id == room.id else { throw ChatFailure.stale }
        let epoch = generation
        let result: ChatWriteResult = try await api.post("rooms/\(room.id)/hidden/", body: MessageSelection(messageIds: ids))
        guard epoch == generation, let hidden = result.hiddenIds else { throw ChatFailure.stale }
        try await store().hide(hidden, room: room.id)
        invalidateArchive()
        if activeRoom?.id == room.id { try await publish(room) }
    }

    func syncPrivateChanges(epoch: UUID) async throws {
        struct Query: Encodable { var cursor: String?; let limit = 50 }
        let database = try await store()
        var cursor = try await database.privateCursor()
        var changed = false
        while epoch == generation {
            try Task.checkCancellation()
            let delta: ChatPrivateChanges
            do {
                delta = try await api.post("me/changes/", body: Query(cursor: cursor))
            } catch DestinationAPIError.http(410, "CURSOR_EXPIRED") {
                guard let expired = cursor, generation == epoch else { throw ChatFailure.stale }
                try await database.resetPrivate(after: expired)
                cursor = nil
                personalRevision += 1
                continue
            }
            guard generation == epoch, !delta.hasMore || cursor != delta.cursor else { throw ChatFailure.stale }
            if delta.changes.isEmpty && !delta.hasMore && cursor != nil { break }
            try await database.applyPrivate(delta, after: cursor)
            if !delta.changes.isEmpty { personalRevision += 1 }
            cursor = delta.cursor
            changed = changed || delta.changes.contains { $0.kind == "hidden" }
            if !delta.hasMore { break }
        }
        if changed && generation == epoch {
            invalidateArchive()
            if let room = activeRoom { try await publish(room) }
        }
    }
}
