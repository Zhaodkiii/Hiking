import SwiftUI

struct HikingDestinationManagementView: View {
    let api: DestinationAPI
    let capabilities: [String]
    @State private var query = ""
    @State private var region = ""
    @State private var status = ""
    @State private var boundary = ""
    @State private var items: [HikingDestination] = []
    @State private var cursor: String?
    @State private var loading = false
    @State private var error: String?
    @State private var adding = false
    private var filter: [String] { [query, region, status, boundary] }

    var body: some View {
        List {
            Section("筛选") {
                TextField("地区代码", text: $region).autocorrectionDisabled()
                Picker("公开状态", selection: $status) {
                    Text("全部").tag("")
                    Text("草稿").tag("draft")
                    Text("公开").tag("published")
                    Text("隐藏").tag("hidden")
                }
                Picker("地图范围", selection: $boundary) {
                    Text("全部").tag("")
                    Text("有范围").tag("yes")
                    Text("无范围").tag("no")
                }
            }
            if let error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.secondary) }
            ForEach(items) { destination in
                NavigationLink {
                    HikingDestinationManageDetail(api: api, initial: destination, capabilities: capabilities)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(destination.name).font(.headline)
                        Text("\(destination.regionCode) · \(destination.stateTitle) · \(destination.publishedRouteCount) 条已归属")
                            .font(.subheadline).foregroundStyle(.secondary)
                        if let reviewCount = destination.reviewCount, reviewCount > 0 {
                            Text("\(reviewCount) 条需复核").font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
            }
            if let cursor { Button("加载更多") { Task { await load(cursor) } }.disabled(loading) }
            if loading { ProgressView().frame(maxWidth: .infinity) }
            if !loading && items.isEmpty && error == nil { Text("没有符合条件的目的地。").foregroundStyle(.secondary) }
        }
        .navigationTitle("目的地管理")
        .searchable(text: $query, prompt: "目的地或别名")
        .toolbar {
            if capabilities.contains("edit") {
                ToolbarItem(placement: .primaryAction) {
                    Button("新增目的地", systemImage: "plus") { adding = true }
                }
            }
        }
        .sheet(isPresented: $adding, onDismiss: { Task { await load(nil) } }) {
            NavigationStack {
                HikingDestinationManageDetail(api: api, initial: nil, capabilities: capabilities)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { adding = false } } }
            }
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

    private var canEdit: Bool { (record?.allowedActions ?? capabilities).contains("edit") }
    private var canPublish: Bool { (record?.allowedActions ?? capabilities).contains("publish") }
    private var changes: Bool { fields != baseline }
    private var valid: Bool {
        !fields.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !fields.regionCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Form {
            if let record {
                Section("公开状态") {
                    LabeledContent("目的地", value: record.stateTitle)
                    if let version = record.boundaryRevision { LabeledContent("范围版本", value: String(version)) }
                    if let revision = record.draftRevision { LabeledContent("草稿修订", value: String(revision)) }
                }
            }
            Section("基本信息") {
                TextField("地点名称", text: $fields.name)
                TextField("地区代码", text: $fields.regionCode).autocorrectionDisabled()
                TextField("别名，用逗号分隔", text: $aliases).onChange(of: aliases) { _, value in
                    fields.aliases = value.split(whereSeparator: { "，,、\n".contains($0) })
                        .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                }
                TextField("简介", text: Binding(get: { fields.summary ?? "" }, set: { fields.summary = $0.isEmpty ? nil : $0 }),
                          axis: .vertical)
            }.disabled(!canEdit || busy)
            if !duplicates.isEmpty {
                Section("可能相同的目的地") {
                    ForEach(duplicates) { duplicate in
                        NavigationLink {
                            HikingDestinationManageDetail(api: api, initial: duplicate, capabilities: capabilities)
                        } label: {
                            Text(duplicate.name + " · " + duplicate.regionCode)
                        }
                    }
                }
            }
            Section("地图范围") {
                if fields.geometry != nil || fields.center != nil {
                    HikingDestinationMapPreview(geometry: fields.geometry, center: fields.center)
                } else { Text("范围待补充").foregroundStyle(.secondary) }
                if canEdit { Button("设置展示中心与范围") { managingMap = true }.disabled(busy) }
                if fields.geometry != nil && canEdit {
                    Picker("范围质量", selection: Binding(get: { fields.quality ?? "approximate" }, set: { fields.quality = $0 })) {
                        Text("估算").tag("approximate")
                        Text("已核实").tag("verified")
                    }
                    TextField("边界来源说明（选填）",
                              text: Binding(get: { fields.sourceRef ?? "" }, set: { fields.sourceRef = $0.isEmpty ? nil : $0 }))
                }
            }
            if let record {
                Section {
                    NavigationLink("查看关联线路") {
                        HikingManagedRoutesView(api: api, destination: record, canReassign: (record.allowedActions ?? capabilities).contains("reassign"))
                    }
                    if record.status == "published", (record.allowedActions ?? capabilities).contains("publish_routes") {
                        NavigationLink("导入并发布线路") {
                            HikingManagedRouteImporter(api: api, destination: record)
                        }
                    }
                    if record.status == "published" && canPublish {
                        Button("隐藏或合并目的地", role: .destructive) { changingVisibility = true }
                    }
                    NavigationLink("查看范围历史") {
                        HikingBoundaryHistoryView(api: api, destination: record, canRestore: canPublish) { value in
                            update(value)
                            message = "已恢复为草稿。预览并发布后生效。"
                        }
                    }
                }
            }
            Section {
                if canEdit {
                    Button("保存草稿") { Task { await save(andPreview: false) } }.disabled(busy || !loaded || !valid || draftsDiffer)
                }
                if canPublish {
                    Button("预览发布") { Task { await save(andPreview: true) } }
                        .disabled(busy || !loaded || !valid || draftsDiffer || (!changes && record?.draft == nil))
                }
                if busy { ProgressView() }
                if let message { Text(message).foregroundStyle(.secondary) }
                if let error { Text(error).foregroundStyle(.red) }
                if draftsDiffer {
                    Text("服务器草稿已经更新。可先核对服务器资料。此处保留你的编辑。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("读取服务器草稿") { Task { await load(replaceLocal: true) } }.disabled(busy)
                } else if !loaded && !busy {
                    Button("重新读取") { Task { await load() } }
                }
            }
        }
        .navigationTitle(record?.name ?? initial?.name ?? "新增目的地")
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
                    message = "目的地已公开。线路归属可在关联线路中查阅。"
                }
            }
        }
        .sheet(isPresented: $changingVisibility) {
            if let record {
                HikingDestinationVisibilityView(api: api, record: record) {
                    update($0)
                    changingVisibility = false
                    message = $0.status == "merged" ? "目的地已合并。" : "目的地已隐藏。"
                }
            }
        }
        .task(id: initial?.id) { if !loaded { await load() } }
        .onChange(of: fields) { _, value in
            guard loaded else { return }
            if changes { persist(value, revision: record?.draftRevision ?? record?.revision) }
            else { UserDefaults.standard.removeObject(forKey: draftKey) }
        }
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
            message = "草稿已保存。"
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
                Section("新旧范围") {
                    if preview.newGeometry != nil || preview.oldGeometry != nil {
                        HikingDestinationMapPreview(geometry: preview.newGeometry, comparison: preview.oldGeometry,
                                                    center: record.draft?.center ?? record.center)
                        Text("青色为草稿范围，橙色为此前公开范围。").font(.footnote)
                    } else { Text("本次发布基础资料，地图范围待补充。") }
                    ForEach(Array(preview.warnings.enumerated()), id: \.offset) { Text($0.element).foregroundStyle(.orange) }
                }
                impact("新增覆盖", preview.added)
                impact("失去覆盖", preview.lost)
                impact("仍在覆盖", preview.unchanged)
                impact("需补充证据", preview.pending)
                Section("变更说明") {
                    TextField("填写发布原因", text: $reason, axis: .vertical)
                        .onChange(of: reason) { _, _ in key = UUID().uuidString }
                    if let error { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("发布预览")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("返回草稿") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "正在发布…" : "确认发布") { Task { await publish() } }
                        .disabled(reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
                }
            }
            .interactiveDismissDisabled(busy)
        }
    }

    private func impact(_ title: String, _ routes: [HikingPublishedRoute]) -> some View {
        Section("\(title) · \(routes.count) 条") {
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
