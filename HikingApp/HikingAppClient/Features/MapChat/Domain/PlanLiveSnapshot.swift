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
    var teamOnly: Bool? = nil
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
    var privateRoute: TeamRouteUpload?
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

/// Only the approved navigation fields leave the device, never the GPX file or its media.
nonisolated struct TeamRouteUpload: Encodable, Sendable {
    struct Point: Encodable {
        let name: String
        let lon: Double
        let lat: Double
    }
    let title: String
    let geometry: HikingGeometry
    let ascentM: Double?
    let waypoints: [Point]
    let teamPhotos: [Data]?

    init(_ route: HikingPublishedRoute, photos: [Data] = []) throws {
        teamPhotos = photos.isEmpty ? nil : photos
        guard route.teamOnly == true, route.geometryObject == nil, let path = route.geometry,
              path.hasValidReferenceGeometry else {
            throw TrackStoreError(message: L10n.ui("线路缺少有效轨迹，请选择其他线路。"))
        }
        let lines = path.lines
        guard lines.count <= 1024, lines.allSatisfy({ $0.count >= 2 }),
              lines.reduce(0, { $0 + $1.count }) <= 30000, (route.waypoints?.count ?? 0) <= 500 else {
            throw TrackStoreError(message: L10n.ui("队内线路最多支持 30000 个轨迹点和 500 个标记。"))
        }
        title = String(route.title.prefix(120))
        geometry = path
        ascentM = route.ascentM
        waypoints = (route.waypoints ?? []).map { .init(name: String($0.name.prefix(120)), lon: $0.lon, lat: $0.lat) }
    }
}
