import SwiftUI

struct OutingRoster: View {
    let api: DestinationAPI
    let place: OutingPlace
    let day: Date
    var initialRoute: HikingPublishedRoute?
    @Environment(\.hikingPlanningActions) private var planning
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss
    @State private var singles = false
    @State private var data: OutingData?
    var changed: (Date) -> Void = { _ in }
    @State private var editor: OutingPerson?
    @State private var room: ChatRoom?
    @State private var target: OutingPerson?
    @State private var creating = false
    @State private var showingPlans = false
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
        .task(id: "\(reload)-\(phase)") { if phase == .active { await load() } }
        .sheet(item: $editor) { person in
            NavigationStack {
                OutingEditor(api: api, place: place, day: day, person: person, available: data?.routes) { date in
                    changed(date)
                    if date == day { data = nil; reload += 1 }
                }
            }
        }
        .sheet(isPresented: $creating, onDismiss: refreshTeams) {
            NavigationStack {
                HikingPlanEditorView(api: api, initialRoute: initialRoute, initialPlace: place, initialDay: day)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(L10n.ui("关闭")) { creating = false }
                        }
                    }
            }
        }
        .navigationDestination(isPresented: $showingPlans) {
            HikingMyPlansView(api: api, onStart: planning.start, onSignIn: planning.signIn)
                .onDisappear(perform: refreshTeams)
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
                    if initialRoute != nil {
                        DatePicker(L10n.ui("出发日期"), selection: Binding(get: { day }, set: {
                            changed(OutingClock.calendar.startOfDay(for: $0))
                        }), in: OutingClock.today...OutingClock.last, displayedComponents: .date)
                        .labelsHidden().environment(\.timeZone, OutingClock.calendar.timeZone).disabled(busy)
                    } else {
                        Text(OutingClock.label.string(from: day)).font(.title.bold())
                    }
                    Text(place.name + (data.map { L10n.ui(" · {1} 人预计前往", "\($0.days.first?.count ?? 0)") } ?? ""))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if api.accountID != nil {
                    Button(L10n.ui("我的计划")) { showingPlans = true }
                        .font(.subheadline.weight(.medium)).foregroundStyle(Color.outingGreen)
                        .frame(minHeight: 44).accessibilityIdentifier("outing.myTeams")
                }
                Button(L10n.ui("关闭"), systemImage: "xmark", role: .close) { dismiss() }
                    .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle)
                    .frame(minWidth: 44, minHeight: 44)
            }.padding(.horizontal).padding(.top, 20)
            if let initialRoute { Label(initialRoute.detailTitle, systemImage: "point.topleft.down.to.point.bottomright.curvepath").font(.subheadline).padding(.horizontal) }
            if let data {
                if let initialRoute, let mine, mine.routeId != initialRoute.versionId {
                    Button(L10n.ui("当天已登记其他行程 · 修改登记")) { editor = mine }
                }
                if let pair = data.days.first?.myPair {
                    NavigationLink {
                        HikingChatConversation(roomID: pair.roomId)
                            .onDisappear { reload += 1; changed(day) }
                    } label: {
                        HStack {
                            Label(L10n.ui("两人同行 · 我和") + pair.name, systemImage: "person.2.fill")
                            Spacer()
                            Text(L10n.ui("继续聊天 ›")).font(.subheadline)
                        }.padding().background(HikingHomeColor.moss, in: RoundedRectangle(cornerRadius: 16))
                    }
                }
                let teamCount = teams(data).count
                let soloCount = initialRoute == nil ? (data.days.first?.singles ?? 0) : people(data).count
                OutingSegments(first: L10n.ui("计划 {1}", "\(teamCount)"), second: L10n.ui("单人 {1}", "\(soloCount)"),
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
            Button(error + L10n.ui(" · 重试")) { reload += 1 }.font(.footnote)
        } else if data == nil {
            ProgressView(L10n.ui("正在读取同行名单"))
        }
    }

    // Registration and membership constraints apply across the entire destination.
    private func teams(_ data: OutingData) -> [OutingData.Listing] {
        guard let initialRoute else { return data.teams }
        return data.teams.filter { $0.routeId == initialRoute.versionId }
    }

    private func people(_ data: OutingData) -> [OutingPerson] {
        guard let initialRoute else { return data.people }
        return data.people.filter { $0.routeId == initialRoute.versionId }
    }

    @ViewBuilder private func teamList(_ data: OutingData) -> some View {
        ForEach(teams(data)) { teamRow($0) }
        if teams(data).isEmpty {
            Text(L10n.ui("当天暂无可见计划")).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func registration(_ data: OutingData) -> some View {
        if api.accountID == nil {
            Button(L10n.ui("登录查看同行")) { dismiss(); planning.signIn() }.buttonStyle(OutingButton())
        } else if day >= OutingClock.today {
            let canRegister = mine == nil && !joined && data.days.first?.myPair == nil
            if canRegister {
                Toggle(L10n.ui("公开单人登记"), isOn: $visible).font(.subheadline).tint(Color.outingGreen)
                    .onChange(of: visible) { key = UUID().uuidString }
                Text(visible ? L10n.ui("公开后，登录用户可查看你的行程并私聊邀请你。") : L10n.ui("仅自己可见，只计入预计人数。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                if canRegister {
                    Button(L10n.ui("单人前往")) { Task { await register() } }
                        .buttonStyle(OutingButton(secondary: true)).accessibilityIdentifier("outing.register")
                }
                Button(L10n.ui("发起计划")) { creating = true }.buttonStyle(OutingButton())
                    .accessibilityIdentifier("outing.createTeam")
            }
        }
    }

    @ViewBuilder private func peopleList(_ data: OutingData) -> some View {
        let matching = people(data)
        if let mine = matching.first(where: \.mine) {
            personRow(mine)
            Divider()
        }
        let people = matching.filter { !$0.mine }
        if !people.isEmpty {
            ForEach(people) { person in
                personRow(person)
                Divider()
            }
        } else if matching.isEmpty {
            Text(api.accountID == nil ? L10n.ui("登录后查看单人名单") : L10n.ui("暂无公开的单人出行")).foregroundStyle(.secondary).font(.subheadline)
        }
    }

    private func register() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await api.outing("solo", .init(destinationId: place.id, day: OutingClock.wire.string(from: day),
                                                routeId: initialRoute?.versionId, visible: visible, invites: visible), key: key)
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
        NavigationLink {
            HikingPlanDetailView(api: api, planID: item.id, onStart: planning.start, onSignIn: planning.signIn)
                .onDisappear(perform: refreshTeams)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title).font(.headline)
                    if let route = item.routeTitle { Text(route).font(.subheadline) }
                    Label(L10n.ui("{1}/{2} 人 · ", "\(item.size)", "\(item.capacity)") + (item.departure ?? L10n.ui("时间待定")), systemImage: "person.2")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                if item.visibility == "invite" {
                    Label(L10n.ui("仅限邀请"), systemImage: "lock.fill")
                        .font(.subheadline)
                        .foregroundStyle(Color.outingGreen)
                } else {
                    Text(item.member ? L10n.ui("已加入") : item.pending ? L10n.ui("已申请") : item.size >= item.capacity ? L10n.ui("已满员") : L10n.ui("查看计划"))
                        .foregroundStyle(Color.outingGreen)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("outing.team." + item.id)
    }

    private func personRow(_ p: OutingPerson) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Text(String(p.name.prefix(1))).font(.title3.bold()).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(HikingHomeColor.moss)
                AvatarPhoto(url: p.avatarUrl)
            }.frame(width: 52, height: 52).clipShape(Circle())
            VStack(alignment: .leading, spacing: 8) {
                Text(p.name + (p.mine ? L10n.ui("（我）") : "")).font(.headline)
                if let departure = p.departure { Text(String(departure.prefix(5)) + L10n.ui(" 出发")) }
                if let route = p.route { Text(route).foregroundStyle(.secondary) }
                if !p.note.isEmpty { Text(p.note) }
                if p.mine {
                    Text(p.visible ? L10n.ui("公开") : L10n.ui("仅自己可见")).foregroundStyle(.secondary)
                    Button(L10n.ui("编辑我的出行")) { editor = p }
                } else {
                    Button(L10n.ui("聊一聊")) { Task { await direct(p) } }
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
            let result = try await api.outingCalendar(place, day, plaza: initialRoute != nil)
            try Task.checkCancellation()
            guard request == loadID else { return }
            let pair = result.days.first?.myPair
            let hasTeam = result.teams.contains { $0.member }
            if data == nil || hasTeam != joined || pair?.id != data?.days.first?.myPair?.id {
                singles = Self.showSingles(teamCount: teams(result).count, hasTeam: hasTeam,
                                           registered: people(result).contains(where: \.mine))
            }
            data = result
            saved = false
        }
        catch { if !Task.isCancelled && request == loadID { self.error = saved ? L10n.ui("已登记，名单刷新失败") : outingError(error) } }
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
