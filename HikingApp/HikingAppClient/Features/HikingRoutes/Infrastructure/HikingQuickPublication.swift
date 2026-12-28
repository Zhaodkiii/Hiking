import CoreLocation
import Foundation

@MainActor
enum HikingQuickPublication {
    enum Failure: LocalizedError {
        case destinationRequired, unlocated, invalidTitle, sourceChanged, alreadyPublished

        var errorDescription: String? {
            switch self {
            case .destinationRequired: L10n.ui("请选择线路所属地点。")
            case .unlocated: L10n.ui("请先核对没有位置信息的照片。")
            case .invalidTitle: L10n.ui("请输入 1 至 120 字的线路名称。")
            case .sourceChanged: L10n.ui("徒步记录已变化，请重新查看公开范围。")
            case .alreadyPublished: L10n.ui("该活动已发布，请在已发布线路中管理。")
            }
        }
    }

    static func suggest(record: HikingSavedRecord, local: HikingLocalPublication,
                        destination: HikingActivityDestination?) -> HikingRoutePublicationInput {
        var input = HikingRoutePublicationInput()
        input.destinationId = destination?.id
        input.destinationName = destination?.name
        input.routeType = routeType(local.path)
        let activity = record.activity.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = ["loop": "环线", "out_and_back": "往返"][input.routeType] ?? "徒步"
        let fallback = destination?.name.map { L10n.joining([$0, L10n.ui(suffix)]) } ??
            L10n.joining([record.startedAt.formatted(.dateTime.month().day()), L10n.ui("徒步")])
        let title = activity.isEmpty || activity == "徒步" ? fallback : activity
        input.title = String(title.unicodeScalars.prefix(120))
        applyMetrics(&input, record: record, path: local.path)
        return input
    }

    private static func applyMetrics(_ input: inout HikingRoutePublicationInput,
                                     record: HikingSavedRecord, path: PublicationPath) {
        let removed = Double(input.trimStartM ?? 0) + Double(input.trimEndM ?? 0)
        let fraction = path.length > 0 ? max(0, 1 - removed / path.length) : 0
        input.coverage = removed > 0 || path.lines.count > 1 ? "partial" : "complete"
        let seconds = record.movingSeconds.flatMap { $0 > 0 ? $0 : nil } ?? record.seconds
        let minutes = Double(seconds) * fraction / 60
        input.estimatedDurationMinutes = minutes > 0 ? Int(min(10_080, max(1, minutes.rounded()))) : nil
        // Approximate effort in km, with 100 m of climbing counting as 1 km.
        let effort = (path.length / 1_000 + max(0, record.ascentMeters) / 100) * fraction
        input.difficulty = difficulty(effort: effort).rawValue
    }

    static func difficulty(effort: Double) -> HikingRouteDifficulty {
        switch effort {
        case ..<6: .easy
        case ..<15: .moderate
        case ..<25: .hard
        default: .expert
        }
    }

    nonisolated static func routeType(_ path: PublicationPath) -> String {
        guard let first = path.lines.first?.first, let last = path.lines.last?.last else { return "point_to_point" }
        let start = CLLocation(latitude: first.latitude, longitude: first.longitude)
        let end = CLLocation(latitude: last.latitude, longitude: last.longitude)
        guard start.distance(from: end) <= min(200, path.length * 0.1) else { return "point_to_point" }
        // Sample the outbound half by distance, so long pauses and GPS frequency
        // cannot give a single section disproportionate weight.
        let half = Int(path.length / 2)
        let returning = PublicationPath(path.cropped(start: half, end: 0))
        let hits = (1...7).filter { i in
            guard let p = path.cropped(start: half * i / 8, end: 0).first?.first else { return false }
            return returning.distance(to: p) <= min(60, path.length * 0.04)
        }
        return hits.count >= 5 ? "out_and_back" : "loop"
    }

    static func candidate(api: DestinationAPI, path: PublicationPath,
                          input: HikingRoutePublicationInput) async throws -> HikingDestination? {
        let lines = path.cropped(start: input.trimStartM ?? 0, end: input.trimEndM ?? 0)
        guard !lines.isEmpty else { return nil }
        let response = try await api.candidates(segments: HikingGeometry.preview(lines).lines)
        return response.items.first { $0.id == response.suggestedDestinationId }?.destination
    }

    static func match(api: DestinationAPI, local: HikingLocalPublication,
                      input: HikingRoutePublicationInput) async -> HikingActivityDestination? {
        guard let result = try? await candidate(api: api, path: local.path, input: input) else { return nil }
        return HikingActivityDestination(id: result.id, name: result.name, assignment: .auto)
    }

    static func publish(record: HikingSavedRecord, session: HikingRecordingSession,
                        cloud: HikingActivityCloudSync, api: DestinationAPI,
                        destination: HikingActivityDestination? = nil,
                        input: HikingRoutePublicationInput? = nil,
                        approved: HikingLocalPublication? = nil, automatic: Bool = false) throws {
        try Task.checkCancellation()
        guard let account = api.accountID, account == cloud.publicationOwner else { throw DestinationAPIError.signIn }
        guard let store = session.store else { throw Failure.sourceChanged }
        let queue = HikingPublicationCoordinator.shared
        guard queue.intent(owner: account, activity: record.id) == nil else {
            throw DestinationAPIError.http(409, "ACTIVE_PUBLICATION")
        }
        let lines = try store.segments(for: record.id)
        let local = try HikingLocalPublication(record: record, session: session, lines: lines,
                                               state: try store.syncActivityState(recordID: record.id))
        if let approved, !unchanged(approved, local) { throw Failure.sourceChanged }
        let files = HikingRoutePublicationFiles(accountID: account, activityID: local.source)
        var draft = try files.read() ?? HikingRoutePublicationDraft()
        guard draft.published == nil, draft.submission == nil else { throw Failure.alreadyPublished }
        var fields = input ?? suggest(record: record, local: local, destination: destination)
        if let id = destination?.id {
            if id != fields.destinationId { fields.destinationRevision = nil }
            fields.destinationId = id
            fields.destinationName = destination?.name
        }
        let preview = try prepare(&fields, local: local, record: record)
        try cloud.enrollForPublication(record)
        guard let state = try store.syncActivityState(recordID: record.id), !state.hasConflict, !state.deleted,
              state.ownerID == account, local.revision == nil || state.localRevision == local.revision,
              state.serverRevision == local.remoteRevision else { throw Failure.sourceChanged }
        let frozen = try store.frozenActivityUpload(ownerID: account, activityID: local.source)
        let target = HikingPublicationIntent.targetRevision(server: state.serverRevision, local: state.localRevision,
                                                            acknowledged: state.ackedRevision, frozen: frozen?.localRevision)
        let hashes = try store.photoTransfers(owner: account, activity: record.id).reduce(into: [UUID: String]()) { $0[$1.id] = $1.sha256 }
        // Always persist before networking. The coordinator signs a registered
        // snapshot immediately or validates the committed server preview.
        let intent = HikingPublicationIntent(
            account: account, activityID: local.source, key: UUID(), title: preview.title,
            phase: .waitingSync, input: fields, localRevision: state.localRevision, sourceRevision: target,
            trackHash: HikingLocalPublication.digest(lines), scope: HikingPublicationScope(preview),
            approvedPhotoHashes: hashes, allowUnassigned: automatic)
        draft.input = fields
        draft.lastPreviewID = nil
        try files.write(draft)
        try queue.enqueue(intent, api: api, cloud: cloud, session: session)
    }

    // An upload can finish while the user is looking at the activity. Ignore
    // remote URLs and transfer progress, but never expand what was on screen.
    static func unchanged(_ shown: HikingLocalPublication, _ current: HikingLocalPublication) -> Bool {
        guard shown.source == current.source, shown.revision == nil || shown.revision == current.revision,
              HikingLocalPublication.digest(shown.path.lines) == HikingLocalPublication.digest(current.path.lines)
        else { return false }
        let samePoints = shown.points.elementsEqual(current.points) {
            $0.id == $1.id && $0.title == $1.title && $0.note == $1.note && $0.symbol == $1.symbol &&
            $0.coordinate.latitude == $1.coordinate.latitude && $0.coordinate.longitude == $1.coordinate.longitude
        }
        return samePoints && shown.photos.elementsEqual(current.photos) {
            $0.id == $1.id && $0.waypointID == $1.waypointID &&
            $0.segmentID == $1.segmentID && $0.offsetMM == $1.offsetMM
        }
    }

    static func prepare(_ input: inout HikingRoutePublicationInput, local: HikingLocalPublication,
                        record: HikingSavedRecord) throws -> HikingRoutePublicationPreview {
        input.title = input.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...120).contains(input.title.unicodeScalars.count) else { throw Failure.invalidTitle }
        let start = input.trimStartM ?? 0
        let end = input.trimEndM ?? 0
        guard (0...1_000_000).contains(start), (0...1_000_000).contains(end), input.gpx == nil,
              local.path.length > Double(start + end) else { throw Failure.sourceChanged }
        let unknown = local.unlocatedPhotos(for: input).map { $0.id.uuidString.lowercased() }.sorted()
        guard unknown == (input.confirmedUnlocatedPhotoIds ?? []).sorted() else { throw Failure.unlocated }
        applyMetrics(&input, record: record, path: local.path)
        if start + end > 0 {
            input.routeType = routeType(PublicationPath(local.path.cropped(start: start, end: end)))
        }
        return try local.preview(input)
    }
}

extension HikingPublicationIntent {
    mutating func bindDestination(_ destination: HikingDestination) -> Bool {
        guard phase == .waitingSync, var fields = input, fields.destinationId == nil,
              var frozen = scope, frozen.destination == nil,
              let id = UUID(uuidString: destination.id) else { return false }
        fields.destinationId = destination.id
        fields.destinationName = destination.name
        fields.destinationRevision = destination.revision
        frozen.destination = id
        input = fields
        scope = frozen
        issue = nil
        return true
    }
}
