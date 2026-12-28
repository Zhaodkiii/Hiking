import SwiftUI

struct HikingPlanRegions {
    // Available immediately for cached places and older servers that return raw codes.
    private var names = [
        "CN-HN-CS": L10n.ui("湖南 · 长沙"), "CN-BJ-BJ": L10n.ui("北京"), "CN-TJ-TJ": L10n.ui("天津"),
        "CN-AH-HF": L10n.ui("安徽 · 合肥"), "CN-AH-TC": L10n.ui("安徽 · 天长"), "CN-FJ-FZ": L10n.ui("福建 · 福州"),
        "CN-JX-PX": L10n.ui("江西 · 萍乡"), "3603": L10n.ui("江西 · 萍乡"), "CN-SD-QD": L10n.ui("山东 · 青岛"),
        "CN-JX": L10n.ui("江西"), "CN-YN-DQ": L10n.ui("云南 · 迪庆 · 德钦")
    ]

    func label(_ code: String) -> String? {
        let key = code.trimmingCharacters(in: .whitespacesAndNewlines)
        return names[key.uppercased()] ?? (Self.isChinese(key) ? key : nil)
    }

    private static func isChinese(_ value: String) -> Bool {
        value.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) }
    }

    @MainActor
    static func load(_ api: DestinationAPI) async -> Self {
        var result = Self()
        var cursor: String?
        repeat {
            guard !Task.isCancelled, let page = try? await api.regions(cursor: cursor) else { break }
            for item in page.items where !item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let key = item.regionCode.uppercased()
                if result.names[key] == nil || isChinese(item.name) == L10n.usesChinese { result.names[key] = item.name }
            }
            if page.nextCursor == cursor { break }
            cursor = page.nextCursor
        } while cursor != nil
        return result
    }
}

struct HikingPlanPlaceCard: View {
    enum Mode { case choice(Bool), editor }
    let place: HikingDestination?
    let name: String?
    let region: String?
    let mode: Mode

    private var illustration: String? {
        switch name {
        case "洋湖湿地", "洋湖国家湿地公园": "TeamYanghu"
        case "武功山": "TeamMountain"
        default: nil
        }
    }

    private var photo: URL? {
        if let first = place?.galleryPhotos.first { return first }
        guard let raw = place?.coverPhotoUrl, let url = URL(string: raw),
              url.scheme?.lowercased() == "https" else { return nil }
        return url
    }

    private var pin: some View {
        Image(systemName: "mappin")
            .font(.title2.weight(.medium))
            .foregroundStyle(HikingHomeColor.ink)
            .frame(width: 44, height: 44)
            .background(HikingHomeColor.moss, in: .rect(cornerRadius: 13))
    }

    @ViewBuilder private var thumbnail: some View {
        if let illustration {
            Image(illustration).resizable().scaledToFit()
        } else if let photo {
            DestinationPhotoImage(url: photo, pixels: 256) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill().frame(width: 72, height: 52)
                        .clipShape(.rect(cornerRadius: 12))
                } else { pin }
            }
        } else { pin }
    }

    var body: some View {
        HStack(spacing: 12) {
            thumbnail.frame(width: 72, height: 52).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(name ?? L10n.ui("选择目的地")).font(.headline)
                    .foregroundStyle(HikingHomeColor.ink)
                if let region {
                    Text(region).font(.subheadline).foregroundStyle(HikingHomeColor.muted)
                }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            switch mode {
            case .choice(let selected):
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(selected ? HikingHomeColor.ink : HikingHomeColor.muted.opacity(0.65))
                    .accessibilityHidden(true)
            case .editor:
                if name != nil {
                    HStack(spacing: 5) {
                        Text(L10n.ui("更换"))
                        Image(systemName: "chevron.right").font(.caption2).accessibilityHidden(true)
                    }
                    .font(.subheadline.weight(.medium))
                    .fixedSize()
                    .foregroundStyle(HikingHomeColor.ink)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(HikingHomeColor.moss, in: Capsule())
                } else {
                    Image(systemName: "chevron.right").foregroundStyle(HikingHomeColor.muted)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 80)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}


struct HikingPlanDestinationPicker: View {
    let api: DestinationAPI
    let selectedID: String?
    let onSelect: (HikingDestination) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var regions = HikingPlanRegions()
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
                        HikingPlanPlaceCard(place: destination, name: destination.name,
                                            region: regions.label(destination.regionCode),
                                            mode: .choice(destination.id == selectedID))
                            .padding(.horizontal, 16)
                            .background(HikingHomeColor.surface, in: .rect(cornerRadius: 20))
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .accessibilityAddTraits(destination.id == selectedID ? .isSelected : [])
                }
                if loading { ProgressView(L10n.ui("正在查找目的地…")) }
                else if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button(L10n.ui("重试")) { Task { await load() } }
                } else if destinations.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else if let cursor {
                    Button(L10n.ui("加载更多")) { Task { await load(cursor: cursor) } }
                }
            }
            .listStyle(.plain)
            .task(id: api.baseURL) {
                regions = await HikingPlanRegions.load(api)
            }
            .scrollContentBackground(.hidden)
            .background(HikingHomeColor.paper)
            .tint(HikingHomeColor.ink)
            .navigationTitle(L10n.ui("选择目的地"))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: L10n.ui("名称、别名或地区"))
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("取消")) { dismiss() } } }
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
                if loading { ProgressView(L10n.ui("正在获取可选线路…")) }
                else if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button(L10n.ui("重试")) { Task { await load() } }
                } else if routes.isEmpty {
                    ContentUnavailableView(L10n.ui("暂无可选线路"), systemImage: "map",
                                           description: Text(L10n.ui("可先保存草稿，或选择其他目的地。")))
                } else if let cursor {
                    Button(L10n.ui("加载更多")) { Task { await load(cursor: cursor) } }
                }
            }
            .scrollContentBackground(.hidden)
            .background(HikingHomeColor.paper)
            .tint(HikingHomeColor.ink)
            .navigationTitle(L10n.ui("选择线路版本"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("取消")) { dismiss() } } }
            .task { await load() }
        }
    }

    private func routeLabel(_ route: HikingPublishedRoute) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(route.title).font(.headline)
            Text(L10n.ui("第 {1} 版 · {2} · {3} km", "\(route.versionNo)", "\(route.difficultyTitle)", (route.distanceM / 1_000).formatted(.number.precision(.fractionLength(1)))))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if route.versionId == selectedVersionID { Label(L10n.ui("已选线路"), systemImage: "checkmark") }
        }
        .frame(minHeight: 44)
    }

    private func preview(_ route: HikingPublishedRoute) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let geometry = route.geometry {
                    HikingDestinationMapPreview(geometry: nil, line: geometry)
                        .accessibilityLabel(L10n.ui("线路地图"))
                }
                routeLabel(route)
                if let type = route.routeType {
                    LabeledContent(L10n.ui("线路形式"), value: ["loop": L10n.ui("环线"), "out_and_back": L10n.ui("往返"), "point_to_point": L10n.ui("穿越")][type] ?? type)
                }
                if let ascent = route.ascentM {
                    LabeledContent(L10n.ui("累计爬升"), value: L10n.ui("{1} 米", "\(Int(ascent))"))
                } else {
                    LabeledContent(L10n.ui("累计爬升"), value: L10n.ui("暂无资料"))
                }
                if let minutes = route.estimatedDurationS.map({ $0 / 60 }) {
                    LabeledContent(L10n.ui("预计用时"), value: L10n.ui("{1} 分钟", "\(minutes)"))
                } else {
                    LabeledContent(L10n.ui("预计用时"), value: L10n.ui("暂无资料"))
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
                Text(L10n.ui("选用第 {1} 版", "\(route.versionNo)")).frame(maxWidth: .infinity, minHeight: 44)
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
