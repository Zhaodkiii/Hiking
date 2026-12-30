import Foundation

nonisolated struct TrailTeamMember: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let role: String
    let avatarUrl: String?
    var avatarLook: TrailLook? = nil
}

nonisolated struct TrailTeamRequest: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
}

nonisolated struct TrailTeamRoute: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
}

nonisolated struct PlanLiveSnapshot: Decodable, Identifiable, Hashable, Sendable {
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
        routeVersionId.map { TrailTeamRoute(id: $0, title: routeTitle ?? L10n.ui("队伍线路")) }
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
    let items: [PlanLiveSnapshot]
}

nonisolated struct TrailTeamAction: Encodable, Sendable {
    var action: String
    var mapVisible: Bool?
    var targetId: String?
    var routeVersionId: String?
    var routeRevision: Int?
    var expectedMemberRevision: Int?
    var expectedItineraryRevision: Int?
}

/// The role belongs to the selected person. Status describes the viewer.
nonisolated struct PersonTeam: Codable, Identifiable, Hashable, Sendable {
    let planId: String
    let title: String
    let leaderName: String
    let role: String
    let count: Int
    let maxPeople: Int
    let status: String
    var memberId: String?
    var roomId: String?
    var routeTitle: String?
    var id: String { planId }
    var isMember: Bool { status == "member" }
}

nonisolated struct MapTeamJoinCommand: Encodable {
    let planId, action: String
    let viaMap = true
}

extension PlanLiveSnapshot {
    var summaryLine: String {
        let count = L10n.ui("{1}/{2} 人", "\(members.count)", "\(maxPeople)")
        let badge = isLeader ? (requests.isEmpty ? L10n.ui("队长") : L10n.ui("{1} 条申请", "\(requests.count)")) : nil
        return [badge, destinationName, day, departure, count].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
