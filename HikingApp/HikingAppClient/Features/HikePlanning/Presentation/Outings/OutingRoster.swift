import SwiftUI

struct OutingRoster: View {
    let api: DestinationAPI
    let place: OutingPlace
    let day: Date
    @Environment(\.hikingPlanningActions) private var planning
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss
    @State private var singles = false
    @State private var data: OutingData?
    var changed: (Date) -> Void = { _ in }
    @State private var editor: OutingPerson?
    @State private var room: ChatRoom?
    @State private var target: OutingPerson?
    @State private var teams = TrailTeamSession()
    @State private var creating = false
    @State private var created: TrailTeam?
    @State private var panel: TeamPanel?
    @State private var withdrawing: OutingData.Listing?
    @State private var error: String?
    @State private var busy = false
    @State private var visible = true
    @State private var key = UUID().uuidString
    @State private var reload = 0
    @State private var saved = false
    @State private var loadID = UUID()
    @Environment(\.scenePhase) private var phase
    private var mine: OutingPerson? { data?.people.first(where: \.mine) }
    private var joined: Bool { data?.teams.contains { $0.member } == true }

    var body: some View {
        roster.toolbar(.hidden, for: .navigationBar)
        .onAppear { teams.bind(runtime, recording: false) }
        .task(id: panel) {
            if panel != nil { await teams.run() }
        }
        .task(id: data?.teams.contains(where: { $0.pending }) == true && phase == .active) {
            while phase == .active && data?.teams.contains(where: { $0.pending }) == true {
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                if !busy && panel == nil && !creating { await load() }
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
        .sheet(isPresented: $creating, onDismiss: {
            guard let created else { return }
            teams.enter(created)
            self.created = nil
            panel = .invite
            refreshTeams()
        }) {
            NavigationStack {
                UnifiedTeamForm(session: teams, destinationID: place.id, destinationName: place.name,
                                day: OutingClock.wire.string(from: day)) { value in
                    created = value
                    creating = false
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { creating = false }
                    }
                }
            }
        }
        .sheet(item: $panel, onDismiss: {
            teams.close()
            refreshTeams()
        }) { page in
            TeamPanelView(panel: page, team: teams, enter: { id in
                let info = try await teams.fetch(planID: id)
                teams.enter(info)
            }, focus: { _ in }, follow: { _ in },
                          recordingMode: false)
        }
        .confirmationDialog("撤回入队申请？", isPresented: Binding(
            get: { withdrawing != nil }, set: { if !$0 { withdrawing = nil } }
        ), titleVisibility: .visible, presenting: withdrawing) { listing in
            Button("撤回申请", role: .destructive) { perform(listing, withdraw: true) }
            Button("取消", role: .cancel) {}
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
                if api.accountID != nil {
                    Button("我的队伍") { panel = .join }
                        .font(.subheadline.weight(.medium)).foregroundStyle(Color.outingGreen)
                        .frame(minHeight: 44).accessibilityIdentifier("outing.myTeams")
                }
                Button("关闭", systemImage: "xmark", role: .close) { dismiss() }
                    .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle)
                    .frame(minWidth: 44, minHeight: 44)
            }.padding(.horizontal).padding(.top, 20)
            if let data {
                if let pair = data.days.first?.myPair {
                    NavigationLink {
                        HikingChatConversation(roomID: pair.roomId)
                            .onDisappear { reload += 1; changed(day) }
                    } label: {
                        HStack {
                            Label("两人同行 · 我和" + pair.name, systemImage: "person.2.fill")
                            Spacer()
                            Text("继续聊天 ›").font(.subheadline)
                        }.padding().background(HikingHomeColor.moss, in: RoundedRectangle(cornerRadius: 16))
                    }
                }
                let teamCount = data.teams.count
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
        ForEach(data.teams) { teamRow($0) }
        if data.teams.isEmpty {
            Text("当天还没有公开队伍").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func registration(_ data: OutingData) -> some View {
        if api.accountID == nil {
            Button("登录查看同行") { dismiss(); planning.signIn() }.buttonStyle(OutingButton())
        } else if day >= OutingClock.today {
            let canRegister = mine == nil && !joined && data.days.first?.myPair == nil
            if canRegister {
                Toggle("公开单人登记", isOn: $visible).font(.subheadline).tint(Color.outingGreen)
                    .onChange(of: visible) { key = UUID().uuidString }
                Text(visible ? "公开后，登录用户可查看你的行程并私聊邀请你。" : "仅自己可见，只计入预计人数。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                if canRegister {
                    Button("单人前往") { Task { await register() } }
                        .buttonStyle(OutingButton(secondary: true)).accessibilityIdentifier("outing.register")
                }
                Button("创建队伍") { creating = true }.buttonStyle(OutingButton())
                    .accessibilityIdentifier("outing.createTeam")
            }
        }
    }

    @ViewBuilder private func peopleList(_ data: OutingData) -> some View {
        if let mine {
            personRow(mine)
            Divider()
        }
        let people = data.people.filter { !$0.mine }
        if !people.isEmpty {
            ForEach(people) { person in
                personRow(person)
                Divider()
            }
        } else if mine == nil {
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

    private func refreshTeams() {
        reload += 1
        changed(day)
    }

    private func teamRow(_ item: OutingData.Listing) -> some View {
        let full = item.size >= item.capacity
        let action = item.member ? "进入队伍" : item.pending ? "已申请" : full ? "已满员" : "申请加入"
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title).font(.headline)
                if let route = item.routeTitle { Text(route).font(.subheadline) }
                Label("\(item.size)/\(item.capacity) 人 · " + (item.departure ?? "时间待定"), systemImage: "person.2")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            Button(action) {
                if api.accountID == nil { dismiss(); planning.signIn() }
                else if item.pending { withdrawing = item }
                else { perform(item) }
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(Color.outingGreen)
            .disabled(full && !item.member && !item.pending)
            .accessibilityIdentifier("outing.team." + item.id)
        }
    }

    private func perform(_ item: OutingData.Listing, withdraw: Bool = false) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                if item.member {
                    let current = try await teams.fetch(planID: item.id)
                    teams.enter(current)
                    panel = .details
                } else {
                    _ = try await teams.join(planID: item.id, action: withdraw ? "withdraw" : "apply")
                    refreshTeams()
                }
            } catch { self.error = error.localizedDescription }
        }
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
            let hasTeam = result.teams.contains { $0.member }
            if data == nil || hasTeam != joined || pair?.id != data?.days.first?.myPair?.id {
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
