import SwiftUI

struct HikingManagedRoutesView: View {
    let api: DestinationAPI
    let destination: HikingDestination
    let canReassign: Bool
    init(api: DestinationAPI, destination: HikingDestination, canReassign: Bool, opensReview: Bool = false) {
        self.api = api
        self.destination = destination
        self.canReassign = canReassign
        _group = State(initialValue: opensReview ? .review : .assigned)
    }

    @State private var group: Group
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
            case .assigned: L10n.ui("已归属")
            case .matched: L10n.ui("范围命中")
            case .review: L10n.ui("需复核")
            }
        }
    }

    var body: some View {
        List {
            Picker(L10n.ui("线路分组"), selection: $group) {
                ForEach(Group.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
            if group == .assigned {
                Picker(L10n.ui("线路状态"), selection: $status) {
                    Text(L10n.ui("公开")).tag("")
                    Text(L10n.ui("草稿")).tag("draft")
                    Text(L10n.ui("已撤下")).tag("withdrawn")
                }
            }
            if let error {
                Section {
                    Text(error).foregroundStyle(.secondary)
                    Button(L10n.ui("重试")) { Task { await load() } }
                }
            }
            Section {
                ForEach(items) { route in
                    Button { selected = route } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 8) {
                                HikingPublicRouteRow(route: route)
                                if group == .review {
                                    Label(reviewReason(route.evidence), systemImage: "map")
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if let nextCursor { Button(L10n.ui("加载更多")) { Task { await load(nextCursor) } }.disabled(loading) }
                if loading { ProgressView() }
                if !loading && items.isEmpty && error == nil {
                    ContentUnavailableView(group == .review ? L10n.ui("没有待复核线路") : L10n.ui("暂无线路"),
                                           systemImage: group == .review ? "checkmark.circle" : "map")
                }
            } header: {
                Text(destination.name)
            } footer: {
                if group == .review && !items.isEmpty {
                    Text(L10n.ui("点开线路可对照当前范围。范围变更后，线路仍保留原归属。"))
                }
            }
        }
        .navigationTitle(L10n.ui("关联线路"))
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

    private func reviewReason(_ evidence: HikingPublishedRoute.Evidence?) -> String {
        guard let evidence else { return L10n.ui("缺少可比对的范围或轨迹") }
        switch (evidence.startHit, evidence.endHit) {
        case (false, false): return L10n.ui("起点和终点都在范围外")
        case (false, true): return L10n.ui("起点在范围外")
        case (true, false): return L10n.ui("终点在范围外")
        case (true, true):
            let outside = max(0, Int((evidence.validTrackM - evidence.insideM).rounded()))
            return outside > 0 ? L10n.ui("约 {1} 米轨迹在范围外", "\(outside)") : L10n.ui("部分轨迹超出范围")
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
    @State private var choosingDestination = false

    var body: some View {
        List {
            Section {
                HikingPublicRouteRow(route: route)
                if destination.geometry != nil || route.geometry != nil {
                    HikingDestinationMapPreview(geometry: destination.geometry, line: route.geometry)
                }
                LabeledContent(L10n.ui("当前主目的地"), value: route.destinationName ?? (route.destinationId == destination.id ? destination.name : "—"))
                if let evidence = route.evidence {
                    LabeledContent(L10n.ui("范围内线路长度"), value: L10n.ui("{1} 米", "\(Int(evidence.insideM.rounded()))"))
                    if let ratio = evidence.coverageRatio {
                        LabeledContent(L10n.ui("线路覆盖"), value: ratio.formatted(.percent.precision(.fractionLength(0))))
                    }
                    LabeledContent(L10n.ui("起点"), value: evidence.startHit ? L10n.ui("范围内") : L10n.ui("范围外"))
                    LabeledContent(L10n.ui("终点"), value: evidence.endHit ? L10n.ui("范围内") : L10n.ui("范围外"))
                    if let revision = destination.boundaryRevision {
                        LabeledContent(L10n.ui("当前范围版本"), value: String(revision))
                    }
                }
            }
            if canReassign {
                Section {
                    DisclosureGroup(L10n.ui("更改线路归属"), isExpanded: $choosingDestination) {
                        if route.destinationId != destination.id {
                            Button(L10n.ui("归入{1}", "\(destination.name)")) { target = destination }
                        }
                        TextField(L10n.ui("搜索其他公开目的地"), text: $query)
                        ForEach(suggestions.filter { $0.id != route.destinationId }) { item in
                            Button(item.name + " · " + item.regionCode) { target = item }
                        }
                        if let target {
                            LabeledContent(L10n.ui("目标"), value: target.name)
                            TextField(L10n.ui("填写归属变更原因"), text: $reason, axis: .vertical)
                            Text(L10n.ui("确认后会发布一个线路新版本，现有历史引用继续使用原版本。")).font(.footnote)
                            Button(L10n.ui("确认归属并发布新版")) { Task { await reassign(target) } }
                                .disabled(loading || reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        if let error { Text(error).foregroundStyle(.red) }
                    }
                }
            }
        }
        .navigationTitle(route.title)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("完成")) { dismiss() }.disabled(loading) } }
        .scrollDismissesKeyboard(.interactively)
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
                        Text(L10n.ui("范围第 {1} 版", "\(item.revision)")).font(.headline)
                        if let reason = item.reason, !reason.isEmpty { Text(reason).foregroundStyle(.secondary) }
                        if let date = item.publishedAt {
                            Text(date.replacingOccurrences(of: "T", with: " ")).font(.footnote).foregroundStyle(.secondary)
                        }
                    }.frame(minHeight: 44)
                }
            }
            if let cursor { Button(L10n.ui("加载更多")) { Task { await load(cursor) } }.disabled(loading) }
            if loading { ProgressView() }
            if !loading && items.isEmpty && error == nil { Text(L10n.ui("暂无已发布范围。")).foregroundStyle(.secondary) }
        }
        .navigationTitle(L10n.ui("范围历史"))
        .task { await load() }
        .sheet(item: $selected) { version in
            NavigationStack {
                Form {
                    if let geometry = version.geometry { HikingDestinationMapPreview(geometry: geometry) }
                    if let source = version.sourceKind { LabeledContent(L10n.ui("来源"), value: source) }
                    if let operatorName = version.operatorName { LabeledContent(L10n.ui("操作人"), value: operatorName) }
                    if let note = version.reason { Text(note) }
                    if canRestore {
                        TextField(L10n.ui("恢复原因"), text: $reason, axis: .vertical)
                        Button(L10n.ui("复制到草稿")) { Task { await restore(version) } }
                            .disabled(loading || reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .navigationTitle(L10n.ui("范围第 {1} 版", "\(version.revision)"))
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("关闭")) { selected = nil } } }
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
