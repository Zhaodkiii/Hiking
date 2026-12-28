import SwiftUI

struct HikingPlanNoticesView: View {
    let api: DestinationAPI
    let onStart: (String, String?, HikingPublishedRoute?) -> Void
    let onSignIn: () -> Void

    @State private var items: [HikingPlanNotice] = []
    @State private var cursor: String?
    @State private var seen: Set<String> = []
    @State private var error: String?
    @State private var loading = false
    @State private var requestID = UUID()

    var body: some View {
        List {
            if items.isEmpty && loading { ProgressView(L10n.ui("正在读取通知")) }
            if items.isEmpty && !loading && error == nil {
                ContentUnavailableView(L10n.ui("还没有行程通知"), systemImage: "bell")
            }
            ForEach(items) { item in
                if let planID = item.planId, UUID(uuidString: planID) != nil {
                    NavigationLink {
                        HikingPlanDetailView(api: api, planID: planID, onStart: onStart, onSignIn: onSignIn)
                            .task { await markRead(item) }
                    } label: { row(item) }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        row(item)
                        if isUnread(item) { Button(L10n.ui("标记为已读")) { Task { await markRead(item) } } }
                    }
                }
            }
            .listRowBackground(HikingHomeColor.surface)
            if cursor != nil {
                Button(L10n.ui("加载更多通知")) { Task { await load(more: true) } }.disabled(loading)
            }
            if let error {
                Text(error).foregroundStyle(.secondary)
                Button(L10n.ui("重新加载")) { Task { await load() } }.disabled(loading)
            }
        }
        .scrollContentBackground(.hidden)
        .background(HikingHomeColor.paper)
        .tint(HikingHomeColor.ink)
        .navigationTitle(L10n.ui("行程通知"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.visible, for: .navigationBar)
        .task(id: api.accountID) {
            items = []
            seen = []
            cursor = nil
            await load()
        }
        .refreshable { await load() }
    }

    private func row(_ item: HikingPlanNotice) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: isUnread(item) ? "bell.badge.fill" : "bell")
                .font(.body.weight(.medium))
                .foregroundStyle(HikingHomeColor.ink)
                .frame(width: 40, height: 40)
                .background(isUnread(item) ? HikingHomeColor.moss : HikingHomeColor.paper, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title).font(.headline)
                Text(item.message).font(.subheadline).foregroundStyle(HikingHomeColor.muted)
                if let timestamp = HikingPlanMemberLabels.date(item.createdAt) {
                    Text(timestamp.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(HikingHomeColor.muted)
                }
            }
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isUnread(item) ? L10n.ui("未读") : L10n.ui("已读"))
    }

    private func isUnread(_ item: HikingPlanNotice) -> Bool {
        item.readAt == nil && !seen.contains(item.id)
    }

    private func markRead(_ item: HikingPlanNotice) async {
        guard isUnread(item) else { return }
        do {
            try await api.readPlanNotice(item.id, key: UUID().uuidString)
            seen.insert(item.id)
            NoticeHub.shared.current?.changeHint()
        } catch {
            if !Task.isCancelled { self.error = HikingPlanMemberLabels.message(error) }
        }
    }

    private func load(more: Bool = false) async {
        if more && (loading || cursor == nil) { return }
        let request = UUID()
        requestID = request
        loading = true
        error = nil
        defer { if request == requestID { loading = false } }
        do {
            let page = try await api.planNotices(cursor: more ? cursor : nil)
            try Task.checkCancellation()
            guard request == requestID else { return }
            if more {
                let known = Set(items.map(\.id))
                items += page.items.filter { !known.contains($0.id) }
            } else {
                items = page.items
            }
            cursor = page.nextCursor
        } catch {
            if !Task.isCancelled && request == requestID { self.error = HikingPlanMemberLabels.message(error) }
        }
    }
}
