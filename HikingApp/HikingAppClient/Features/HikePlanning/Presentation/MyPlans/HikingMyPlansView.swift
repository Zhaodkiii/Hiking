import SwiftUI

struct HikingMyPlansView: View {
    let api: DestinationAPI
    let onStart: (String, String?, HikingPublishedRoute?) -> Void
    let onSignIn: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selection = Scope.organized
    @State private var items: [HikingPlan] = []
    @State private var cachedBriefings: [HikingPlanBriefingCache.Entry] = []
    @State private var cursor: String?
    @State private var loading = false
    @State private var error: String?
    @State private var localDraft: HikingPlanDraft?
    @State private var draftReadError: String?
    @State private var generation = UUID()
    @State private var shown: Query?
    @State private var lastUpdated: Date?

    var body: some View {
        Group {
            if api.accountID == nil {
                ContentUnavailableView {
                    Label(L10n.ui("登录后查看我的计划"), systemImage: "person.crop.circle")
                } description: {
                    Text(L10n.ui("查看发起、参加和报名中的计划。"))
                } actions: {
                    Button(L10n.ui("登录"), action: onSignIn)
                }
            } else {
                content
            }
        }
        .tint(HikingHomeColor.ink)
        .navigationTitle(L10n.ui("我的计划"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.visible, for: .navigationBar)
        .task(id: Query(accountID: api.accountID, scope: selection)) {
            readLocalDraft()
            await load()
        }
        .onAppear { readLocalDraft() }
    }

    private var content: some View {
        List {
            OutingMyTrips(api: api)
            if selection == .drafts {
                if let localDraft {
                    Section(L10n.ui("此设备上的草稿")) {
                        NavigationLink {
                            HikingPlanEditorView(api: api)
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(localDraft.fields.title.isEmpty ? L10n.ui("未命名计划") : localDraft.fields.title)
                                        .font(.headline)
                                    Text(localDraft.pending == nil ? L10n.ui("继续编辑") : L10n.ui("提交结果待核对"))
                                        .font(.subheadline).foregroundStyle(HikingHomeColor.muted)
                                }
                            } icon: {
                                Image(systemName: "square.and.pencil")
                            }
                        }
                        .listRowBackground(HikingHomeColor.surface)
                    }
                } else if let draftReadError {
                    Section(L10n.ui("此设备上的草稿")) { Text(draftReadError).foregroundStyle(.secondary) }
                }
            }
            if !cachedBriefings.isEmpty {
                Section(L10n.ui("已保存的离线行前卡")) {
                    ForEach(cachedBriefings) { entry in
                        NavigationLink {
                            HikingPlanBriefingView(api: api, planID: entry.id, title: entry.title, route: nil,
                                                  startAllowed: false, onStart: onStart)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(entry.title).font(.headline)
                                Label(L10n.ui("保存于 ") + entry.savedAt.formatted(date: .abbreviated, time: .shortened),
                                      systemImage: "wifi.slash")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            Section(selection.title) {
                if let lastUpdated {
                    Text(L10n.ui("本地缓存 · 更新于 ") + lastUpdated.formatted(date: .abbreviated, time: .shortened))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if items.isEmpty {
                    if loading {
                        ProgressView(L10n.ui("正在读取"))
                    } else if let error {
                        Text(error).foregroundStyle(.secondary)
                        Button(L10n.ui("重新加载")) { Task { await load() } }
                    } else {
                        VStack(alignment: .leading, spacing: 14) {
                            Image(systemName: selection.symbol)
                                .font(.system(size: 30, weight: .light))
                                .foregroundStyle(HikingHomeColor.ink)
                            Text(selection.empty).font(.subheadline).foregroundStyle(HikingHomeColor.muted)
                            if selection == .organized || (selection == .drafts && localDraft == nil) {
                                NavigationLink(L10n.ui("发起队伍")) { HikingPlanEditorView(api: api) }
                                    .buttonStyle(.bordered)
                            }
                        }
                        .padding(.vertical, 10)
                    }
                } else {
                    ForEach(items) { plan in
                        NavigationLink {
                            HikingPlanDetailView(api: api, planID: plan.id, onStart: onStart, onSignIn: onSignIn)
                        } label: {
                            planRow(plan)
                        }
                    }
                    if let error { Text(error).foregroundStyle(.secondary) }
                    if cursor != nil {
                        Button(loading ? L10n.ui("正在读取…") : L10n.ui("加载更多")) { Task { await load(more: true) } }
                            .disabled(loading)
                    }
                }
            }
            .listRowBackground(HikingHomeColor.surface)
        }
        .scrollContentBackground(.hidden)
        .background(HikingHomeColor.paper)
        .safeAreaInset(edge: .top, spacing: 0) {
            Group {
                if typeSize.isAccessibilitySize { scopePicker.pickerStyle(.menu) }
                else { scopePicker.pickerStyle(.segmented) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(HikingHomeColor.paper)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    HikingPlanNoticesView(api: api, onStart: onStart, onSignIn: onSignIn)
                } label: {
                    Label(L10n.ui("行程通知"), systemImage: "bell")
                }
            }
        }
        .refreshable { await load() }
    }

    private func planRow(_ plan: HikingPlan) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if !typeSize.isAccessibilitySize {
                VStack(spacing: 1) {
                    if let date = plan.startsAt {
                        Text(date, format: Date.FormatStyle(timeZone: plan.timeZone).month(.abbreviated))
                            .font(.caption.weight(.medium))
                        Text(date, format: Date.FormatStyle(timeZone: plan.timeZone).day())
                            .font(.title2.weight(.bold).monospacedDigit())
                    } else {
                        Image(systemName: "calendar")
                    }
                }
                .foregroundStyle(HikingHomeColor.ink)
                .frame(minWidth: 48, minHeight: 54)
                .background(HikingHomeColor.moss, in: .rect(cornerRadius: 9))
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(plan.displayTitle).font(.headline).foregroundStyle(.primary)
                if let route = plan.displayRouteTitle ?? plan.destinationName {
                    Label(route, systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.subheadline).foregroundStyle(HikingHomeColor.muted)
                }
                if let startsAt = plan.startsAt {
                    Text(HikingPlanMemberLabels.schedule(startsAt, in: plan.timezone))
                        .font(.footnote).foregroundStyle(HikingHomeColor.muted)
                }
                Text(["completed", "cancelled", "expired"].contains(plan.lifecycle)
                     ? plan.statusLabel
                     : (plan.applicationStatus.map(HikingPlanMemberLabels.participation) ?? plan.statusLabel))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(plan.needsAttention == true ? HikingHomeColor.ochre : HikingHomeColor.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(plan.needsAttention == true ? HikingHomeColor.sand : HikingHomeColor.moss, in: Capsule())
                if plan.needsAttention == true, let due = plan.actionDueAt {
                    Text(L10n.ui("确认截止 ") + HikingPlanMemberLabels.schedule(due, in: plan.timezone))
                        .font(.footnote).foregroundStyle(HikingHomeColor.ochre)
                }
            }
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }

    private func readLocalDraft() {
        localDraft = nil
        draftReadError = nil
        guard let id = api.accountID else { return }
        do {
            localDraft = try HikingPlanDraftStore(baseURL: api.baseURL, accountID: id, planID: nil).load()
        } catch {
            draftReadError = L10n.ui("读取本机草稿失败。{1}", "\(error.localizedDescription)")
        }
    }

    private var scopePicker: some View {
        Picker(L10n.ui("计划分类"), selection: $selection) {
            ForEach(Scope.allCases, id: \.self) { scope in
                Text(scope.shortTitle).tag(scope)
            }
        }
    }

    private func load(more: Bool = false) async {
        let nextCursor = more ? cursor : nil
        if more && (loading || nextCursor == nil) { return }
        generation = UUID()
        let key = generation
        let selected = selection
        if !more {
            cursor = nil
            let query = Query(accountID: api.accountID, scope: selected)
            if shown != query {
                items = []
                lastUpdated = nil
                shown = query
            }
            cachedBriefings = []
        }
        loading = true
        error = nil
        defer { if generation == key { loading = false } }
        guard let accountID = api.accountID else { return }
        do {
            let page: HikingPage<HikingPlan>
            if more {
                page = try await api.myPlans(scope: selected.rawValue, cursor: nextCursor)
            } else {
                page = try await api.planSnapshot(["mine", selected.rawValue]).refresh { saved in
                    guard generation == key, selection == selected, items.isEmpty else { return }
                    items = saved.items
                    lastUpdated = saved.savedAt
                } request: {
                    try await api.myPlans(scope: selected.rawValue)
                } items: { $0.items }
            }
            try Task.checkCancellation()
            guard generation == key, selection == selected else { return }
            if !more { items = []; lastUpdated = nil }
            let existing = Set(items.map(\.id))
            items += page.items.filter { !existing.contains($0.id) }
            cursor = page.nextCursor
        } catch {
            guard !Task.isCancelled, generation == key else { return }
            self.error = HikingPlanMemberLabels.message(error)
            let cache = HikingPlanBriefingCache(server: api.baseURL, accountID: accountID)
            if HikingPlanMemberLabels.canUseOfflineAfter(error) {
                cachedBriefings = cache.entries()
            } else if case let DestinationAPIError.http(status, _) = error, [401, 403].contains(status) {
                items = []
                cursor = nil
                lastUpdated = nil
                cache.clear()
            }
        }
    }

    private struct Query: Equatable {
        let accountID: Int64?
        let scope: Scope
    }

    private enum Scope: String, CaseIterable {
        case organized, joined, applications, drafts

        var symbol: String {
            switch self {
            case .organized: "calendar.badge.plus"
            case .joined: "person.2"
            case .applications: "person.crop.circle.badge.clock"
            case .drafts: "square.and.pencil"
            }
        }

        var shortTitle: String {
            switch self {
            case .organized: L10n.ui("发起")
            case .joined: L10n.ui("参加")
            case .applications: L10n.ui("报名")
            case .drafts: L10n.ui("草稿")
            }
        }

        var title: String {
            switch self {
            case .organized: L10n.ui("我发起的计划")
            case .joined: L10n.ui("我参加的计划")
            case .applications: L10n.ui("我的报名")
            case .drafts: L10n.ui("未发布草稿")
            }
        }

        var empty: String {
            switch self {
            case .organized: L10n.ui("还没有发起的计划。")
            case .joined: L10n.ui("还没有加入的行程。")
            case .applications: L10n.ui("还没有提交报名。")
            case .drafts: L10n.ui("还没有保存到账号的草稿。")
            }
        }
    }
}
