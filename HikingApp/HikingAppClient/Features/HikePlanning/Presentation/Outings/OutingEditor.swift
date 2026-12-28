import SwiftUI

struct OutingEditor: View {
    let api: DestinationAPI
    let place: OutingPlace
    let person: OutingPerson
    var available: [OutingData.Route]?
    var changed: (Date) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var day: Date
    @State private var departure: Date?
    @State private var note: String
    @State private var visible: Bool
    @State private var invites: Bool
    @State private var route: String
    @State private var routes: [OutingData.Route] = []
    @State private var cancel = false
    @State private var discard = false
    @State private var confirm = false
    @State private var busy = false
    @State private var error: String?
    @State private var previous: OutingRequest?
    @State private var key = UUID().uuidString

    init(api: DestinationAPI, place: OutingPlace, day: Date, person: OutingPerson,
         available: [OutingData.Route]? = nil, changed: @escaping (Date) -> Void = { _ in }) {
        self.api = api
        self.place = place
        self.person = person
        self.available = available
        self.changed = changed
        _day = State(initialValue: day)
        _departure = State(initialValue: person.departure.map { OutingClock.time($0) })
        _route = State(initialValue: person.routeId ?? "")
        _note = State(initialValue: person.note)
        _visible = State(initialValue: person.visible)
        _invites = State(initialValue: person.invites)
    }

    private var itineraryChanged: Bool {
        OutingClock.wire.string(from: day) != person.day || route != (person.routeId ?? "") ||
        departure.map { OutingClock.clock.string(from: $0) } != person.departure.map { String($0.prefix(5)) }
    }
    private var affectsInvites: Bool { itineraryChanged || (person.invites && !invites) }
    private var dirty: Bool { itineraryChanged || note != person.note || visible != person.visible || invites != person.invites }
    private var invalidRoute: Bool { !route.isEmpty && !routes.contains { $0.id == route } }

    var body: some View {
        Form {
            Section(place.name) {
                DatePicker(L10n.ui("日期"), selection: $day, in: OutingClock.today...OutingClock.last, displayedComponents: .date)
                if departure == nil {
                    Button(L10n.ui("出发时间　暂未确定")) { departure = OutingClock.time(nil) }
                } else {
                    HStack {
                        DatePicker(L10n.ui("出发时间"), selection: Binding(get: { departure ?? Date() }, set: { departure = $0 }),
                                   displayedComponents: .hourAndMinute)
                        Button(L10n.ui("清除"), systemImage: "xmark.circle.fill") { departure = nil }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
                if !routes.isEmpty || invalidRoute {
                    Picker(L10n.ui("徒步线路"), selection: $route) {
                        Text(L10n.ui("暂未确定")).tag("")
                        if invalidRoute { Text(L10n.ui("原线路不可用，请重选")).tag(route) }
                        ForEach(routes) { Text($0.title).tag($0.id) }
                    }
                }
            }
            Section {
                Toggle(L10n.ui("公开我的资料"), isOn: $visible)
                if visible { Toggle(L10n.ui("接受同行邀请"), isOn: $invites) }
            } footer: {
                Text(visible ? L10n.ui("登录用户可查看头像、昵称、行程和留言，并可私聊。") : L10n.ui("仅自己可见，只计入预计人数。"))
            }
            Section(L10n.ui("留言 · 选填")) {
                TextField(L10n.ui("想一起看日出"), text: $note, axis: .vertical).lineLimit(2...5)
                Text("\(note.count)/200").font(.caption).foregroundStyle(note.count > 200 ? Color.red : .secondary)
            }
            Button(L10n.ui("取消前往"), role: .destructive) { cancel = true }
        }
        .navigationTitle(L10n.ui("编辑出行")).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(L10n.ui("取消")) { if dirty { discard = true } else { dismiss() } }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(L10n.ui("保存")) {
                    if affectsInvites { confirm = true } else { Task { await submit(false) } }
                }.disabled(!dirty || invalidRoute || note.count > 200)
            }
        }
        .disabled(busy).interactiveDismissDisabled(busy || dirty)
        .environment(\.timeZone, OutingClock.calendar.timeZone)
        .onChange(of: visible) { _, value in if !value { invites = false } }
        .task {
            if let available { routes = available; return }
            do { routes = try await api.outingCalendar(place, day).routes }
            catch { if !Task.isCancelled { self.error = outingError(error) } }
        }
        .confirmationDialog(L10n.ui("取消前往？待处理的邀请会失效。"), isPresented: $cancel, titleVisibility: .visible) {
            Button(L10n.ui("取消前往"), role: .destructive) { Task { await submit(true) } }
        }
        .confirmationDialog(L10n.ui("放弃这次修改？"), isPresented: $discard, titleVisibility: .visible) {
            Button(L10n.ui("放弃修改"), role: .destructive) { dismiss() }
        }
        .confirmationDialog(L10n.ui("相关待处理邀请将失效，继续保存？"), isPresented: $confirm, titleVisibility: .visible) {
            Button(L10n.ui("保存修改")) { Task { await submit(false) } }
        }
        .alert(L10n.ui("出行提示"), isPresented: .init(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button(L10n.ui("知道了")) { error = nil }
        } message: { Text(error ?? "") }
    }

    private func submit(_ removing: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let body = removing ? OutingRequest(id: person.id, revision: person.revision) :
            OutingRequest(id: person.id, revision: person.revision, destinationId: place.id,
                          day: OutingClock.wire.string(from: day), departure: departure.map { OutingClock.clock.string(from: $0) },
                          routeId: route.isEmpty ? nil : route, note: note, visible: visible, invites: visible && invites)
        if previous != body { key = UUID().uuidString; previous = body }
        do {
            try await api.outing(removing ? "cancel" : "solo", body, key: key)
            dismiss()
            changed(removing ? person.date : day)
        } catch { self.error = outingError(error) }
    }
}
