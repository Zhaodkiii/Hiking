import Combine
import CoreLocation
import SwiftUI

/// The local preview and the upload use the same cropped coordinates.
/// Never copy the original document's names, times, photos or waypoints.
nonisolated struct PublicRouteGeometry: Sendable {
    let lines: [[CLLocationCoordinate2D]]
    let distance: Double
    let gpx: String
    let trim: Int
    let routeType: String

    @concurrent static func prepare(_ document: HikingGPXDocument, trim: Int) async -> Self {
        Self(document: document, trim: trim)
    }

    init(document: HikingGPXDocument, trim: Int) {
        self.trim = trim
        let path = PublicationPath(document.tracks.map { $0.points.map(\.coordinate) })
        lines = path.cropped(start: trim, end: trim)
        let retained = PublicationPath(lines)
        distance = retained.length
        routeType = HikingQuickPublication.routeType(retained)
        var elevations = [String: Double]()
        for segment in document.tracks {
            for point in segment.points {
                if let elevation = point.validElevation, elevation.isFinite {
                    elevations["\(point.lat),\(point.lon)"] = elevation
                }
            }
        }
        var text = "<gpx version=\"1.1\" creator=\"Hiking\"><trk>"
        for line in lines {
            text += "<trkseg>"
            for point in line {
                text += "<trkpt lat=\"\(point.latitude)\" lon=\"\(point.longitude)\">"
                if let altitude = elevations["\(point.latitude),\(point.longitude)"] {
                    text += "<ele>\(altitude)</ele>"
                }
                text += "</trkpt>"
            }
            text += "</trkseg>"
        }
        gpx = text + "</trk></gpx>"
    }
}

@MainActor final class QuickRoutePublisher: ObservableObject {
    static let shared = QuickRoutePublisher()
    struct Key: Hashable {
        let owner: Int64
        let id: UUID
        var files: HikingRoutePublicationFiles {
            .init(accountID: owner, activityID: nil, libraryID: id)
        }
    }
    enum State: Equatable { case sending, uncertain, rejected, published }
    @Published private(set) var states = [Key: State]()

    func start(_ input: HikingRoutePublicationInput, key: Key, api: DestinationAPI) throws {
        guard api.accountID == key.owner, states[key] != .sending else { throw DestinationAPIError.signIn }
        let prior = try key.files.read()
        guard prior?.published == nil, prior?.submission == nil, prior?.quickKey == nil else {
            throw HikingGPXDocument.SourceError.unavailable
        }
        var draft = HikingRoutePublicationDraft()
        draft.input = input
        draft.quickKey = UUID()
        try key.files.write(draft)
        resume(key, api: api)
    }

    func resume(_ key: Key, api: DestinationAPI) {
        guard key.owner == api.accountID, states[key] != .sending,
              var draft = try? key.files.read(), let token = draft.quickKey,
              let destination = draft.input.destinationId else { return }
        states[key] = .sending
        Task {
            do {
                if draft.submission == nil {
                    let result = try await api.publicationPreview(input: draft.input, destinationID: destination,
                        published: nil, key: token)
                    guard result.waypoints.isEmpty, result.photos.isEmpty,
                          result.destinationId == UUID(uuidString: destination) else {
                        throw DestinationAPIError.http(422, "SCOPE_CHANGED")
                    }
                    draft.submission = .init(previewID: result.id, key: token)
                    try key.files.write(draft)
                }
                guard let submission = draft.submission else { return }
                let route = try await api.publishGPX(submission)
                draft.published = .init(routeID: route.id, versionID: route.versionId, versionNo: route.versionNo)
                draft.quickKey = nil
                draft.submission = nil
                try key.files.write(draft)
                if let id = UUID(uuidString: route.id) {
                    try? HikingRoutePublicationFiles(accountID: key.owner, activityID: nil, routeID: id).write(draft)
                }
                states[key] = .published
            } catch {
                // Ambiguous responses must retain the same preview and idempotency key.
                if case DestinationAPIError.http(let status, _) = error,
                   [400, 404, 410, 422].contains(status) {
                    draft.quickKey = nil
                    draft.submission = nil
                    do { try key.files.write(draft); states[key] = .rejected }
                    catch { states[key] = .uncertain }
                } else {
                    states[key] = .uncertain
                }
            }
        }
    }
}

struct QuickRoutePublication: View {
    let item: HikingGPXFiles.Entry
    let api: DestinationAPI
    let owner: Int64
    @Environment(\.dismiss) private var dismiss
    @State private var document: HikingGPXDocument?
    @State private var scope: PublicRouteGeometry?
    @State private var hideEnds = false
    @State private var selecting = false
    @State private var destination: HikingDestination?
    @State private var manual = false
    @State private var matches = [HikingDestinationCandidates.Match]()
    @State private var finding = false
    @State private var problem: String?
    @State private var title = ""

    private var trim: Int { hideEnds ? 500 : 0 }

    var body: some View {
        Form {
            if let scope, scope.trim == trim {
                Section {
                    PublicationMap(lines: scope.lines, interactive: true).id(hideEnds)
                        .frame(height: 260).listRowInsets(EdgeInsets())
                    TextField(L10n.ui("路线名称"), text: $title).font(.headline)
                    LabeledContent(L10n.ui("公开路程"), value: String(format: "%.2f km", scope.distance / 1000))
                    if let distance = item.summary?.distance, abs(distance - scope.distance) > 10 {
                        Text(String(format: L10n.ui("原记录 %.2f km，公开路程按图中轨迹计算。"), distance / 1000))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Toggle(L10n.ui("隐藏起终点各 500 米"), isOn: $hideEnds)
                    Button { selecting = true } label: {
                        LabeledContent(L10n.ui("所属地点"), value: destination?.name ?? (finding ? L10n.ui("正在识别") : L10n.ui("选择地点")))
                    }
                } footer: {
                    Text(L10n.ui("所有人都能查看并下载图中路线。原始文件、航点和活动时间不会公开。"))
                }
                if scope.lines.isEmpty { Text(L10n.ui("隐藏后没有可公开的路段，请关闭隐藏起终点。")) }
            } else if problem == nil { ProgressView(L10n.ui("正在准备公开范围")) }
            if title.unicodeScalars.count > 120 { Text(L10n.ui("路线名称最多 120 字")).foregroundStyle(.red) }
            if let problem { Text(problem).foregroundStyle(.secondary) }
        }
        .navigationTitle(L10n.ui("公开路线")).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("取消")) { dismiss() } } }
        .safeAreaInset(edge: .bottom) {
            Button(action: publish) {
                Text(destination == nil ? L10n.ui("选择所属地点") : L10n.ui("确认公开")).frame(maxWidth: .infinity, minHeight: 38)
            }.buttonStyle(.glassProminent).tint(Color.hikingPine).controlSize(.large).padding()
                .disabled(scope?.trim != trim || scope?.lines.isEmpty != false ||
                          title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title.unicodeScalars.count > 120)
        }
        .sheet(isPresented: $selecting) {
            HikingPublicationDestinationPicker(api: api, selectedID: destination?.id, matches: matches,
                segments: HikingGeometry.preview(scope?.lines ?? []).lines) { place in
                destination = place
                manual = true
                selecting = false
            }
        }
        .task(id: hideEnds) {
            do {
                if document == nil {
                    title = String(item.name.unicodeScalars.prefix(120))
                    let files = HikingGPXFiles.library(owner: owner)
                    let source = try await HikingGPXFiles.open(files.original(item), entry: item)
                    document = try await source.document.normalized(system: item.system, routesOnly: source.document.tracks.isEmpty)
                }
                guard let document, !Task.isCancelled else { return }
                let prepared = await PublicRouteGeometry.prepare(document, trim: trim)
                guard !Task.isCancelled, trim == prepared.trim else { return }
                scope = prepared
                matches = []
                if !manual { destination = nil }
                guard let scope, !scope.lines.isEmpty else { return }
                finding = true
                let candidates = try? await api.candidates(segments: HikingGeometry.preview(scope.lines).lines)
                guard !Task.isCancelled else { return }
                finding = false
                matches = candidates?.items ?? []
                if !manual {
                    destination = matches.first { $0.id == candidates?.suggestedDestinationId }?.destination
                    if destination == nil, matches.count == 1, matches[0].startHit && matches[0].endHit {
                        destination = matches[0].destination
                    }
                }
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }

    private func publish() {
        guard let destination else { selecting = true; return }
        guard let scope, scope.trim == trim, !scope.lines.isEmpty else { return }
        var input = HikingRoutePublicationInput()
        input.title = title
        input.destinationId = destination.id
        input.destinationName = destination.name
        input.destinationRevision = destination.revision
        input.routeType = scope.routeType
        let effort = scope.distance / 1000 + max(0, item.summary?.ascent ?? 0) / 100
        input.difficulty = HikingQuickPublication.difficulty(effort: effort).rawValue
        input.gpx = scope.gpx
        input.includeGPXWaypoints = false
        do {
            try QuickRoutePublisher.shared.start(input, key: .init(owner: owner, id: item.id), api: api)
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}
