import SwiftUI

struct HikingPlanInviteManagerView: View {
    let api: DestinationAPI
    let plan: HikingPlan

    @State private var expiresAt = Date.now.addingTimeInterval(3600)
    @State private var generated: HikingPlanInvite?
    @State private var records: [HikingPlanInviteSummary] = []
    @State private var cursor: String?
    @State private var revoke: HikingPlanInviteSummary?
    @State private var sending = false
    @State private var error: String?
    @State private var key = UUID().uuidString

    private var maxExpiry: Date {
        min(plan.signupEndsAt ?? .distantFuture, .now.addingTimeInterval(30 * 24 * 3600))
    }

    var body: some View {
        List {
            Section {
                HikingPlanTripHeading(icon: "link", eyebrow: L10n.ui("仅受邀可见"), title: plan.displayTitle,
                                      detail: L10n.ui("通过邀请链接申请加入，报名由发起人审核。"))
            }
            Section(L10n.ui("生成邀请")) {
                if maxExpiry > .now {
                    DatePicker(L10n.ui("有效至"), selection: $expiresAt, in: Date.now...max(.now, maxExpiry))
                    Button(sending ? L10n.ui("处理中…") : L10n.ui("生成分享链接"), systemImage: "link.badge.plus") {
                        Task { await create() }
                    }
                    .disabled(sending || expiresAt <= .now || expiresAt > maxExpiry)
                } else {
                    Text(L10n.ui("报名已截止。")).foregroundStyle(.secondary)
                }
                if let generated {
                    ShareLink(item: generated.deepLink) { Label(L10n.ui("分享刚生成的邀请"), systemImage: "square.and.arrow.up") }
                }
            }
            Section(L10n.ui("已生成的邀请")) {
                ForEach(records) { item in
                    inviteRow(item)
                }
                if cursor != nil {
                    Button(L10n.ui("加载更多邀请")) { Task { await load(more: true) } }.disabled(sending)
                } else if records.isEmpty {
                    Text(L10n.ui("暂无邀请。")).foregroundStyle(.secondary)
                }
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .scrollContentBackground(.hidden)
        .background(HikingHomeColor.paper)
        .tint(HikingHomeColor.ink)
        .navigationTitle(L10n.ui("邀请链接"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.visible, for: .navigationBar)
        .task {
            let latest = maxExpiry
            expiresAt = latest > .now ? min(expiresAt, latest) : .now
            await load()
        }
        .onChange(of: expiresAt) { key = UUID().uuidString }
        .refreshable { await load() }
        .confirmationDialog(L10n.ui("撤销这个邀请链接？"), isPresented: Binding(
            get: { revoke != nil }, set: { if !$0 { revoke = nil } }
        ), titleVisibility: .visible, presenting: revoke) { item in
            Button(L10n.ui("撤销链接"), role: .destructive) { Task { await revokeLink(item) } }
            Button(L10n.ui("取消"), role: .cancel) {}
        } message: { _ in
            Text(L10n.ui("尚未加入的申请人将失去通过此链接访问的权限。"))
        }
    }

    private func inviteRow(_ item: HikingPlanInviteSummary) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            let expires = HikingPlanMemberLabels.date(item.expiresAt) ?? .distantPast
            Text(L10n.ui("有效至 ") + HikingPlanMemberLabels.schedule(expires, in: plan.timezone)).font(.subheadline)
            if item.revokedAt != nil {
                Label(L10n.ui("已撤销"), systemImage: "link.badge.minus").font(.caption).foregroundStyle(.secondary)
            } else if expires <= .now {
                Text(L10n.ui("已失效")).font(.caption).foregroundStyle(.secondary)
            } else {
                Button(L10n.ui("撤销邀请"), role: .destructive) { revoke = item }
                    .buttonStyle(.borderless)
                    .disabled(sending)
            }
        }
    }

    private func load(more: Bool = false) async {
        do {
            let next = try await api.planInvites(plan.id, cursor: more ? cursor : nil)
            try Task.checkCancellation()
            cursor = next.nextCursor
            if more {
                let ids = Set(records.map(\.id))
                records += next.items.filter { !ids.contains($0.id) }
            } else {
                records = next.items
            }
        } catch {
            if !Task.isCancelled { self.error = HikingPlanMemberLabels.message(error) }
        }
    }

    private func create() async {
        guard !sending else { return }
        error = nil
        sending = true
        defer { sending = false }
        do {
            generated = try await api.createPlanInvite(plan.id, expiresAt: expiresAt, key: key)
            key = UUID().uuidString
            await load()
        } catch {
            self.error = HikingPlanMemberLabels.message(error)
        }
    }

    private func revokeLink(_ item: HikingPlanInviteSummary) async {
        guard !sending else { return }
        sending = true
        error = nil
        defer { sending = false }
        do {
            try await api.revokePlanInvite(plan.id, id: item.id, key: UUID().uuidString)
            if generated?.id == item.id { generated = nil }
            await load()
        } catch {
            self.error = HikingPlanMemberLabels.message(error)
        }
    }
}
