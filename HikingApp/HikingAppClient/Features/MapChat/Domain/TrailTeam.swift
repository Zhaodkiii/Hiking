import Foundation

nonisolated struct TrailTeamMember: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let role: String
    let avatarUrl: String?
}

nonisolated struct TrailTeamRequest: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
}

nonisolated struct TrailTeamRoute: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
}

nonisolated struct TrailTeam: Decodable, Identifiable, Hashable, Sendable {
    let planId: String
    let roomId: String
    let title: String
    let role: String
    var mapEnabled: Bool?
    var mapVisible: Bool?
    let lifecycle: String
    let expiresAt: String
    let myId: String
    let memberRevision: Int
    let itineraryRevision: Int
    let routeRevision: Int
    let routeId: String?
    let destinationId: String?
    let destinationName: String?
    let day: String?
    let departure: String?
    let meeting: String?
    let recruiting: Bool
    let maxPeople: Int
    let routeVersionId: String?
    let routeTitle: String?
    let adoptedCount: Int
    let adoptedByMe: Bool
    let members: [TrailTeamMember]
    let requests: [TrailTeamRequest]
    let transferTo: String?
    let code: String?
    let codeExpiresAt: String?
    var id: String { planId }
    var routeVersion: Int { routeRevision }
    var route: TrailTeamRoute? {
        routeVersionId.map { TrailTeamRoute(id: $0, title: routeTitle ?? "队伍线路") }
    }
    var isLeader: Bool { role == "leader" }
}

nonisolated struct TrailTeamJoin: Decodable, Hashable, Sendable {
    let title: String
    let leaderName: String
    let count: Int
    let routeTitle: String?
    let status: String
    let planId: String?
}

nonisolated struct TrailTeamDirectory: Decodable, Sendable {
    let items: [TrailTeam]
}

nonisolated struct TrailTeamAction: Encodable, Sendable {
    var action: String
    var mapVisible: Bool?
    var targetId: String?
    var routeVersionId: String?
    var routeRevision: Int?
    var title: String?
    var expectedMemberRevision: Int?
    var expectedItineraryRevision: Int?
}

/// Edits set cleared optional values explicitly; create omits absent fields.
nonisolated struct TrailTeamForm: Encodable, Equatable, Sendable {
    let editing: Bool
    let title: String?
    let destinationId: String?
    let day: String?
    let departure: String?
    let meeting: String?
    let recruiting: Bool
    let maxPeople: Int
    let routeVersionId: String?

    var expectedMemberRevision: Int? = nil
    var expectedItineraryRevision: Int? = nil

    enum Key: String, CodingKey {
        case expectedMemberRevision, expectedItineraryRevision
        case action, title, destinationId, day, departure, meeting, recruiting, maxPeople, routeVersionId
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        try values.encodeIfPresent(expectedMemberRevision, forKey: .expectedMemberRevision)
        try values.encodeIfPresent(expectedItineraryRevision, forKey: .expectedItineraryRevision)
        try values.encodeIfPresent(title, forKey: .title)
        try values.encode(recruiting, forKey: .recruiting)
        try values.encode(maxPeople, forKey: .maxPeople)
        if editing {
            try values.encode("edit", forKey: .action)
            try values.encode(destinationId, forKey: .destinationId)
            try values.encode(day, forKey: .day)
            try values.encode(departure, forKey: .departure)
            try values.encode(meeting, forKey: .meeting)
        } else {
            try values.encodeIfPresent(destinationId, forKey: .destinationId)
            try values.encodeIfPresent(day, forKey: .day)
            try values.encodeIfPresent(departure, forKey: .departure)
            try values.encodeIfPresent(meeting, forKey: .meeting)
            try values.encodeIfPresent(routeVersionId, forKey: .routeVersionId)
        }
    }
}

nonisolated struct NearbyTeam: Decodable, Identifiable, Equatable, Sendable {
    let planId: String
    let title, leaderName: String
    let count, maxPeople: Int
    let routeTitle: String?
    let lat, lon: Double
    let sampledAt, expiresAt: String
    var pending: Bool
    let locationSource: String?
    var id: String { planId }

    var sourceLabel: String { locationSource == "member" ? "队员大致位置" : "队长大致位置" }

    func locationAge(at now: Date) -> String? {
        guard let sample = try? ChatWire.date(sampledAt), now.timeIntervalSince(sample) >= 120 else { return nil }
        return "\(Int(now.timeIntervalSince(sample) / 60)) 分钟前更新"
    }

    func valid(at now: Date) -> Bool {
        guard (-90...90).contains(lat), (-180...180).contains(lon),
              let sample = try? ChatWire.date(sampledAt), let end = try? ChatWire.date(expiresAt) else { return false }
        return end > now && (-10..<1800).contains(now.timeIntervalSince(sample))
    }
}

nonisolated struct NearbyTeamPage: Decodable { let items: [NearbyTeam] }
nonisolated struct MapTeamJoinCommand: Encodable {
    let planId, action: String
    let viaMap = true
}
