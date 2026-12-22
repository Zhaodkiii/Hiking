import SwiftUI

struct OutingInvitationLink: View {
    @Environment(\.hikingPlanningActions) private var planning
    @Environment(\.scenePhase) private var phase
    @State private var pending = 0
    var body: some View {
        if let api = planning.api, api.accountID != nil {
            NavigationLink {
                OutingInboxView(api: api)
            } label: {
                Label("同行邀请", systemImage: "person.2.badge.plus")
            }
            .badge(pending)
            .task(id: "\(api.accountID ?? 0)-\(phase)") {
                guard phase == .active else { return }
                pending = 0
                while !Task.isCancelled {
                    if let result = try? await api.outingInbox(), !Task.isCancelled {
                        pending = result.invitations.filter { $0.incoming && $0.state == "pending" }.count
                    }
                    try? await Task.sleep(for: .seconds(45))
                }
            }
        }
    }
}

struct OutingNoticeRow: View {
    let item: OutingInbox.Invitation
    static func stateLabel(_ item:OutingInbox.Invitation) -> String {
        switch item.state {
        case "pending": item.incoming ? "待你处理" : "等待对方确认"
        case "accepted": "已同意同行"
        case "declined": "已婉拒"
        case "revoked": "邀请已撤回"
        case "left": "已取消同行"
        default: "邀请已失效"
        }
    }
    var body: some View {
                VStack(alignment: .leading, spacing: 12) {
                    Text(item.incoming ? "\(item.name) 邀请你同行" : "已邀请 \(item.name)").font(.headline)
                    Text(Self.stateLabel(item)).font(.subheadline).foregroundStyle(.secondary)
                    Text(item.destination + " · " + item.title)
                    Label(item.day + "  " + (item.departure.map { String($0.prefix(5)) } ?? "时间待定"), systemImage: "calendar")
                    if let room = item.roomId {
                        NavigationLink(item.state == "accepted" ? "两人同行 · 继续聊天" : "在私聊中查看邀请") {
                            HikingChatConversation(roomID: room, invitationID: item.id)
                        }
                    }
                }.padding(.vertical, 8)
    }
}

struct OutingInboxView: View {
    let api: DestinationAPI
    var focusID: String?
    @State private var items: [OutingInbox.Invitation] = []
    @State private var loading = true
    @State private var error: String?
    var body: some View {
        List {
            if loading { ProgressView() }
            if let error {
                Text(error).foregroundStyle(.secondary)
                Button("重新加载") { Task { await reload() } }
            } else if items.isEmpty && !loading {
                ContentUnavailableView("暂无同行邀请", systemImage: "person.2", description: Text("在地点详情的同行日历中挑选日期，邀请伙伴。"))
            }
            ForEach(items) { item in
                OutingNoticeRow(item:item)
            }
        }
        .navigationTitle("同行邀请")
        .task { await reload() }
        .refreshable { await reload() }
    }

    private func reload() async {
        error = nil
        defer { loading = false }
        do {
            items = try await api.outingInbox().invitations
            if let focusID, let index = items.firstIndex(where:{ $0.id == focusID }) {
                let match = items.remove(at:index)
                items.insert(match,at:0)
            }
        }
        catch { if !Task.isCancelled { self.error = outingError(error) } }
    }

}

struct OutingMyTrips: View {
    let api: DestinationAPI
    var firstOnly = false
    @State private var items: [OutingPerson] = []
    @State private var pairs: [OutingInbox.Invitation] = []
    @State private var selected: OutingPerson?
    @State private var error: String?
    @State private var refresh = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(pairs.prefix(firstOnly ? 1 : pairs.count)) { pair in
                if let room = pair.roomId {
                    NavigationLink {
                        HikingChatConversation(roomID: room, invitationID: pair.id)
                    } label: {
                        Label(pair.destination + " · " + pair.day + " · 与" + pair.name + "同行", systemImage: "person.2.fill")
                    }
                }
            }
            ForEach(items.prefix(firstOnly ? (pairs.isEmpty ? 1 : 0) : items.count)) { item in
                Button { selected = item } label: {
                    HStack {
                        Image(systemName: "person.crop.circle").font(.title2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.destination + " · 单人前往").font(.headline)
                            Text(OutingClock.label.string(from: item.date) + "  " + (item.departure.map { String($0.prefix(5)) } ?? "时间待定"))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote)
                    }.padding(14).background(HikingHomeColor.moss, in: RoundedRectangle(cornerRadius: 16))
                }.buttonStyle(.plain)
            }
            if let error, !firstOnly { Button(error + " · 重试") { refresh += 1 } }
        }
        .task(id: "\(api.accountID ?? 0)-\(refresh)") {
            do {
                let result = try await api.outingInbox()
                items = result.people
                pairs = result.invitations.filter { $0.roomId != nil && $0.state == "accepted" }
                error = nil
            } catch { if !Task.isCancelled { self.error = outingError(error) } }
        }
        .sheet(item: $selected, onDismiss: { refresh += 1 }) { item in
            NavigationStack { OutingEditor(api: api, place: item.place, day: item.date, person: item) }
        }
    }
}
