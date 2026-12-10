import SwiftUI

struct HikingManagedRoutesView: View {
    let api: DestinationAPI
    let destination: HikingDestination
    let canReassign: Bool
    @State private var group = Group.assigned
    @State private var status = ""
    @State private var items: [HikingPublishedRoute] = []
    @State private var nextCursor: String?
    @State private var error: String?
    @State private var loading = false
    @State private var selected: HikingPublishedRoute?

    private enum Group: String, CaseIterable, Identifiable {
        case assigned, matched, review
        var id: Self { self }
        var title: String {
            switch self {
            case .assigned: "已归属"
            case .matched: "范围命中"
            case .review: "需复核"
            }
        }
    }

    var body: some View {
        List {
            Picker("线路分组", selection: $group) {
                ForEach(Group.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
            if group == .assigned {
                Picker("线路状态", selection: $status) {
                    Text("公开").tag("")
                    Text("草稿").tag("draft")
                    Text("已撤下").tag("withdrawn")
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            ForEach(items) { route in
                VStack(alignment: .leading, spacing: 8) {
                    Button { selected = route } label: { HikingPublicRouteRow(route: route) }
                    if let origin = route.assignmentOrigin {
                        Text("归属来源：\(origin == "manual" ? "人工确认" : origin)")
                            .foregroundStyle(.secondary).font(.footnote)
                    }
                    if let evidence = route.evidence {
                        Text("范围内 \(evidence.insideM, specifier: "%.0f") 米 · \(evidence.coverageRatio.map { String(format: "%.0f%%", $0 * 100) } ?? "—")")
                        Text("起点\(evidence.startHit ? "在" : "不在")范围内 · 终点\(evidence.endHit ? "在" : "不在")范围内")
                    }
                }
                .font(.subheadline)
            }
            if let nextCursor { Button("加载更多") { Task { await load(nextCursor) } }.disabled(loading) }
            if loading { ProgressView() }
            if !loading && items.isEmpty && error == nil { Text("暂无\(group.title)的线路。").foregroundStyle(.secondary) }
        }
        .navigationTitle("关联线路")
        .task(id: [group.rawValue, status]) { await load() }
        .refreshable { await load() }
        .sheet(item: $selected) { route in
            NavigationStack {
                HikingManagedRouteDetail(api: api, route: route, destination: destination, canReassign: canReassign) {
                    selected = nil
                    Task { await load() }
                }
            }
        }
    }

    private func load(_ cursor: String? = nil) async {
        let requestedGroup = group
        if cursor == nil { items = []; nextCursor = nil }
        error = nil
        loading = true
        do {
            let result = try await api.adminRoutes(destination.id, group: requestedGroup.rawValue, status: requestedGroup == .assigned ? status : "", cursor: cursor)
            try Task.checkCancellation()
            guard requestedGroup == group else { return }
            items = cursor == nil ? result.items : items + result.items
            nextCursor = result.nextCursor
            loading = false
        } catch {
            guard !Task.isCancelled, requestedGroup == group else { return }
            self.error = error.localizedDescription
            loading = false
        }
    }
}

private struct HikingManagedRouteDetail: View {
    let api: DestinationAPI
    let route: HikingPublishedRoute
    let destination: HikingDestination
    let canReassign: Bool
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var target: HikingDestination?
    @State private var reason = ""
    @State private var query = ""
    @State private var suggestions: [HikingDestination] = []
    @State private var loading = false
    @State private var error: String?
    @State private var currentName: String?

    var body: some View {
        List {
            Section {
                HikingPublicRouteRow(route: route)
                if destination.geometry != nil || route.geometry != nil {
                    HikingDestinationMapPreview(geometry: destination.geometry, line: route.geometry)
                }
                LabeledContent("当前主目的地", value: currentName ?? (route.destinationId == destination.id ? destination.name : "—"))
                if let evidence = route.evidence {
                    LabeledContent("范围内线路长度", value: "\(Int(evidence.insideM.rounded())) 米")
                    if let revision = destination.boundaryRevision {
                        LabeledContent("当前范围版本", value: String(revision))
                    }
                }
            }
            if canReassign {
                Section("变更主目的地") {
                    if route.destinationId != destination.id {
                        Button("归入\(destination.name)") { target = destination }
                    }
                    TextField("搜索其他公开目的地", text: $query)
                    ForEach(suggestions.filter { $0.id != route.destinationId }) { item in
                        Button(item.name + " · " + item.regionCode) { target = item }
                    }
                    if let target {
                        LabeledContent("目标", value: target.name)
                        TextField("填写归属变更原因", text: $reason, axis: .vertical)
                        Text("确认后会发布一个线路新版本，现有历史引用继续使用原版本。").font(.footnote)
                        Button("确认归属并发布新版") { Task { await reassign(target) } }
                            .disabled(loading || reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
            }
        }
        .navigationTitle(route.title)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() }.disabled(loading) } }
        .task {
            if let id = route.destinationId { currentName = try? await api.destination(id).name }
        }
        .task(id: query) {
            guard !query.isEmpty else { suggestions = []; return }
            do {
                try await Task.sleep(for: .milliseconds(300))
                let matches = try await api.destinations(query: query)
                try Task.checkCancellation()
                suggestions = matches.items
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func reassign(_ target: HikingDestination) async {
        loading = true
        defer { loading = false }
        do {
            _ = try await api.reassign(route, destination: target.id, reason: reason.trimmingCharacters(in: .whitespacesAndNewlines))
            onSaved()
        } catch { self.error = error.localizedDescription }
    }
}

struct HikingBoundaryHistoryView: View {
    let api: DestinationAPI
    let destination: HikingDestination
    let canRestore: Bool
    let onRestore: (HikingDestination) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var items: [HikingBoundaryHistory] = []
    @State private var cursor: String?
    @State private var selected: HikingBoundaryHistory?
    @State private var loading = false
    @State private var error: String?
    @State private var reason = ""

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            ForEach(items) { item in
                Button {
                    reason = ""
                    selected = item
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("范围第 \(item.revision) 版").font(.headline)
                        if let reason = item.reason, !reason.isEmpty { Text(reason).foregroundStyle(.secondary) }
                        if let date = item.publishedAt {
                            Text(date.replacingOccurrences(of: "T", with: " ")).font(.footnote).foregroundStyle(.secondary)
                        }
                    }.frame(minHeight: 44)
                }
            }
            if let cursor { Button("加载更多") { Task { await load(cursor) } }.disabled(loading) }
            if loading { ProgressView() }
            if !loading && items.isEmpty && error == nil { Text("暂无已发布范围。").foregroundStyle(.secondary) }
        }
        .navigationTitle("范围历史")
        .task { await load() }
        .sheet(item: $selected) { version in
            NavigationStack {
                Form {
                    if let geometry = version.geometry { HikingDestinationMapPreview(geometry: geometry) }
                    if let source = version.sourceKind { LabeledContent("来源", value: source) }
                    if let operatorName = version.operatorName { LabeledContent("操作人", value: operatorName) }
                    if let note = version.reason { Text(note) }
                    if canRestore {
                        TextField("恢复原因", text: $reason, axis: .vertical)
                        Button("复制到草稿") { Task { await restore(version) } }
                            .disabled(loading || reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .navigationTitle("范围第 \(version.revision) 版")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { selected = nil } } }
            }
        }
    }

    private func load(_ offset: String? = nil) async {
        loading = true
        defer { loading = false }
        do {
            let result = try await api.history(destination.id, cursor: offset)
            items = offset == nil ? result.items : items + result.items
            cursor = result.nextCursor
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func restore(_ version: HikingBoundaryHistory) async {
        loading = true
        defer { loading = false }
        do {
            let updated = try await api.restore(destination.id, version: version.id,
                                                revision: destination.draftRevision ?? destination.revision,
                                                reason: reason.trimmingCharacters(in: .whitespacesAndNewlines))
            onRestore(updated)
            selected = nil
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
