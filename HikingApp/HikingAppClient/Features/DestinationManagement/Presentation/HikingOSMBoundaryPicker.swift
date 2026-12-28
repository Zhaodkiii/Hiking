import SwiftUI

struct HikingOSMArea: Decodable, Identifiable {
    let id, name, kind, address, date, sourceRef: String
    let areaKm2, centerLon, centerLat: Double
    let points: Int
    let geometry: HikingGeometry

    func applying(to original: HikingDestinationFields, retainCenter: Bool) -> HikingDestinationFields {
        var next = original
        if next.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { next.name = name }
        if !retainCenter || original.center == nil {
            next.centerLon = centerLon
            next.centerLat = centerLat
        }
        next.geometry = geometry
        next.sourceKind = "osm"
        next.sourceRef = sourceRef
        next.quality = "approximate"
        return next
    }
}

private struct OSMResults: Decodable { let items: [HikingOSMArea] }

extension DestinationAPI {
    func osmBoundaries(_ query: String, online: Bool) async throws -> [HikingOSMArea] {
        let response: OSMResults = try await send("destinations/boundary-search/", method: "GET",
            query: ["q": query, "online": online ? "true" : "false"], body: nil as String?, admin: true)
        return response.items
    }
}

struct OSMCredit: View {
    var body: some View {
        Link("© OpenStreetMap contributors", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
            .font(.caption)
    }
}

struct HikingOSMBoundaryPicker: View {
    let api: DestinationAPI
    let original: HikingDestinationFields
    let apply: (HikingDestinationFields) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var results: [HikingOSMArea] = []
    @State private var busy = false
    @State private var searched = false
    @State private var online = false
    @State private var error: String?
    @State private var started = false
    private var query: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField(L10n.ui("地名，例如大蜀山"), text: $text)
                            .submitLabel(.search).onSubmit { Task { await search(false) } }
                            .onChange(of: text) { _, _ in
                                if !busy { results = []; searched = false; error = nil }
                            }
                        Button(L10n.ui("搜索")) { Task { await search(false) } }
                            .buttonStyle(.borderedProminent).disabled(query.count < 2)
                    }
                } footer: {
                    Text(L10n.ui("输入至少两个字，优先查询服务器已导入的地图数据。"))
                }.disabled(busy)
                if busy {
                    ProgressView(online ? L10n.ui("正在在线查找范围…") : L10n.ui("正在匹配本地范围…"))
                } else if let error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                } else if searched && results.isEmpty {
                    ContentUnavailableView(L10n.ui("没有找到可用边界"), systemImage: "map",
                        description: Text(L10n.ui("试试公园全名或去掉城市名。只有定位点的地点需要手绘范围。")))
                } else if !results.isEmpty {
                    Section(online ? L10n.ui("在线结果 · 选择预览") : L10n.ui("本地结果 · 选择预览")) {
                        ForEach(results) { area in
                            NavigationLink {
                                OSMPreview(area: area, original: original, apply: apply)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(area.name).font(.headline)
                                    Text(L10n.ui("{1} · 约 {2} km² · {3}", "\(area.kind)", "\(area.areaKm2.formatted())", "\(area.address)"))
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }.padding(.vertical, 4)
                            }
                        }
                    }
                }
                Section {
                    Button(L10n.ui("在线查找范围"), systemImage: "globe.asia.australia") {
                        Task { await search(true) }
                    }.disabled(busy || query.count < 2)
                } footer: {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.ui("点击后，服务器会将输入的地名发送到 Nominatim 搜索中国境内的范围。不会发送设备位置。"))
                        OSMCredit()
                    }
                }
            }
            .navigationTitle(L10n.ui("获取地点范围"))
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("取消")) { dismiss() } } }
            .task {
                guard !started else { return }
                started = true
                text = original.name
                await search(false)
            }
        }
    }

    private func search(_ useNetwork: Bool) async {
        guard !busy, query.count >= 2 else { return }
        busy = true
        online = useNetwork
        error = nil
        results = []
        defer { busy = false }
        do {
            results = try await api.osmBoundaries(query, online: useNetwork)
            searched = true
        } catch { self.error = error.localizedDescription }
    }
}

private struct OSMPreview: View {
    let area: HikingOSMArea
    let original: HikingDestinationFields
    let apply: (HikingDestinationFields) -> Void
    @State private var compare = false
    @State private var retain = false
    @State private var fit = UUID()
    @State private var edit = false
    private var proposal: HikingDestinationFields { area.applying(to: original, retainCenter: retain) }

    var body: some View {
        HikingDestinationMap(boundary: area.geometry, comparison: compare ? original.geometry : nil,
                             center: proposal.center, fitRequest: fit)
            .navigationTitle(area.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button(L10n.ui("查看全范围"), systemImage: "viewfinder") { fit = UUID() }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.ui("{1} · 约 {2} km² · {3} 个坐标", "\(area.kind)", "\(area.areaKm2.formatted())", "\(area.points)")).font(.headline)
                    Text(area.address).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    if original.geometry != nil {
                        Toggle(L10n.ui("对比当前范围（橙色）"), isOn: $compare)
                            .onChange(of: compare) { _, _ in fit = UUID() }
                    }
                    if original.center != nil { Toggle(L10n.ui("保留原展示中心"), isOn: $retain) }
                    Text(L10n.ui("青色为候选范围。采用后仅更新编辑内容，核实前按估算处理。"))
                        .font(.footnote).foregroundStyle(.secondary)
                    HStack {
                        OSMCredit()
                        Spacer()
                        if let url = URL(string: area.sourceRef) {
                            Link(area.date.isEmpty ? L10n.ui("查看来源") : area.date, destination: url).font(.caption)
                        }
                    }
                    HStack {
                        Button(L10n.ui("手动微调")) { edit = true }.buttonStyle(.bordered)
                        Button { apply(proposal) } label: { Text(L10n.ui("采用范围")).frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent)
                    }.controlSize(.large)
                }.padding().background(.regularMaterial)
            }
            .fullScreenCover(isPresented: $edit) {
                HikingBoundaryEditor(fields: proposal, onSave: apply)
            }
    }
}
