import SwiftUI

struct HikingPlanOrganizerView: View {
    let api: DestinationAPI
    let initial: HikingPlan

    @State private var current: HikingPlan?
    @State private var applications: [HikingPlanApplication] = []
    @State private var cursor: String?
    @State private var loading = false
    @State private var sending = false
    @State private var error: String?
    @State private var editNote: Action?
    @State private var approving: HikingPlanApplication?
    @State private var requestKeys: [String: String] = [:]

    private var plan: HikingPlan { current ?? initial }

    var body: some View {
        List {
            Section {
                HikingPlanTripHeading(icon: "person.2", eyebrow: plan.statusLabel, title: plan.displayTitle,
                                      detail: plan.seatsRemaining.map { "剩余 \($0) 个席位" })
            }
            if plan.allowedActions.contains("manage") {
                applicationsByStatus
                organizerActions
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .scrollContentBackground(.hidden)
        .background(HikingHomeColor.paper)
        .tint(HikingHomeColor.ink)
        .navigationTitle("管理队伍")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.visible, for: .navigationBar)
        .task(id: api.accountID) { await refresh() }
        .refreshable { await refresh() }
        .confirmationDialog("确认通过这份报名？", isPresented: Binding(get:{ approving != nil },set:{ if !$0 { approving = nil } }), titleVisibility:.visible,presenting:approving) { application in
            Button("确认通过") { Task { await run(.approve(application.id)) } }
            Button("取消",role:.cancel) {}
        } message: { application in
            Text("通过后，\(application.user?.displayName ?? "该申请人") 将加入当前行程。")
        }
        .sheet(item: $editNote) { action in
            HikingPlanOrganizerNoteForm(title: action.title, requiresText: action.requiresText,
                                        destructive: action != .announce) { reason in
                try await perform(action, note: reason)
            }
        }
    }

    @ViewBuilder private var applicationsByStatus: some View {
        if applications.isEmpty {
            Section("报名") {
                if loading { ProgressView("查询报名") }
                else { Text("暂无报名。").foregroundStyle(.secondary) }
            }
        }
        ForEach(["pending", "accepted", "reconfirm", "rejected", "withdrawn", "removed", "expired"], id: \.self) { status in
            let grouped = applications.filter { $0.status == status && $0.user?.id != plan.organizer?.id }
            if !grouped.isEmpty {
                Section(HikingPlanMemberLabels.participation(status) + " · " + String(grouped.count)) {
                    ForEach(grouped) { application in applicantRow(application) }
                }
            }
        }
        if cursor != nil {
            Section {
                Button("加载更多报名") { Task { await loadMore() } }.disabled(loading || sending)
            }
        }
    }

    private func applicantRow(_ application: HikingPlanApplication) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Image(systemName: "person.fill")
                    .font(.subheadline)
                    .foregroundStyle(HikingHomeColor.ink)
                    .frame(width: 34, height: 34)
                    .background(HikingHomeColor.moss, in: Circle())
                    .accessibilityHidden(true)
                Text(application.user?.displayName ?? "参与者").font(.headline)
            }
            if let note = application.note, !note.isEmpty { Text(note).foregroundStyle(.secondary) }
            if let due = HikingPlanMemberLabels.date(application.reconfirmDueAt) {
                Text("确认截止 " + HikingPlanMemberLabels.schedule(due, in: plan.timezone))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if canManageMembers {
                applicantActions(application)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private func applicantActions(_ application: HikingPlanApplication) -> some View {
        let allowed = application.allowedActions ?? []
        if application.status == "pending" {
            HStack {
                if allowed.contains("approve") {
                    Button("通过") { approving = application }
                        .buttonStyle(.borderedProminent)
                        .tint(HikingHomeColor.pine)
                        .foregroundStyle(HikingHomeColor.cream)
                        .accessibilityIdentifier("hiking.plan.approve.\(application.id)")
                        .disabled(sending)
                }
                if allowed.contains("reject") {
                    Button("拒绝", role: .destructive) { editNote = .reject(application.id) }
                        .buttonStyle(.bordered)
                        .disabled(sending)
                }
            }
            if application.itineraryRevision != plan.itineraryRevision {
                Text("等待申请人确认最新安排").font(.caption).foregroundStyle(.secondary)
            }
        } else if allowed.contains("remove") {
            Button("移出成员", role: .destructive) { editNote = .remove(application.id) }
                .buttonStyle(.bordered)
                .disabled(sending)
        }
    }

    private var canManageMembers: Bool {
        ["scheduled", "confirmed"].contains(plan.lifecycle) && plan.joinState != "locked"
    }

    @ViewBuilder private var organizerActions: some View {
        Section("管理操作") {
            if plan.allowedActions.contains("confirm") {
                Button("确认成行", systemImage: "checkmark.seal") { Task { await run(.confirm) } }
                    .accessibilityIdentifier("hiking.plan.confirm")
                    .disabled(sending)
            }
            if plan.allowedActions.contains("close_signup") {
                Button("停止新报名", systemImage: "person.crop.circle.badge.minus") { Task { await run(.close) } }
                    .disabled(sending)
            }
            if canManageMembers {
                Button("发布队内公告", systemImage: "megaphone") { editNote = .announce }
                    .disabled(sending)
                if plan.visibility == "invite" {
                    NavigationLink("管理邀请链接") { HikingPlanInviteManagerView(api: api, plan: plan) }
                }
            }
            if plan.allowedActions.contains("cancel") {
                Button("取消出发计划", role: .destructive) { editNote = .cancel }
                    .disabled(sending)
            }
        }
    }

    private func refresh() async {
        loading = true
        defer { loading = false }
        do {
            let latest = try await api.plan(initial.id)
            try Task.checkCancellation()
            current = latest
            guard latest.allowedActions.contains("manage") else {
                applications = []
                cursor = nil
                return
            }
            let page = try await api.planApplications(initial.id, status: "", cursor: nil)
            try Task.checkCancellation()
            applications = page.items
            cursor = page.nextCursor
        } catch {
            if !Task.isCancelled { self.error = HikingPlanMemberLabels.message(error) }
        }
    }

    private func loadMore() async {
        guard let cursor, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let next = try await api.planApplications(initial.id, status: "", cursor: cursor)
            let ids = Set(applications.map(\.id))
            applications += next.items.filter { !ids.contains($0.id) }
            self.cursor = next.nextCursor
        } catch {
            if !Task.isCancelled { self.error = HikingPlanMemberLabels.message(error) }
        }
    }

    private func run(_ action: Action) async {
        do {
            try await perform(action, note: "")
        } catch DestinationAPIError.http(409, _) {
            self.error = "报名或行程已更新，可能已由其他设备处理，请核对最新状态。"
        } catch {
            self.error = HikingPlanMemberLabels.message(error)
        }
    }

    private func perform(_ action: Action, note: String) async throws {
        guard !sending else { return }
        sending = true
        error = nil
        defer { sending = false }
        let operation = "\(action.id)-\(plan.revision)-\(note)"
        let key = requestKeys[operation] ?? UUID().uuidString
        requestKeys[operation] = key
        let planID = plan.id
        let revision = plan.revision
        do {
            switch action {
            case .approve(let applicationID):
                try await api.decidePlanApplication(planID, applicationID: applicationID, decision: "approve",
                                                    revision: revision, reason: nil, key: key)
            case .reject(let applicationID):
                try await api.decidePlanApplication(planID, applicationID: applicationID, decision: "reject",
                                                    revision: revision, reason: note, key: key)
            case .remove(let applicationID):
                try await api.removePlanParticipant(planID, applicationID: applicationID, revision: revision,
                                                  reason: note, key: key)
            case .confirm, .close, .cancel:
                try await api.changePlanState(planID, action: action.id, revision: revision,
                                              reason: action == .cancel ? note : nil, key: key)
            case .announce:
                try await api.createPlanAnnouncement(planID, body: note, key: key)
            }
            requestKeys.removeValue(forKey: operation)
            if action == .cancel, let accountID = api.accountID {
                HikingPlanBriefingCache(server: api.baseURL, accountID: accountID).remove(planID)
            }
            await refresh()
        } catch {
            if case DestinationAPIError.http(409, _) = error { await refresh() }
            throw error
        }
    }

    private enum Action: Identifiable, Equatable {
        case approve(String), reject(String), remove(String), confirm, close, cancel, announce

        var id: String {
            switch self {
            case .approve(let id): "approve-\(id)"
            case .reject(let id): "reject-\(id)"
            case .remove(let id): "remove-\(id)"
            case .confirm: "confirm"
            case .close: "close-signup"
            case .cancel: "cancel"
            case .announce: "announce"
            }
        }

        var title: String {
            switch self {
            case .approve: "通过报名"
            case .reject: "拒绝报名"
            case .remove: "移出成员"
            case .confirm: "确认成行"
            case .close: "停止新报名"
            case .cancel: "取消出发计划"
            case .announce: "发布队内公告"
            }
        }

        var requiresText: Bool {
            switch self {
            case .reject, .confirm, .close, .approve: false
            case .remove, .cancel, .announce: true
            }
        }
    }
}

private struct HikingPlanOrganizerNoteForm: View {
    let title: String
    let requiresText: Bool
    let destructive: Bool
    let submit: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var reason = ""
    @State private var sending = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section(destructive ? "变更原因" : "公告内容") {
                    TextField(requiresText ? "请填写" : "选填", text: $reason, axis: .vertical)
                        .lineLimit(3...7)
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .scrollContentBackground(.hidden)
            .background(HikingHomeColor.paper)
            .tint(HikingHomeColor.ink)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("返回") { dismiss() }.disabled(sending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sending ? "提交中…" : "确认", role: destructive ? .destructive : nil) {
                        Task { await confirm() }
                    }
                    .disabled(sending || (requiresText && trimmed.isEmpty) || trimmed.count > (destructive ? 300 : 1000))
                }
            }
        }
        .interactiveDismissDisabled(sending)
    }

    private var trimmed: String { reason.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func confirm() async {
        sending = true
        error = nil
        defer { sending = false }
        do {
            try await submit(trimmed)
            dismiss()
        } catch {
            self.error = HikingPlanMemberLabels.message(error)
        }
    }
}
