import Foundation

nonisolated struct ChatSharedResource: Codable, Hashable, Sendable, Identifiable {
    let type: String
    var routeId: String?
    var versionId: String?
    var planId: String?
    var destinationId: String?
    var title: String?
    var unavailable: Bool?
    var distanceM: Double?
    var ascentM: Double?
    var startsAt: String?
    var maxPeople: Int?
    var seatsRemaining: Int?
    var joinState: String?
    var leaderName: String?
    var id: String { versionId ?? planId ?? destinationId ?? "" }
}

nonisolated struct ChatTeamCard: Codable, Hashable, Sendable, Identifiable {
    struct Equipment: Codable, Hashable, Sendable, Identifiable {
        let itemId: String
        var label: String
        var id: String { itemId }
    }
    struct Payload: Codable, Hashable, Sendable {
        var title: String?
        var body: String?
        var pin: ChatPin?
        var meetAt: String?
        var note: String?
        var items: [Equipment]?
        var requireAck: Bool?
        var pinned: Bool?
    }
    struct Personal: Codable, Hashable, Sendable {
        var checkedIds: [String]?
        var personalRevision: Int?
        var acknowledgedAt: String?
    }
    struct Counts: Codable, Hashable, Sendable { let total, done, pending: Int }
    var counts: Counts?
    var pinned: Bool?
    var summary: String?
    let cardId: String
    let kind: String
    let version: Int
    let state: String
    var progressRevision: Int?
    var allowedActions: [String]?
    var payload: Payload?
    var myState: Personal?
    var id: String { cardId }
    var name: String { kind == "rally" ? "集合点" : kind == "checklist" ? "装备清单" : "重要通知" }
    var title: String { summary ?? payload?.title ?? payload?.pin?.label ?? L10n.ui(name) }
}

nonisolated struct ChatScheduled: Codable, Hashable, Sendable, Identifiable {
    let scheduleId: String
    let version: Int
    let state: String
    let sendAt: String
    let body: String
    let roomId: String
    var id: String { scheduleId }
}
nonisolated struct ChatSaved: Codable, Hashable, Sendable, Identifiable {
    let savedId: String
    var roomId: String?
    var message: ChatMessage?
    var id: String { savedId }
}
nonisolated struct ChatPrivateChanges: Codable, Sendable {
    struct Change: Codable, Sendable {
        let kind: String
        let entityId: String
        let op: String
        let roomId: String?
    }
    let changes: [Change]
    let cursor: String
    let hasMore: Bool
}

nonisolated struct ChatResultPage<T: Decodable & Sendable>: Decodable, Sendable {
    let items: [T]
    let next: String?
}
nonisolated struct ChatWriteResult: Decodable, Sendable {
    var hiddenIds: [String]?
    var savedIds: [String]?
    var accepted: Int?
    var skipped: Int?
    var removed: Bool?
}

