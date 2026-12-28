import SwiftUI

@MainActor @Observable
final class DestinationManagementControls {
    var query = ""
    var region = ""
    var status = ""
    var boundary = ""
    var showFilters = false
    var activeFilters: Int { [region, status, boundary].filter { !$0.isEmpty }.count }
}

struct DestinationManagementToolbar: ToolbarContent {
    let api: DestinationAPI
    let capabilities: [String]
    let controls: DestinationManagementControls

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                controls.showFilters = true
            } label: {
                Image(systemName: controls.activeFilters > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            }.accessibilityLabel(L10n.ui("筛选目的地")).accessibilityValue(L10n.ui("已选 {1} 项", "\(controls.activeFilters)"))
            if capabilities.contains("edit") {
                NavigationLink {
                    HikingDestinationManageDetail(api: api, initial: nil, capabilities: capabilities)
                } label: { Label(L10n.ui("新增目的地"), systemImage: "plus") }
            }
        }
    }
}

struct HikingDestinationManagementView: View {
    let api: DestinationAPI
    let capabilities: [String]
    @Bindable var controls: DestinationManagementControls
    private var query: String { controls.query }
    private var region: String { controls.region }
    private var status: String { controls.status }
    private var boundary: String { controls.boundary }
    @State private var items: [HikingDestination] = []
    @State private var cursor: String?
    @State private var loading = false
    @State private var error: String?
    private var activeFilters: Int { controls.activeFilters }
    private var filter: [String] { [query, region, status, boundary] }

    var body: some View {
        List {
            if let error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.secondary) }
            ForEach(items) { destination in
                NavigationLink {
                    HikingDestinationManageDetail(api: api, initial: destination, capabilities: capabilities)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(destination.name).font(.headline)
                        Text(L10n.ui("{1} · {2} · {3} 条已归属", "\(destination.regionCode)", "\(destination.stateTitle)", "\(destination.publishedRouteCount)"))
                            .font(.subheadline).foregroundStyle(.secondary)
                        if let reviewCount = destination.reviewCount, reviewCount > 0 {
                            Text(L10n.ui("{1} 条需复核", "\(reviewCount)")).font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
            }
            if let cursor { Button(L10n.ui("加载更多")) { Task { await load(cursor) } }.disabled(loading) }
            if loading { ProgressView().frame(maxWidth: .infinity) }
            if !loading && items.isEmpty && error == nil {
                if query.isEmpty && activeFilters == 0 {
                    ContentUnavailableView {
                        Label(L10n.ui("还没有目的地"), systemImage: "mountain.2")
                    } actions: {
                        if capabilities.contains("edit") {
                            NavigationLink(L10n.ui("创建第一个地点")) {
                                HikingDestinationManageDetail(api: api, initial: nil, capabilities: capabilities)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                } else {
                    ContentUnavailableView(L10n.ui("没有匹配的目的地"), systemImage: "magnifyingglass",
                                           description: Text(L10n.ui("试试其他名称或筛选条件。")))
                }
            }
        }
        .sheet(isPresented: $controls.showFilters) {
            NavigationStack {
                Form {
                    Section(L10n.ui("筛选条件")) {
                        TextField(L10n.ui("地区代码"), text: $controls.region).autocorrectionDisabled()
                        Picker(L10n.ui("公开状态"), selection: $controls.status) {
                            Text(L10n.ui("全部")).tag("")
                            Text(L10n.ui("草稿")).tag("draft")
                            Text(L10n.ui("公开")).tag("published")
                            Text(L10n.ui("隐藏")).tag("hidden")
                        }
                        Picker(L10n.ui("地图范围"), selection: $controls.boundary) {
                            Text(L10n.ui("全部")).tag("")
                            Text(L10n.ui("有范围")).tag("yes")
                            Text(L10n.ui("无范围")).tag("no")
                        }
                    }
                    Button(L10n.ui("重置筛选")) { controls.region = ""; controls.status = ""; controls.boundary = "" }.disabled(activeFilters == 0)
                }
                .navigationTitle(L10n.ui("筛选目的地"))
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.ui("完成")) { controls.showFilters = false } } }
            }.presentationDetents([.medium, .large])
        }
        .task(id: filter) {
            do { try await Task.sleep(for: .milliseconds(280)) } catch { return }
            await load(nil)
        }
        .refreshable { await load(nil) }
    }

    private func load(_ offset: String?) async {
        let filters = filter
        loading = true
        error = nil
        do {
            let result = try await api.manageDestinations(query: query, region: region, status: status,
                                                           hasBoundary: boundary.isEmpty ? nil : boundary == "yes",
                                                           cursor: offset)
            try Task.checkCancellation()
            guard filters == filter else { return }
            items = offset == nil ? result.items : items + result.items
            cursor = result.nextCursor
            loading = false
        } catch {
            guard !Task.isCancelled, filters == filter else { return }
            self.error = error.localizedDescription
            loading = false
        }
    }
}

private struct HikingDestinationManageDetail: View {
    let api: DestinationAPI
    let initial: HikingDestination?
    let capabilities: [String]
    @State private var record: HikingDestination?
    @State private var fields = HikingDestinationFields()
    @State private var baseline = HikingDestinationFields()
    @State private var aliases = ""
    @State private var importingOSM = false
    private var osmAction: some View {
        Button(L10n.ui("从 OpenStreetMap 获取范围"), systemImage: "globe.asia.australia") { importingOSM = true }
            .disabled(busy || !loaded)
    }
    @State private var managingMap = false
    @State private var invalidEdges: [Int] = []
    @State private var geometryError: String?
    @State private var busy = false
    @State private var loaded = false
    @State private var error: String?
    @State private var message: String?
    @State private var preview: HikingBoundaryPreview?
    @State private var draftsDiffer = false
    @State private var changingVisibility = false
    @State private var duplicates: [HikingDestination] = []
    @State private var editingInfo = false
    @State private var regions: [HikingRegion] = []
    @State private var regionListLoaded = false
    @State private var enteringRegion = false

    private var selectedRegion: HikingRegion? { regions.first { $0.regionCode == fields.regionCode } }

    private var workspace: Bool { record?.status == "published" && !editingInfo && !changes && record?.draft == nil }
    private var regionValid: Bool {
        fields.regionCode.trimmingCharacters(in: .whitespacesAndNewlines)
            .range(of: #"^[A-Za-z0-9_-]{1,32}$"#, options: .regularExpression) != nil
    }

    private var canEdit: Bool { (record?.allowedActions ?? capabilities).contains("edit") }
    private var canPublish: Bool { (record?.allowedActions ?? capabilities).contains("publish") }
    private var changes: Bool { fields != baseline }
    private var valid: Bool {
        !fields.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        regionValid
    }

    var body: some View {
        Form {
            if workspace, let record {
                Section {
                    if fields.geometry != nil || fields.center != nil {
                        HikingDestinationMapPreview(geometry: fields.geometry, center: fields.center)
                    }
                    Label(L10n.ui("{1} · {2} 条公开线路", "\(record.stateTitle)", "\(record.publishedRouteCount)"), systemImage: "mountain.2")
                        .font(.subheadline)
                    if let summary = record.summary, !summary.isEmpty { Text(summary).foregroundStyle(.secondary) }
                }
                if let count = record.reviewCount, count > 0 {
                    Section {
                        NavigationLink {
                            HikingManagedRoutesView(api: api, destination: record, canReassign: (record.allowedActions ?? capabilities).contains("reassign"), opensReview: true)
                        } label: { Label(L10n.ui("查看待复核线路 · {1} 条", "\(count)"), systemImage: "exclamationmark.circle.fill").foregroundStyle(.orange) }
                    }
                }
            } else {
                Section(L10n.ui("地点资料")) {
                    TextField(L10n.ui("地点名称"), text: $fields.name)
                    if !regions.isEmpty {
                        Menu {
                            ForEach(regions) { region in
                                Button(region.name) {
                                    fields.regionCode = region.regionCode
                                    enteringRegion = false
                                }
                            }
                            Divider()
                            Button(L10n.ui("手动填写地区代码")) {
                                if selectedRegion != nil { fields.regionCode = "" }
                                enteringRegion = true
                            }
                        } label: {
                            LabeledContent(L10n.ui("所属地区")) {
                                Text(selectedRegion?.name ?? (enteringRegion ? L10n.ui("自定义地区") : L10n.ui("选择地区")))
                                Image(systemName: "chevron.up.chevron.down").font(.caption)
                            }
                        }
                        .accessibilityLabel(L10n.ui("选择地区"))
                        .accessibilityValue(selectedRegion?.name ?? L10n.ui("尚未选择"))
                    }
                    if !regionListLoaded && regions.isEmpty {
                        ProgressView(L10n.ui("正在读取地区"))
                    } else if regions.isEmpty || enteringRegion || (!fields.regionCode.isEmpty && selectedRegion == nil) {
                        TextField(L10n.ui("地区代码"), text: $fields.regionCode)
                            .autocorrectionDisabled().textInputAutocapitalization(.characters)
                        Text(L10n.ui("例如 CN-JX-PX（江西省萍乡市）。")).font(.footnote).foregroundStyle(.secondary)
                    }
                    if !fields.regionCode.isEmpty && !regionValid {
                        Text(L10n.ui("地区代码最多 32 位，可使用英文字母、数字、下划线或短横线。")).font(.footnote).foregroundStyle(.red)
                    }
                    DisclosureGroup(L10n.ui("别名与简介")) {
                        TextField(L10n.ui("别名，用逗号分隔"), text: $aliases).onChange(of: aliases) { _, value in
                            fields.aliases = value.split(whereSeparator: { "，,、\n".contains($0) })
                                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                        }
                        TextField(L10n.ui("简介"), text: Binding(get: { fields.summary ?? "" }, set: { fields.summary = $0.isEmpty ? nil : $0 }),
                                  axis: .vertical)
                    }
                }.disabled(!canEdit || busy)
            }
            if !duplicates.isEmpty {
                Section(L10n.ui("可能相同的目的地")) {
                    ForEach(duplicates) { duplicate in
                        NavigationLink {
                            HikingDestinationManageDetail(api: api, initial: duplicate, capabilities: capabilities)
                        } label: {
                            Text(duplicate.name + " · " + duplicate.regionCode)
                        }
                    }
                }
            }
            if !workspace {
                Section(L10n.ui("地图范围")) {
                    if fields.geometry != nil || fields.center != nil {
                        HikingDestinationMapPreview(geometry: fields.geometry, center: fields.center)
                    }
                    if canEdit {
                        osmAction
                        Button(fields.geometry == nil ? L10n.ui("在地图上绘制范围") : L10n.ui("调整地图范围"), systemImage: "map") { managingMap = true }.disabled(busy)
                    }
                    if fields.geometry != nil && canEdit {
                        if fields.sourceKind == "osm" { OSMCredit() }
                        DisclosureGroup(L10n.ui("范围来源")) {
                            Picker(L10n.ui("范围质量"), selection: Binding(get: { fields.quality ?? "approximate" }, set: { fields.quality = $0 })) {
                                Text(L10n.ui("估算")).tag("approximate")
                                Text(L10n.ui("已核实")).tag("verified")
                            }
                            TextField(L10n.ui("边界来源说明（选填）"),
                                      text: Binding(get: { fields.sourceRef ?? "" }, set: { fields.sourceRef = $0.isEmpty ? nil : $0 }))
                        }
                    }
                }
            }
            if workspace, let record {
                Section(L10n.ui("线路")) {
                    if (record.allowedActions ?? capabilities).contains("publish_routes") {
                        NavigationLink {
                            HikingManagedRouteImporter(api: api, destination: record)
                        } label: { Label(L10n.ui("导入并发布线路"), systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
                    }
                    NavigationLink {
                        HikingManagedRoutesView(api: api, destination: record, canReassign: (record.allowedActions ?? capabilities).contains("reassign"))
                    } label: { Label(L10n.ui("查看关联线路"), systemImage: "list.bullet") }
                }
                if canEdit {
                    Section(L10n.ui("维护地点")) {
                        osmAction
                        Button(L10n.ui("调整地图范围"), systemImage: "map") { managingMap = true }
                        Button(L10n.ui("编辑地点资料"), systemImage: "pencil") { editingInfo = true }
                    }
                }
            }
            if let record {
                DisclosureGroup(L10n.ui("更多管理")) {
                    if record.status == "published" && canPublish {
                        Button(L10n.ui("隐藏或合并目的地"), role: .destructive) { changingVisibility = true }
                    }
                    NavigationLink(L10n.ui("查看范围历史")) {
                        HikingBoundaryHistoryView(api: api, destination: record, canRestore: canPublish) { value in
                            update(value)
                            message = L10n.ui("已恢复为草稿。预览并发布后生效。")
                        }
                    }
                    if let version = record.boundaryRevision { LabeledContent(L10n.ui("范围版本"), value: String(version)) }
                    if let revision = record.draftRevision { LabeledContent(L10n.ui("草稿修订"), value: String(revision)) }
                    if !workspace && record.status == "published" {
                        if (record.allowedActions ?? capabilities).contains("publish_routes") {
                            NavigationLink(L10n.ui("导入并发布线路")) { HikingManagedRouteImporter(api: api, destination: record) }
                        }
                        NavigationLink(L10n.ui("查看关联线路")) {
                            HikingManagedRoutesView(api: api, destination: record, canReassign: (record.allowedActions ?? capabilities).contains("reassign"))
                        }
                    }
                }
            }
            Section {
                if canEdit && !workspace {
                    Button(L10n.ui("保存草稿")) { Task { await save(andPreview: false) } }.disabled(busy || !loaded || !valid || draftsDiffer)
                }

                if busy { ProgressView() }
                if let message { Text(message).foregroundStyle(.secondary) }
                if let error { Text(error).foregroundStyle(.red) }
                if draftsDiffer {
                    Text(L10n.ui("服务器草稿已经更新。可先核对服务器资料。此处保留你的编辑。"))
                        .font(.footnote).foregroundStyle(.secondary)
                    Button(L10n.ui("读取服务器草稿")) { Task { await load(replaceLocal: true) } }.disabled(busy)
                } else if !loaded && !busy {
                    Button(L10n.ui("重新读取")) { Task { await load() } }
                }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .safeAreaInset(edge: .bottom) {
            if !workspace && canPublish {
                Button {
                    Task { await save(andPreview: true) }
                } label: {
                    Label(L10n.ui("预览发布"), systemImage: "arrow.right.circle.fill")
                        .frame(maxWidth: .infinity).padding(.vertical, 5)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(busy || !loaded || !valid || draftsDiffer || (!changes && record?.draft == nil))
                .padding(.horizontal).padding(.vertical, 8).background(.bar)
            }
        }
        .navigationTitle(record?.name ?? initial?.name ?? L10n.ui("新增目的地"))
        .fullScreenCover(isPresented: $importingOSM) {
            HikingOSMBoundaryPicker(api: api, original: fields) { edited in
                fields = edited
                editingInfo = true
                invalidEdges = []
                geometryError = nil
                message = L10n.ui("范围已应用，请核对后保存草稿。")
                importingOSM = false
            }
        }
        .fullScreenCover(isPresented: $managingMap) {
            HikingBoundaryEditor(fields: fields, issue: geometryError, edges: invalidEdges) {
                fields = $0
                invalidEdges = []
                geometryError = nil
            }
        }
        .sheet(isPresented: Binding(get: { preview != nil }, set: { if !$0 { preview = nil } })) {
            if let preview, let record {
                HikingDestinationPublishView(api: api, record: record, preview: preview) {
                    update($0)
                    self.preview = nil
                    editingInfo = false
                    message = L10n.ui("目的地已公开。")

                }
            }
        }
        .sheet(isPresented: $changingVisibility) {
            if let record {
                HikingDestinationVisibilityView(api: api, record: record) {
                    update($0)
                    changingVisibility = false
                    message = $0.status == "merged" ? L10n.ui("目的地已合并。") : L10n.ui("目的地已隐藏。")
                }
            }
        }
        .task {
            if !loaded { await load() } else if workspace { await refreshWorkspace() }
            if !regionListLoaded {
                var cursor: String?
                do {
                    repeat {
                        let page = try await api.managementRegions(cursor: cursor)
                        try Task.checkCancellation()
                        regions = cursor == nil ? page.items : regions + page.items
                        cursor = page.nextCursor
                    } while cursor != nil
                } catch { if Task.isCancelled { return } }
                regionListLoaded = true
            }
        }
        .onChange(of: fields) { _, value in
            guard loaded else { return }
            if changes { persist(value, revision: record?.draftRevision ?? record?.revision) }
            else { UserDefaults.standard.removeObject(forKey: draftKey) }
        }
    }

    private func refreshWorkspace() async {
        guard let id = record?.id, workspace else { return }
        guard let latest = try? await api.manageDestination(id), !Task.isCancelled, workspace, record?.id == id else { return }
        update(latest)
    }

    private var draftKey: String {
        "hiking.destination.editor.\(api.accountID ?? 0).\(initial?.id ?? record?.id ?? "new")"
    }

    private struct LocalDraft: Codable {
        let fields: HikingDestinationFields
        let revision: Int?
    }

    private func load(replaceLocal: Bool = false) async {
        busy = true
        defer { busy = false }
        error = nil
        do {
            if let id = record?.id ?? initial?.id {
                update(try await api.manageDestination(id))
            } else {
                baseline = HikingDestinationFields()
                fields = baseline
            }
            if replaceLocal {
                draftsDiffer = false
                UserDefaults.standard.removeObject(forKey: draftKey)
            } else if let data = UserDefaults.standard.data(forKey: draftKey),
                      let local = try? JSONDecoder().decode(LocalDraft.self, from: data) {
                fields = local.fields
                aliases = fields.aliases.joined(separator: "，")
                draftsDiffer = local.revision != (record?.draftRevision ?? record?.revision)
            }
            loaded = true
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func update(_ destination: HikingDestination) {
        record = destination
        baseline = destination.draft ?? HikingDestinationFields(destination)
        fields = baseline
        aliases = baseline.aliases.joined(separator: "，")
    }

    private func persist(_ value: HikingDestinationFields, revision: Int?) {
        guard !draftsDiffer else { return }
        if let data = try? JSONEncoder().encode(LocalDraft(fields: value, revision: revision)) {
            UserDefaults.standard.set(data, forKey: draftKey)
        }
    }

    private func save(andPreview: Bool) async {
        guard !busy, !draftsDiffer, canEdit || (andPreview && !changes && record != nil) else { return }
        var edited = fields
        edited.name = edited.name.trimmingCharacters(in: .whitespacesAndNewlines)
        edited.regionCode = edited.regionCode.trimmingCharacters(in: .whitespacesAndNewlines)
        busy = true
        error = nil
        message = nil
        defer { busy = false }
        do {
            if !changes, let record, record.draft != nil, andPreview, let revision = record.draftRevision {
                preview = try await api.preview(record.id, revision: revision)
                return
            }
            var destination: HikingDestination
            let originalDraftKey = draftKey
            if let record {
                destination = try await api.saveProfile(edited, id: record.id,
                                                        expectedRevision: record.draftRevision ?? record.revision)
            } else {
                destination = try await api.create(edited)
                duplicates = destination.duplicateCandidates ?? []
            }
            record = destination
            UserDefaults.standard.removeObject(forKey: originalDraftKey)
            persist(edited, revision: destination.draftRevision ?? destination.revision)
            let current = destination.draft ?? HikingDestinationFields(destination)
            if edited.geometry != current.geometry || edited.quality != current.quality ||
                edited.sourceKind != current.sourceKind || edited.sourceRef != current.sourceRef {
                destination = try await api.saveBoundary(edited, id: destination.id,
                                                          revision: destination.draftRevision ?? destination.revision)
            }
            update(destination)
            UserDefaults.standard.removeObject(forKey: draftKey)
            message = L10n.ui("草稿已保存。")
            if andPreview, let revision = destination.draftRevision {
                preview = try await api.preview(destination.id, revision: revision)
            }
        } catch {
            self.error = error.localizedDescription
            if case DestinationAPIError.http(409, _) = error { draftsDiffer = true }
            if case DestinationAPIError.geometry(let message, let edges) = error {
                geometryError = message
                invalidEdges = edges
                managingMap = true
            }
        }
    }
}

private struct HikingDestinationPublishView: View {
    let api: DestinationAPI
    let record: HikingDestination
    let preview: HikingBoundaryPreview
    let onPublish: (HikingDestination) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var reason = ""
    @State private var key = UUID().uuidString
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section(L10n.ui("新旧范围")) {
                    if preview.newGeometry != nil || preview.oldGeometry != nil {
                        HikingDestinationMapPreview(geometry: preview.newGeometry, comparison: preview.oldGeometry,
                                                    center: record.draft?.center ?? record.center)
                        Text(L10n.ui("青色为草稿范围，橙色为此前公开范围。")).font(.footnote)
                    } else { Text(L10n.ui("本次发布基础资料，地图范围待补充。")) }
                    ForEach(Array(preview.warnings.enumerated()), id: \.offset) { Text($0.element).foregroundStyle(.orange) }
                }
                if !preview.lost.isEmpty { impact(L10n.ui("失去覆盖"), preview.lost) }
                if !preview.pending.isEmpty { impact(L10n.ui("需补充证据"), preview.pending) }
                if !preview.added.isEmpty { impact(L10n.ui("新增覆盖"), preview.added) }
                if !preview.unchanged.isEmpty { impact(L10n.ui("仍在覆盖"), preview.unchanged) }
                Section(L10n.ui("变更说明")) {
                    if reason.isEmpty {
                        let suggestion = record.status == "draft" ? L10n.ui("首次公开地点") : (preview.newGeometry != preview.oldGeometry ? L10n.ui("更新地点范围") : L10n.ui("更新地点资料"))
                        Button(suggestion, systemImage: "text.badge.plus") { reason = suggestion }
                    }
                    TextField(L10n.ui("填写发布原因"), text: $reason, axis: .vertical)
                        .onChange(of: reason) { _, _ in key = UUID().uuidString }
                    if let error { Text(error).foregroundStyle(.red) }
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle(L10n.ui("发布预览"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("返回草稿")) { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? L10n.ui("正在发布…") : L10n.ui("确认发布")) { Task { await publish() } }
                        .disabled(reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
                }
            }
            .interactiveDismissDisabled(busy)
        }
    }

    private func impact(_ title: String, _ routes: [HikingPublishedRoute]) -> some View {
        Section(L10n.ui("{1} · {2} 条", "\(title)", "\(routes.count)")) {
            ForEach(routes) { route in
                NavigationLink {
                    HikingPublishedRouteView(api: api, initial: route)
                } label: { HikingPublicRouteRow(route: route) }
            }
        }
    }

    private func publish() async {
        busy = true
        defer { busy = false }
        do {
            onPublish(try await api.publish(record.id, preview: preview,
                                            reason: reason.trimmingCharacters(in: .whitespacesAndNewlines), key: key))
        } catch { self.error = error.localizedDescription }
    }
}
