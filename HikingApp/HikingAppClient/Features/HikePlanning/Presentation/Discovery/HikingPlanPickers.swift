import SwiftUI

struct HikingPlanDestinationPicker: View {
    let api: DestinationAPI
    let selectedID: String?
    let onSelect: (HikingDestination) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var destinations: [HikingDestination] = []
    @State private var cursor: String?
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                ForEach(destinations) { destination in
                    Button {
                        onSelect(destination)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "mountain.2.fill")
                                .font(.headline)
                                .foregroundStyle(HikingHomeColor.ink)
                                .frame(width: 40, height: 40)
                                .background(HikingHomeColor.moss, in: .rect(cornerRadius: 11))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(destination.name).font(.headline)
                                Text(destination.regionCode).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if destination.id == selectedID { Image(systemName: "checkmark") }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(destination.id == selectedID ? .isSelected : [])
                }
                if loading { ProgressView("正在查找目的地…") }
                else if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button("重试") { Task { await load() } }
                } else if destinations.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else if let cursor {
                    Button("加载更多") { Task { await load(cursor: cursor) } }
                }
            }
            .scrollContentBackground(.hidden)
            .background(HikingHomeColor.paper)
            .tint(HikingHomeColor.ink)
            .navigationTitle("选择目的地")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "名称、别名或地区")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .task(id: query) {
                do {
                    if !query.isEmpty { try await Task.sleep(for: .milliseconds(250)) }
                    await load()
                } catch {}
            }
        }
    }

    private func load(cursor next: String? = nil) async {
        let keyword = query
        loading = true
        error = nil
        if next == nil { destinations = [] }
        do {
            let page = try await api.destinations(query: keyword, cursor: next)
            guard !Task.isCancelled, query == keyword else { return }
            destinations += page.items
            cursor = page.nextCursor
        } catch {
            guard !Task.isCancelled, query == keyword else { return }
            self.error = error.localizedDescription
        }
        loading = false
    }
}

struct HikingPlanRoutePicker: View {
    let api: DestinationAPI
    let destinationID: String
    let selectedVersionID: String?
    let onSelect: (HikingPublishedRoute) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var routes: [HikingPublishedRoute] = []
    @State private var cursor: String?
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                ForEach(routes) { route in
                    NavigationLink {
                        preview(route)
                    } label: {
                        routeLabel(route)
                    }
                }
                if loading { ProgressView("正在获取可选线路…") }
                else if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button("重试") { Task { await load() } }
                } else if routes.isEmpty {
                    ContentUnavailableView("暂无可选线路", systemImage: "map",
                                           description: Text("可先保存草稿，或选择其他目的地。"))
                } else if let cursor {
                    Button("加载更多") { Task { await load(cursor: cursor) } }
                }
            }
            .scrollContentBackground(.hidden)
            .background(HikingHomeColor.paper)
            .tint(HikingHomeColor.ink)
            .navigationTitle("选择线路版本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .task { await load() }
        }
    }

    private func routeLabel(_ route: HikingPublishedRoute) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(route.title).font(.headline)
            Text("第 \(route.versionNo) 版 · \(route.difficultyTitle) · \(route.distanceM / 1_000, format: .number.precision(.fractionLength(1))) km")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if route.versionId == selectedVersionID { Label("已选线路", systemImage: "checkmark") }
        }
        .frame(minHeight: 44)
    }

    private func preview(_ route: HikingPublishedRoute) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let geometry = route.geometry {
                    HikingDestinationMapPreview(geometry: nil, line: geometry)
                        .accessibilityLabel("线路地图")
                }
                routeLabel(route)
                if let type = route.routeType {
                    LabeledContent("线路形式", value: ["loop": "环线", "out_and_back": "往返", "point_to_point": "穿越"][type] ?? type)
                }
                if let ascent = route.ascentM {
                    LabeledContent("累计爬升", value: "\(Int(ascent)) 米")
                } else {
                    LabeledContent("累计爬升", value: "暂无资料")
                }
                if let minutes = route.estimatedDurationS.map({ $0 / 60 }) {
                    LabeledContent("预计用时", value: "\(minutes) 分钟")
                } else {
                    LabeledContent("预计用时", value: "暂无资料")
                }
                if let description = route.description, !description.isEmpty {
                    Text(description).foregroundStyle(.secondary)
                }
            }
            .padding()
        }
        .background(HikingHomeColor.paper)
        .navigationTitle(route.title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Button {
                onSelect(route)
                dismiss()
            } label: {
                Text("选用第 \(route.versionNo) 版").frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(HikingHomeColor.pine)
            .foregroundStyle(HikingHomeColor.cream)
            .buttonBorderShape(.capsule)
            .padding(.horizontal)
            .padding(.vertical, 6)
            .background(.bar)
        }
    }

    private func load(cursor next: String? = nil) async {
        loading = true
        error = nil
        if next == nil { routes = [] }
        do {
            let page = try await api.planningRoutes(destinationID: destinationID, cursor: next)
            guard !Task.isCancelled else { return }
            routes += page.items.filter { $0.coverage == "complete" && $0.demo != true }
            cursor = page.nextCursor
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        loading = false
    }
}
