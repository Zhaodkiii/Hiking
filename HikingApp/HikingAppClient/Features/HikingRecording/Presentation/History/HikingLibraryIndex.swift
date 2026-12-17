import Foundation

/// One visual row per route. Only localIDs may be passed to GPX file operations.
struct HikingLibraryIndex {
    typealias Entry = HikingGPXFiles.Entry
    var entries: [Entry] = []
    var owned: [UUID: HikingOwnedRoute] = [:]
    var localIDs: Set<UUID> = []
    var unverified: Set<UUID> = []

    init(local: [Entry], remote: [HikingOwnedRoute], owner: Int64?, verified: Bool) {
        entries = local
        localIDs = Set(local.map(\.id))
        var linked: [String: UUID] = [:]
        var activities: [UUID: UUID] = [:]
        for item in local {
            if let id = item.sourceActivityID.flatMap(UUID.init(uuidString:)) { activities[id] = item.id }
            guard let owner else { continue }
            let files = HikingRoutePublicationFiles(accountID: owner, activityID: nil, libraryID: item.id)
            if let route = try? files.read()?.published { linked[route.routeID.lowercased()] = item.id }
            if !verified { unverified.insert(item.id) }
        }
        var seen = Set<String>()
        for value in remote.sorted(by: { $0.status == "published" && $1.status != "published" }) {
            guard seen.insert(value.id).inserted, let id = UUID(uuidString: value.id) else { continue }
            let match = linked[value.id.lowercased()] ?? value.sourceActivityId.flatMap { activities[$0] }
            if let match, owned[match] == nil {
                owned[match] = value
                continue
            }
            let route = value.route
            let summary = ImportSummary(distance: route.distanceM, ascent: route.ascentM, lines: route.geometry?.lines ?? [])
            let date = value.updatedAtSeconds.map { Date(timeIntervalSince1970: $0) } ?? .distantPast
            guard !localIDs.contains(id) else { continue }
            entries.append(Entry(id: id, name: route.title, digest: route.versionId, bytes: 0, date: date,
                                 system: .wgs84, summary: summary, sourceActivityID: value.sourceActivityId?.uuidString))
            owned[id] = value
        }
        if !verified && owner != nil { unverified.formUnion(entries.map(\.id)) }
    }

    func visibility(_ id: UUID) -> String {
        if unverified.contains(id) { return "待核实" }
        return owned[id]?.status == "published" ? "公开" : "私密"
    }
}
