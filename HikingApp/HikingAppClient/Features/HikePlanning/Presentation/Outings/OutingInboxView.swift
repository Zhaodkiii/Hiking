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

struct OutingInboxView: View {
    let api: DestinationAPI
    @Environment(\.hikingPlanningActions) private var planning
    @State private var items: [OutingInbox.Invitation] = []
    @State private var loading = true
    @State private var busy = false
    @State private var error: String?
    @State private var chat: String?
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
                VStack(alignment: .leading, spacing: 12) {
                    Text(item.incoming ? "\(item.name) 邀请你同行" : "已邀请 \(item.name)").font(.headline)
                    Text(item.destination + " · " + item.title)
                    Label(item.day + "  " + (item.departure.map { String($0.prefix(5)) } ?? "时间待定"), systemImage: "calendar")
                    if let route = item.route, !route.isEmpty { Label(route, systemImage: "map") }
                    if let area = item.area { Label(area, systemImage: "mappin") }
                    if let room = item.roomId {
                        NavigationLink(item.state == "accepted" ? "两人小队 · 继续聊天" : "在私聊中查看邀请") {
                            HikingChatConversation(roomID: room, invitationID: item.id)
                        }
                    } else if item.state == "pending" && item.incoming {
                        Text(item.pair == true ? "接受后将组成两人队伍。" : "接受后将直接加入该队伍。")
                            .foregroundStyle(.secondary).font(.footnote)
                        HStack {
                            Button("婉拒") { respond(item, false) }.buttonStyle(OutingButton(secondary: true))
                            Button("接受邀请") { respond(item, true) }.buttonStyle(OutingButton())
                        }.disabled(busy)
                    } else if item.state == "pending" {
                        HStack {
                            Text("等待回应").foregroundStyle(.secondary)
                            Spacer()
                            Button("撤回邀请") { respond(item, false) }.buttonStyle(.borderless).disabled(busy)
                        }
                    } else if let id = item.planId {
                        NavigationLink("查看行程") {
                            HikingPlanDetailView(api: api, planID: id, onStart: planning.start, onSignIn: planning.signIn)
                        }
                    } else {
                        Text(item.state == "declined" ? "已婉拒" : "等待回应").foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 8)
            }
        }
        .navigationTitle("同行邀请")
        .navigationDestination(item: $chat) { HikingTeamChatLink(planID: $0) }
        .task { await reload() }
        .refreshable { await reload() }
    }

    private func reload() async {
        error = nil
        defer { loading = false }
        do { items = try await api.outingInbox().invitations }
        catch { if !Task.isCancelled { self.error = outingError(error) } }
    }

    private func respond(_ item: OutingInbox.Invitation, _ accept: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let result = try await api.outing(accept ? "accept" : item.incoming ? "decline" : "revoke", .init(id: item.id))
                await reload()
                chat = result.planId
            } catch {
                await reload()
                self.error = outingError(error)
            }
        }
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
