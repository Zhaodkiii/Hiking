import SwiftUI

struct OutingRoster: View {
    let api: DestinationAPI
    let place: OutingPlace
    let day: Date
    var invitingPlan: HikingPlan?
    @Environment(\.hikingPlanningActions) private var planning
    @Environment(\.dismiss) private var dismiss
    @Environment(ChatRuntime.self) private var runtime
    @State private var data: OutingData?
    @State private var singles = false
    @State private var editor: Editor?
    @State private var room: ChatRoom?
    @State private var invitee: OutingPerson?
    @State private var error: String?
    @State private var busy = false
    @State private var sent = Set<String>()
    private struct Editor: Identifiable {
        let id = UUID()
        var team = false
        var person: OutingPerson?
    }
    private var mine: OutingPerson? { data?.people.first(where: \.mine) }
    private var joined: HikingPlan? {
        data?.teams.first { $0.role == "organizer" || $0.applicationStatus == "accepted" }
    }
    private var host: HikingPlan? {
        invitingPlan ?? data?.teams.first { $0.role == "organizer" && $0.joinState == "open" && ($0.seatsRemaining ?? 0) > 0 }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text(OutingClock.label.string(from: day)).font(.title.bold())
                    Text(place.name + (data.map { " · \($0.days.first?.count ?? 0) 人预计前往" } ?? ""))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭", systemImage: "xmark", role: .close) { dismiss() }.labelStyle(.iconOnly)
                    .buttonStyle(.bordered).buttonBorderShape(.circle)
            }.padding(.horizontal).padding(.top, 20)
            if let data {
                if invitingPlan == nil {
                    OutingSegments(first: "队伍 \(data.teams.count)", second: "单人 \(data.days.first?.singles ?? 0)", selection: $singles).padding(.horizontal)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        if singles || invitingPlan != nil {
                            if api.accountID == nil {
                                Button("登录查看单人名单") { dismiss(); planning.signIn() }
                            } else if data.people.isEmpty {
                                empty("暂无公开的单人出行")
                            } else {
                                ForEach(data.people) { person in
                                    personRow(person)
                                    Divider()
                                }
                            }
                        } else {
                            if data.teams.isEmpty { empty("当天还没有公开队伍") }
                            ForEach(data.teams) { plan in
                                NavigationLink {
                                    HikingPlanDetailView(api: api, planID: plan.id, onStart: planning.start, onSignIn: planning.signIn)
                                } label: { teamRow(plan) }.buttonStyle(.plain)
                                Divider()
                            }
                        }
                    }.padding()
                }.refreshable { await load() }
                if invitingPlan == nil {
                    HStack {
                        if api.accountID == nil {
                            Button("登录后参与同行") { dismiss(); planning.signIn() }.buttonStyle(OutingButton())
                        } else if let joined {
                            NavigationLink("查看我的队伍") {
                                HikingPlanDetailView(api: api, planID: joined.id, onStart: planning.start, onSignIn: planning.signIn)
                            }.buttonStyle(OutingButton())
                        } else {
                            Button(mine == nil ? "单人前往" : "我的出行") { editor = Editor(person: mine) }
                                .buttonStyle(OutingButton(secondary: true))
                            Button("发起组队") { editor = Editor(team: true, person: mine) }.buttonStyle(OutingButton())
                        }
                    }.padding(.horizontal).padding(.bottom, 8)
                }
            } else if error == nil {
                ProgressView().frame(maxWidth: .infinity)
                Spacer()
            }
            if let error {
                Button(error + " · 重试") { Task { await load() } }.font(.footnote).padding()
                if data == nil { Spacer() }
            }
        }
        .background(Color(uiColor: .systemBackground))
        .toolbar(.hidden, for: .navigationBar)
        .task { await load() }
        .sheet(item: $editor, onDismiss: { Task { await load() } }) { edit in
            NavigationStack {
                OutingEditor(api: api, place: place, day: day, person: edit.person, asTeam: edit.team)
            }
        }
        .sheet(item: $invitee) { person in
            OutingInvitationForm(api: api, person: person, plan: host) { sent.insert(person.id) }
                .presentationDetents([.medium, .large])
        }
        .navigationDestination(item: $room) { HikingChatConversation(roomID: $0.id) }
    }

    private func empty(_ title: String) -> some View {
        ContentUnavailableView(title, systemImage: "person.2", description: Text("可下拉刷新，或换个日期看看。"))
    }

    private func teamRow(_ plan: HikingPlan) -> some View {
        HStack(spacing: 12) {
            Image("HikingHomeHero").resizable().scaledToFill().frame(width: 78, height: 84).clipped()
                .clipShape(RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 6) {
                Text(plan.displayTitle).font(.headline)
                Text((plan.routeTitle ?? "线路待定") + " · " + (plan.meetAt.map { OutingClock.clock.string(from: $0) } ?? ""))
                Text(plan.publicMeetArea ?? "").foregroundStyle(.secondary)
                HStack {
                    let capacity = plan.maxPeople ?? 1
                    Label("\(capacity - (plan.seatsRemaining ?? 0))/\(capacity)人", systemImage: "person.2.fill")
                    Spacer()
                    Text(plan.allowedActions.contains("apply") ? (plan.autoAccept == true ? "直接加入" : "申请加入") :
                         plan.role == "organizer" ? "管理队伍" : plan.applicationStatus == "accepted" ? "已加入" :
                         plan.applicationStatus == "pending" ? "审核中" : plan.statusLabel)
                        .font(.caption.bold()).foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 7)
                        .background(Color.outingGreen, in: Capsule())
                }
            }.font(.subheadline)
        }.contentShape(Rectangle())
    }

    private func personRow(_ p: OutingPerson) -> some View {
        HStack(alignment: .top, spacing: 12) {
            AsyncImage(url: p.avatarUrl.flatMap(URL.init(string:))) { image in image.resizable().scaledToFill() } placeholder: {
                Text(String(p.name.prefix(1))).font(.title3.bold()).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(HikingHomeColor.moss)
            }.frame(width: 52, height: 52).clipShape(Circle())
            VStack(alignment: .leading, spacing: 8) {
                Text(p.name + (p.mine ? "（我）" : "")).font(.headline)
                Text((p.departure.map { String($0.prefix(5)) } ?? "时间待定") + " · " + (p.route ?? "线路待定"))
                    .foregroundStyle(.secondary)
                if !p.note.isEmpty { Text(p.note) }
                if p.mine {
                    Button("管理我的出行") { editor = Editor(person: p) }
                } else {
                    HStack {
                        Button("聊一聊") { Task { await direct(p) } }.buttonStyle(.bordered)
                        if p.invites && (joined == nil || host != nil) {
                            Button(sent.contains(p.id) ? "已邀请" : "邀请同行") { invitee = p }
                                .buttonStyle(.borderedProminent).tint(Color.outingGreen).disabled(sent.contains(p.id))
                        }
                    }.disabled(busy)
                }
            }.font(.subheadline)
            Spacer()
        }
    }

    private func load() async {
        error = nil
        do { data = try await api.outingCalendar(place, day) }
        catch { if !Task.isCancelled { self.error = outingError(error) } }
    }

    private func direct(_ person: OutingPerson) async {
        busy = true
        defer { busy = false }
        do {
            let response = try await api.outing("contact", .init(id: person.id))
            guard let token = response.token else { throw DestinationAPIError.response }
            room = try await runtime.api.post("direct/", body: ChatDirectInput(contactToken: token))
        } catch { self.error = outingError(error) }
    }
}

private struct OutingInvitationForm: View {
    let api: DestinationAPI
    let person: OutingPerson
    let plan: HikingPlan?
    let done: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var departure = OutingClock.time(nil)
    @State private var busy = false
    @State private var error: String?
    var body: some View {
        NavigationStack {
            Form {
                Text("邀请\(person.name) · \(person.destination)")
                Text(OutingClock.label.string(from: person.date))
                if let plan {
                    Text(plan.displayTitle)
                    if let meet = plan.meetAt { Text(OutingClock.clock.string(from: meet) + " 集合") }
                } else {
                    if let time = person.departure { Text(String(time.prefix(5)) + " 出发") }
                    else { DatePicker("出发时间", selection: $departure, displayedComponents: .hourAndMinute) }
                    Text("对方接受后将组建两人队伍，由你担任队长。集合地点在群聊中商定。").font(.footnote)
                }
                if let error { Text(error).foregroundStyle(.red) }
                Button("发送邀请") {
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            try await api.outing("invite", .init(id: person.id, revision: person.revision,
                                                               departure: OutingClock.clock.string(from: departure), planId: plan?.id))
                            done()
                            dismiss()
                        } catch { self.error = outingError(error) }
                    }
                }.disabled(busy)
            }.navigationTitle("邀请同行").navigationBarTitleDisplayMode(.inline)
                .environment(\.timeZone, OutingClock.calendar.timeZone)
        }
    }
}
