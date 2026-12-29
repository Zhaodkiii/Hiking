import MapKit
import SwiftUI

/// A map query is explicit. No location request or background map search is needed.
struct ChatRoomDiscovery: View {
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.hikingPlanningActions) private var planning
    @State private var camera: MapCameraPosition = .region(.init(
        center: .init(latitude: 27.47, longitude: 114.155), span: .init(latitudeDelta: 0.22, longitudeDelta: 0.22)))
    @State private var viewport: MKCoordinateRegion?
    @State private var text = ""
    @State private var results: [ChatDiscovery] = []
    @State private var lastQuery: [String: String] = [:]
    @State private var next: String?
    @State private var loading = false
    @Environment(\.appFeedback) private var feedback
    @State private var request = UUID()
    @State private var pending: ChatDiscovery?
    @State private var selected: ChatDiscovery?
    @State private var moved = false

    var body: some View {
        VStack(spacing: 0) {
            Map(position: $camera) {}
                .onMapCameraChange(frequency: .onEnd) { context in
                    viewport = context.region
                    if lastQuery["bbox"] != nil {
                        request = UUID()
                        loading = false
                        moved = true
                    }
                }
                .overlay(alignment: .bottom) {
                    Button(L10n.ui("搜索这片区域"), systemImage: "viewfinder") {
                        guard let viewport, let box = Self.bounds(viewport) else {
                            feedback.warning(L10n.ui("请放大地图后再搜索，或直接输入地点名称。"), source: "chat.discovery")
                            return
                        }
                        text = ""
                        search(["bbox": box])
                    }
                    .buttonStyle(.borderedProminent).padding(12)
                }
                .frame(minHeight: 150, maxHeight: 280)
            List {
                if loading && results.isEmpty { ProgressView(L10n.ui("正在查找聊天室")) }
                if moved {
                    Text(L10n.ui("地图范围已变化，请重新搜索。")).foregroundStyle(.secondary)
                } else if !loading && results.isEmpty {
                    Text(lastQuery.isEmpty ? L10n.ui("输入地点名称，或移动地图后搜索可见区域。") : L10n.ui("未找到可进入的地点聊天室。"))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(results) { item in
                        Button {
                            if runtime.destinationAPI.accountID == nil {
                                pending = item
                                planning.signIn()
                            } else { selected = item }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(item.title).font(.headline)
                                    if item.match == "touch" || item.match == "center" {
                                        Text(item.match == "touch" ? L10n.ui("与视野边缘相接") : L10n.ui("仅中心点位于视野内"))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Text(item.preview?.latestVisibleMessage ?? item.region)
                                        .lineLimit(1).font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if item.state == "read_only" { Text(L10n.ui("只读")).font(.caption) }
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                        }.foregroundStyle(.primary)
                    }
                    if let next {
                        Button(L10n.ui("加载更多")) { search(lastQuery, cursor: next) }.disabled(loading)
                    }
                }
            }
        }
        .navigationTitle(L10n.ui("寻找地点聊天室"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $text, prompt: L10n.ui("输入地点名称"))
        .onSubmit(of: .search) {
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { search(["q": name]) }
        }
        .onDisappear { request = UUID(); loading = false }
        .onChange(of: runtime.destinationAPI.accountID) { _, account in
            if account != nil, let pending { selected = pending; self.pending = nil }
        }
        .navigationDestination(item: $selected) { item in
            HikingChatConversation(roomID: item.roomId, startOnMap: true)
        }
    }

    static func bounds(_ region: MKCoordinateRegion) -> String? {
        let c = region.center, d = region.span
        let west = c.longitude - d.longitudeDelta/2, east = c.longitude + d.longitudeDelta/2
        let south = c.latitude - d.latitudeDelta/2, north = c.latitude + d.latitudeDelta/2
        guard d.longitudeDelta <= 2, d.latitudeDelta <= 2,
              -180 <= west, west < east, east <= 180, -90 <= south, south < north, north <= 90 else { return nil }
        return [west, south, east, north].map { String($0) }.joined(separator: ",")
    }

    private func search(_ query: [String: String], cursor: String? = nil) {
        let id = UUID()
        request = id
        moved = false
        loading = true
        lastQuery = query
        if cursor == nil { results = []; next = nil }
        let api = runtime.destinationAPI
        Task {
            defer { if request == id { loading = false } }
            do {
                var terms = query
                terms["cursor"] = cursor
                let prior = cursor == nil ? [] : results
                func show(_ page: ChatDiscoveryPage) {
                    guard request == id, api.accountID == runtime.destinationAPI.accountID else { return }
                    var ids = Set(prior.map(\.roomId))
                    results = prior + page.items.filter { ids.insert($0.roomId).inserted }
                    next = page.nextCursor == cursor ? nil : page.nextCursor
                }
                let page = try await api.discoverRooms(terms, preview: show)
                show(page)
            } catch { if request == id, !Task.isCancelled { feedback.error(error.localizedDescription, source: "chat.discovery") } }
        }
    }
}
