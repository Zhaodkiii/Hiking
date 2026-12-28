import Foundation

/// One visual row per route. Only localIDs may be passed to GPX file operations.
struct HikingLibraryIndex {
    typealias Entry = HikingGPXFiles.Entry
    var entries: [Entry] = []
    var owned: [UUID: HikingOwnedRoute] = [:]
    var localIDs: Set<UUID> = []
    var unverified: Set<UUID> = []
    private var submitting = Set<UUID>()
    private var needsConfirmation = Set<UUID>()
    var routes: [Entry] { entries.filter { $0.workoutID == nil || owned[$0.id]?.status == "published" } }

    init(local: [Entry], remote: [HikingOwnedRoute], owner: Int64?, verified: Bool) {
        entries = local
        localIDs = Set(local.map(\.id))
        var linked: [String: UUID] = [:]
        var activities: [UUID: UUID] = [:]
        for item in local {
            if let id = item.sourceActivityID.flatMap(UUID.init(uuidString:)) { activities[id] = item.id }
            guard let owner else { continue }
            let files = HikingRoutePublicationFiles(accountID: owner, activityID: nil, libraryID: item.id)
            let draft = try? files.read()
            if draft?.quickKey != nil { submitting.insert(item.id) }
            if let route = draft?.published {
                linked[route.routeID.lowercased()] = item.id
                if !route.withdrawn { needsConfirmation.insert(item.id) }
            }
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

    enum Visibility: String {
        case submitting = "正在公开", unconfirmed = "待核实", published = "公开", privateOnly = "私密"
        var label: String { L10n.ui(rawValue) }
    }

    func visibilityState(_ id: UUID) -> Visibility {
        if submitting.contains(id) { return .submitting }
        if unverified.contains(id) || (needsConfirmation.contains(id) && owned[id] == nil) { return .unconfirmed }
        return owned[id]?.status == "published" ? .published : .privateOnly
    }

    func visibility(_ id: UUID) -> String { visibilityState(id).label }
}

extension HikingLibraryIndex {
    /// The library geometry is for drawing. A generated route may have had
    /// time, speed and elevation stripped when saving a private activity.
    static func applyingActivityTotals(_ entries: [Entry], records: [HikingSavedRecord]) -> [Entry] {
        let lookup = Dictionary(records.map { ($0.id.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        return entries.map { entry in
            guard entry.workoutID == nil, let id = entry.sourceActivityID,
                  let record = lookup[id.lowercased()] else { return entry }
            var result = entry
            result.summary?.distance = record.distanceMeters
            result.summary?.ascent = record.hasElevation ? record.ascentMeters : nil
            result.summary?.descent = record.hasElevation ? record.descentMeters : nil
            return result
        }
    }

    static func displaySummary(entry: Entry, geometry: ImportSummary, wholeTrack: Bool) -> ImportSummary {
        guard wholeTrack, entry.workoutID != nil || entry.sourceActivityID != nil,
              let saved = entry.summary else { return geometry }
        var result = geometry
        result.retainTotals(from: saved)
        if entry.sourceActivityID != nil && saved.ascent == nil { result.ascent = nil }
        return result
    }
}
