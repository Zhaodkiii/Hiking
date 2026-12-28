import SwiftUI

enum PlaceRelation: String, CaseIterable {
    case all, start, via, end
    var title: String {
        switch self {
        case .all: L10n.ui("全部")
        case .start: L10n.ui("从这里出发")
        case .via: L10n.ui("途经这里")
        case .end: L10n.ui("到达这里")
        }
    }
}

struct PlaceRelationPicker: View {
    @Binding var selection: PlaceRelation
    var body: some View {
        Picker(L10n.ui("与地点的关系"), selection: $selection) {
            ForEach(PlaceRelation.allCases, id: \.self) { Text($0.title).tag($0) }
        }.pickerStyle(.segmented)
    }
}

nonisolated struct HikingPlaceMatch: Codable, Sendable {
    let primary: Bool
    let startHit: Bool
    let endHit: Bool
    let via: Bool
    let insideM: Double

    var labels: String {
        [primary ? L10n.ui("主要地点") : nil, startHit ? L10n.ui("起点") : nil, via ? L10n.ui("途经") : nil, endHit ? L10n.ui("终点") : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }
    var summary: String {
        guard insideM > 0 else { return labels }
        let distance = insideM < 1000 ? String(format: "%.0f m", insideM) : String(format: "%.2f km", insideM / 1000)
        return labels + L10n.ui("　区域内约 ") + distance
    }
}

struct HikingPlaceActivity: Decodable, Identifiable {
    let activityId: String
    let destinationId: String
    let name: String
    let startedAt: String?
    let distanceM: Double
    let ascentM: Double
    let placeMatch: HikingPlaceMatch
    var id: String { activityId + "/" + destinationId }

    var dateLabel: String {
        guard let startedAt else { return L10n.ui("活动记录") }
        let parser = ISO8601DateFormatter()
        let whole = parser.date(from: startedAt)
        parser.formatOptions.insert(.withFractionalSeconds)
        return (whole ?? parser.date(from: startedAt))?.formatted(date: .numeric, time: .shortened) ?? L10n.ui("活动记录")
    }
}

extension DestinationAPI {
    func placeActivities(destination: String? = nil, activity: String? = nil, relation: PlaceRelation = .all,
                         cursor: String? = nil) async throws -> HikingPage<HikingPlaceActivity> {
        try await send("me/place-activities/", method: "GET", query: [
            "destination_id": destination, "activity_id": activity, "relation": relation.rawValue,
            "cursor": cursor, "limit": activity == nil ? "5" : "100"
        ], body: nil as String?, authenticated: true)
    }
}

extension EnvironmentValues {
    @Entry var placeOpenRecording: @MainActor () -> Void = {}
}

struct HikingPlaceActivities: View {
    let api: DestinationAPI
    let destination: String
    let relation: PlaceRelation
    @State private var rows: [HikingPlaceActivity] = []
    @State private var cursor: String?
    @State private var error: String?
    @State private var loading = true
    @State private var request = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.ui("我的活动")).font(.headline)
                Spacer()
                Label(L10n.ui("仅自己可见"), systemImage: "lock").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(rows) { row in
                NavigationLink {
                    LinkedActivityDetail(item: row, owner: api.accountID)
                } label: {
                    HStack(spacing: 12) {
                        ActivityPreview(item: row, owner: api.accountID)
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(row.dateLabel).font(.subheadline.weight(.medium))
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                            Text(String(format: "%.2f km　↑ %.0f m", row.distanceM / 1000, row.ascentM))
                                .font(.subheadline).foregroundStyle(.secondary)
                            Text(row.placeMatch.summary).font(.footnote.weight(.medium)).foregroundStyle(.tint)
                        }
                    }.padding(14).background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 14))
                }.buttonStyle(.plain)
            }
            if loading {
                ProgressView()
            } else if let error {
                Text(error).font(.footnote).foregroundStyle(.secondary)
                Button(L10n.ui("重新加载")) { Task { await load(more: cursor != nil) } }
            } else if cursor != nil {
                Button(L10n.ui("更多活动")) { Task { await load(more: true) } }
            } else if rows.isEmpty {
                Text(L10n.ui("暂无匹配的已同步活动")).font(.footnote).foregroundStyle(.secondary)
            }
        }.padding(.horizontal, 18).padding(.vertical, rows.isEmpty && !loading && error == nil ? 0:12)
        .frame(height:rows.isEmpty && !loading && error == nil ? 0:nil).clipped().accessibilityHidden(rows.isEmpty && !loading && error == nil)
        .task { await load(more: false) }
        .onDisappear { request = UUID() }
    }

    private func load(more: Bool) async {
        let id = UUID()
        request = id
        loading = true
        error = nil
        defer { if request == id { loading = false } }
        do {
            let page = try await api.placeActivities(destination: destination, relation: relation, cursor: more ? cursor : nil)
            guard request == id, !Task.isCancelled else { return }
            rows = more ? rows + page.items : page.items
            cursor = page.nextCursor
        } catch {
            if request == id && !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct LinkedActivityDetail: View {
    let item: HikingPlaceActivity
    let owner: Int64?
    @EnvironmentObject private var session: HikingRecordingSession
    @Environment(\.placeOpenRecording) private var openRecording
    @Environment(\.destinationAPI) private var api
    @State private var record: HikingSavedRecord?
    @State private var loaded = false

    var body: some View {
        Group {
            if owner == nil || api?.accountID != owner {
                ContentUnavailableView(L10n.ui("账号已切换"), systemImage: "lock")
            } else if let record {
                HikingSavedActivityView(session: session, record: record, onOpenRecording: openRecording)
            } else if loaded {
                ContentUnavailableView(L10n.ui("本机暂无这条记录"), systemImage: "icloud.and.arrow.down",
                    description: Text(L10n.ui("请在徒步记录中同步活动后再查看完整轨迹。")))
            } else {
                ProgressView()
            }
        }
        .task {
            defer { loaded = true }
            guard let owner, let store = session.store, store.isCloudVisible(to: owner) else { return }
            record = try? store.records(matching: item.activityId).first
        }
    }
}

private struct ActivityPreview: View {
    let item: HikingPlaceActivity
    let owner: Int64?
    @EnvironmentObject private var session: HikingRecordingSession
    @State private var geometry: HikingGeometry?

    var body: some View {
        HikingTrailThumbnail(geometry: geometry)
            .task(id: item.id) {
                guard let owner, let store = session.store, store.isCloudVisible(to: owner),
                      let record = try? store.records(matching: item.activityId).first else { return }
                geometry = .preview(session.segments(for: record))
            }
    }
}
