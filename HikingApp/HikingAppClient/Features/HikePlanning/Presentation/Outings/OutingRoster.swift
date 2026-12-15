import SwiftUI

struct OutingRoster: View {
    let api: DestinationAPI
    let place: OutingPlace
    let day: Date
    var invitingPlan: HikingPlan?
    @Environment(\.hikingPlanningActions) private var planning
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss
    @State private var singles = false
    @State private var data: OutingData?
    var changed: (Date) -> Void = { _ in }
    @State private var editor: OutingPerson?
    @State private var room: ChatRoom?
    @State private var target: OutingPerson?
    @State private var invitee: OutingPerson?
    @State private var error: String?
    @State private var busy = false
    @State private var sent = Set<String>()
    @State private var visible = true
    @State private var key = UUID().uuidString
    @State private var reload = 0
    @State private var saved = false
    @State private var loadID = UUID()
    @Environment(\.scenePhase) private var phase
    private var mine: OutingPerson? { data?.people.first(where: \.mine) }
    private var joined: Bool { data?.teams.contains { $0.role == "organizer" || $0.applicationStatus == "accepted" } == true }

    var body: some View {
        Group {
            if invitingPlan != nil {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(OutingClock.label.string(from: day)).bold()
                        if let data { peopleList(data) }
                        feedback
                    }.padding()
                }.navigationTitle("邀请同行")
            } else {
                roster.toolbar(.hidden, for: .navigationBar)
            }
        }
        .task(id: "\(reload)-\(phase)") { if phase == .active { await load() } }
        .sheet(item: $editor) { person in
            NavigationStack {
                OutingEditor(api: api, place: place, day: day, person: person, available: data?.routes) { date in
                    changed(date)
                    if date == day { data = nil; reload += 1 }
                }
            }
        }
        .sheet(item: $invitee) { person in
            if let invitingPlan {
                OutingInvitationForm(api: api, person: person, plan: invitingPlan) { sent.insert(person.id) }
                    .presentationDetents([.medium, .large])
            }
        }
        .navigationDestination(item: $room) { HikingChatConversation(roomID: $0.id, outing: target) }
        .onChange(of: room?.id) { old, new in
            if old != nil && new == nil { reload += 1; changed(day) }
        }
    }

    private var roster: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text(OutingClock.label.string(from: day)).font(.title.bold())
                    Text(place.name + (data.map { " · \($0.days.first?.count ?? 0) 人预计前往" } ?? ""))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭", systemImage: "xmark", role: .close) { dismiss() }
                    .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle)
                    .frame(minWidth: 44, minHeight: 44)
            }.padding(.horizontal).padding(.top, 20)
            if let data {
                let teamCount = data.teams.count + (data.days.first?.myPair == nil ? 0 : 1)
                OutingSegments(first: "队伍 \(teamCount)", second: "单人 \(data.days.first?.singles ?? 0)",
                               selection: $singles)
                    .padding(.horizontal).accessibilityIdentifier("outing.roster.tabs")
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        if singles { peopleList(data) }
                        else { teamList(data) }
                    }.padding()
                }.refreshable { await load() }
                feedback.padding(.horizontal)
                registration(data).padding(.horizontal).padding(.bottom, 8)
            } else {
                feedback.frame(maxWidth: .infinity)
                Spacer()
            }
        }
        .disabled(busy)
        .interactiveDismissDisabled(busy)
    }

    @ViewBuilder private var feedback: some View {
        if let error {
            Button(error + " · 重试") { reload += 1 }.font(.footnote)
        } else if data == nil {
            ProgressView("正在读取同行名单")
        }
    }

    @ViewBuilder private func teamList(_ data: OutingData) -> some View {
        if let pair = data.days.first?.myPair {
            NavigationLink {
                HikingChatConversation(roomID: pair.roomId)
                    .onDisappear { reload += 1; changed(day) }
            } label: {
                HStack {
                    Label("我的小队 · 我和" + pair.name, systemImage: "person.2.fill")
                    Spacer()
                    Text("继续聊天 ›").font(.subheadline)
                }.padding().background(HikingHomeColor.moss, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        ForEach(data.teams) { plan in
            NavigationLink {
                HikingPlanDetailView(api: api, planID: plan.id, onStart: planning.start, onSignIn: planning.signIn)
                    .onDisappear { reload += 1; changed(day) }
            } label: { teamRow(plan) }.buttonStyle(.plain)
        }
        if data.teams.isEmpty && data.days.first?.myPair == nil {
            Text("当天还没有公开队伍").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func registration(_ data: OutingData) -> some View {
        if mine == nil && !joined && data.days.first?.myPair == nil {
            if api.accountID == nil {
                Button("登录查看同行") { dismiss(); planning.signIn() }.buttonStyle(OutingButton())
            } else {
                Toggle("公开登记", isOn: $visible).font(.subheadline).tint(Color.outingGreen)
                    .onChange(of: visible) { key = UUID().uuidString }
                Text(visible ? "登录用户可看到头像、昵称和行程，可私聊并邀请你同行。" : "仅自己可见，只计入预计人数。")
                    .font(.caption).foregroundStyle(.secondary)
                Button(busy ? "处理中…" : "我也要去") { Task { await register() } }
                    .buttonStyle(OutingButton()).accessibilityIdentifier("outing.register")
            }
        }
    }

    @ViewBuilder private func peopleList(_ data: OutingData) -> some View {
        if invitingPlan == nil, let mine {
            personRow(mine)
            Divider()
        }
        let people = data.people.filter { !$0.mine && (invitingPlan == nil || $0.invites) }
        if !people.isEmpty {
            ForEach(people) { person in
                personRow(person)
                Divider()
            }
        } else if mine == nil || invitingPlan != nil {
            Text(api.accountID == nil ? "登录后查看单人名单" : "暂无公开的单人出行").foregroundStyle(.secondary).font(.subheadline)
        }
    }

    private func register() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await api.outing("solo", .init(destinationId: place.id, day: OutingClock.wire.string(from: day),
                                                visible: visible, invites: visible), key: key)
            key = UUID().uuidString
            saved = true
            data = nil
            changed(day)
            reload += 1
        } catch { self.error = outingError(error) }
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
                if let departure = p.departure { Text(String(departure.prefix(5)) + " 出发") }
                if let route = p.route { Text(route).foregroundStyle(.secondary) }
                if !p.note.isEmpty { Text(p.note) }
                if p.mine {
                    Text(p.visible ? "公开" : "仅自己可见").foregroundStyle(.secondary)
                    Button("编辑我的出行") { editor = p }
                } else if invitingPlan != nil {
                    Button(sent.contains(p.id) ? "已邀请" : "邀请入队") { invitee = p }
                        .buttonStyle(.borderedProminent).disabled(sent.contains(p.id))
                } else {
                    Button("聊一聊") { Task { await direct(p) } }
                        .buttonStyle(.borderedProminent).tint(Color.outingGreen)
                }
            }.font(.subheadline)
            Spacer()
        }
    }

    static func showSingles(teamCount: Int, hasTeam: Bool, registered: Bool) -> Bool {
        !hasTeam && (registered || teamCount == 0)
    }

    private func load() async {
        error = nil
        let request = UUID()
        loadID = request
        do {
            let result = try await api.outingCalendar(place, day)
            try Task.checkCancellation()
            guard request == loadID else { return }
            let pair = result.days.first?.myPair
            let hasTeam = pair != nil || result.teams.contains { $0.role == "organizer" || $0.applicationStatus == "accepted" }
            if data == nil || hasTeam != (joined || data?.days.first?.myPair != nil) || pair?.id != data?.days.first?.myPair?.id {
                singles = Self.showSingles(teamCount: result.teams.count, hasTeam: hasTeam,
                                           registered: result.people.contains(where: \.mine))
            }
            data = result
            saved = false
        }
        catch { if !Task.isCancelled && request == loadID { self.error = saved ? "已登记，名单刷新失败" : outingError(error) } }
    }

    private func direct(_ person: OutingPerson) async {
        busy = true
        defer { busy = false }
        do {
            let response = try await api.outing("contact", .init(id: person.id))
            guard let token = response.token else { throw DestinationAPIError.response }
            target = person
            room = try await runtime.api.post("direct/", body: ChatDirectInput(contactToken: token))
        } catch { self.error = outingError(error) }
    }
}

struct OutingInvitationForm: View {
    let api: DestinationAPI
    let person: OutingPerson
    let plan: HikingPlan
    let done: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var error: String?
    var body: some View {
        NavigationStack {
            Form {
                Text("邀请\(person.name) · \(person.destination)")
                Text(OutingClock.label.string(from: person.date))
                Text(plan.displayTitle)
                if let meet = plan.meetAt { Text(OutingClock.clock.string(from: meet) + " 集合") }
                if let error { Text(error).foregroundStyle(.red) }
                Button("发送邀请") {
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            try await api.outing("invite", .init(id: person.id, revision: person.revision,
                                                               planId: plan.id))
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
