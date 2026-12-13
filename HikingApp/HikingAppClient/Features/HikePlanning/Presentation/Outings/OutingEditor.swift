import SwiftUI

struct OutingEditor: View {
    let api: DestinationAPI
    let place: OutingPlace
    @Environment(\.dismiss) private var dismiss
    @Environment(\.hikingPlanningActions) private var planning
    @State private var person: OutingPerson?
    @State private var day: Date
    @State private var team: Bool
    @State private var editing: Bool
    @State private var timed: Bool
    @State private var departure: Date
    @State private var note: String
    @State private var visible: Bool
    @State private var invites: Bool
    @State private var route: String
    @State private var routes: [OutingData.Route] = []
    @State private var title: String
    @State private var area = ""
    @State private var capacity = 6
    @State private var hours = 8
    @State private var listed = true
    @State private var review = true
    @State private var cancel = false
    @State private var busy = false
    @State private var error: String?
    @State private var created: String?
    @State private var previous: OutingRequest?
    @State private var key = UUID().uuidString

    init(api: DestinationAPI, place: OutingPlace, day: Date, person: OutingPerson? = nil, asTeam: Bool = false) {
        self.api = api
        self.place = place
        _day = State(initialValue: day)
        _person = State(initialValue: person)
        _editing = State(initialValue: person == nil || asTeam)
        _team = State(initialValue: asTeam)
        _timed = State(initialValue: person?.departure != nil)
        _departure = State(initialValue: OutingClock.time(person?.departure))
        _route = State(initialValue: person?.routeId ?? "")
        _note = State(initialValue: person?.note ?? "")
        _visible = State(initialValue: person?.visible ?? false)
        _invites = State(initialValue: person?.invites ?? false)
        _title = State(initialValue: String(place.name.prefix(54)) + "徒步同行")
    }

    var body: some View {
        Group {
            if let created {
                HikingPlanDetailView(api: api, planID: created, onStart: planning.start, onSignIn: planning.signIn)
            } else {
                Form {
                    if editing { fields }
                    else if let person { registered(person) }
                }
                .navigationTitle(editing ? (team ? "发起组队" : person == nil ? "我也要去" : "修改出行") : "我的出行")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { dismiss() }
                    }
                }
                .disabled(busy)
                .safeAreaInset(edge: .bottom) {
                    if editing {
                        Button(busy ? "保存中…" : team ? "发布队伍" : person == nil ? "确认前往" : "保存修改") {
                            Task { await submit() }
                        }.buttonStyle(OutingButton()).disabled(busy || !valid)
                            .padding().background(.regularMaterial)
                    }
                }
            }
        }
        .environment(\.timeZone, OutingClock.calendar.timeZone)
        .onChange(of: visible) { _, value in if !value { invites = false } }
        .onChange(of: team) { _, value in if value, let person { day = person.date } }
        .tint(HikingHomeColor.ink)
        .interactiveDismissDisabled(busy)
        .task {
            do { routes = try await api.outingCalendar(place, day).routes }
            catch { if !Task.isCancelled { self.error = outingError(error) } }
        }
        .confirmationDialog("确定取消这次出行？未处理的邀请将失效。", isPresented: $cancel, titleVisibility: .visible) {
            Button("取消前往", role: .destructive) { Task { await remove() } }
        }
        .alert("出行提示", isPresented: .init(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("知道了") { error = nil }
        } message: { Text(error ?? "") }
    }

    @ViewBuilder private var fields: some View {
        Section {
            LabeledContent("地点", value: place.name)
            DatePicker("日期", selection: $day, in: OutingClock.today...OutingClock.last, displayedComponents: .date)
                .disabled(person != nil && team)
            OutingSegments(first: "单人前往", second: "发起组队", selection: $team)
        }
        Section {
            if !team { Toggle("指定出发时间", isOn: $timed) }
            if team || timed {
                DatePicker(team ? "集合出发" : "出发时间", selection: $departure, displayedComponents: .hourAndMinute)
            }
            Picker("徒步线路", selection: $route) {
                Text("暂未确定").tag("")
                ForEach(routes) { Text($0.title).tag($0.id) }
            }
        } footer: {
            if routes.isEmpty { Text("暂无可选的正式线路，可先按地点登记。") }
        }
        if team {
            Section {
                TextField("队伍名称（4–60 字）", text: $title)
                TextField("集合区域（必填）", text: $area)
                Stepper("队伍人数上限  \(capacity) 人", value: $capacity, in: 2...12)
                Stepper("预计用时  \(hours) 小时", value: $hours, in: 1...48)
                Toggle("公开招募", isOn: $listed)
                if listed { Toggle("需审核", isOn: $review) }
            } footer: {
                Text(listed ? "集合区域会公开展示。发布后即成行，报名在集合时截止。" : "仅邀请加入。发布后即成行，人数计入日历。")
            }
        } else {
            Section {
                Toggle("公开我的资料", isOn: $visible)
                Toggle("接受同行邀请", isOn: $invites).disabled(!visible)
            } footer: {
                Text(visible ? "其他登录用户可查看头像、昵称、行程和留言，并可发起私聊。" : "仅统计人数，个人资料不会出现在其他人的名单中。")
            }
            Section("留言 · 选填") {
                TextField("例如，想找人一起看日出", text: $note, axis: .vertical).lineLimit(2...5)
                Text("\(note.count)/200").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func registered(_ p: OutingPerson) -> some View {
        Section {
            Label("已登记", systemImage: "checkmark.circle.fill").font(.title.bold()).foregroundStyle(HikingHomeColor.ink)
            Text(place.name + " · " + OutingClock.label.string(from: p.date))
            Text((p.departure.map { String($0.prefix(5)) } ?? "时间待定") + " · " + (p.route ?? "线路待定"))
            Text(p.visible ? "已计入当天预计人数 · 公开" : "已计入当天预计人数 · 匿名").foregroundStyle(.secondary)
            if !p.note.isEmpty { Text(p.note) }
        }
        Section {
            Button("修改出行信息或日期", systemImage: "calendar") { editing = true }
            Button("发起组队", systemImage: "person.2") { team = true; editing = true }
            Button("取消前往", systemImage: "trash", role: .destructive) { cancel = true }
        } footer: { Text("修改出行信息后，待处理的单人邀请会失效。") }
    }

    private var valid: Bool {
        if !team { return note.count <= 200 }
        return (4...60).contains(title.trimmingCharacters(in: .whitespacesAndNewlines).count)
            && (1...160).contains(area.trimmingCharacters(in: .whitespacesAndNewlines).count)
    }

    private func submit() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        var body = OutingRequest(destinationId: place.id, day: OutingClock.wire.string(from: day),
                                 departure: team || timed ? OutingClock.clock.string(from: departure) : nil,
                                 routeId: route.isEmpty ? nil : route)
        if team {
            body.title = title
            body.area = area
            body.capacity = capacity
            body.listed = listed
            body.review = !listed || review
            body.hours = hours
        } else {
            body.id = person?.id
            body.revision = person?.revision
            body.note = note
            body.visible = visible
            body.invites = visible && invites
        }
        if previous != body { key = UUID().uuidString; previous = body }
        do {
            let result = try await api.outing(team ? "team" : "solo", body, key: key)
            if let id = result.planId { created = id; return }
            let current = try await api.outingCalendar(place, day)
            guard let saved = current.people.first(where: { $0.id == result.id }) else { dismiss(); return }
            person = saved
            day = saved.date
            editing = false
        } catch { self.error = outingError(error) }
    }

    private func remove() async {
        guard let person else { return }
        busy = true
        defer { busy = false }
        do {
            try await api.outing("cancel", .init(id: person.id, revision: person.revision))
            dismiss()
        } catch { self.error = outingError(error) }
    }
}
