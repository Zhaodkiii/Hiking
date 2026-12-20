import SwiftUI

extension TrailTeam {
    var summaryLine: String {
        let count = "\(members.count)/\(maxPeople) 人"
        let badge = isLeader ? (requests.isEmpty ? "队长" : "\(requests.count) 条申请") : nil
        return [badge, destinationName, day, departure, count].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Editing never publishes a new route. Only the dedicated route panel can
/// replace an existing recommendation and notify followers.
struct UnifiedTeamForm: View {
    let session: TrailTeamSession
    let editing: TrailTeam?
    let created: (TrailTeam) -> Void
    @Environment(ChatRuntime.self) private var runtime
    @State private var name: String
    @State private var destinationID: String?
    @State private var destinationName: String?
    @State private var dayEnabled: Bool
    @State private var dayDate: Date
    @State private var timeEnabled: Bool
    @State private var departure: Date
    @State private var meeting: String
    @State private var recruiting: Bool
    @State private var capacity: Int
    @State private var route: TrailTeamRoute?
    @State private var chooseRoute = false
    @State private var choosePlace = false
    @State private var saving = false
    @State private var failure: String?
    @State private var confirmPrivate = false

    private static var zone: TimeZone { TimeZone(identifier: "Asia/Shanghai") ?? .current }
    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = format
        return formatter
    }

    init(session: TrailTeamSession, editing: TrailTeam? = nil, destinationID: String? = nil,
         destinationName: String? = nil, day: String? = nil, created: @escaping (TrailTeam) -> Void) {
        self.session = session
        self.editing = editing
        self.created = created
        _name = State(initialValue: editing?.title ?? "")
        _destinationID = State(initialValue: editing?.destinationId ?? destinationID)
        _destinationName = State(initialValue: editing?.destinationName ?? destinationName)
        let date = (editing?.day ?? day).flatMap { Self.formatter("yyyy-MM-dd").date(from: $0) }
        _dayEnabled = State(initialValue: date != nil)
        _dayDate = State(initialValue: date ?? .now)
        let time = editing?.departure.flatMap { Self.formatter("HH:mm").date(from: String($0.prefix(5))) }
        _timeEnabled = State(initialValue: time != nil)
        _departure = State(initialValue: time ?? .now)
        _meeting = State(initialValue: editing?.meeting ?? "")
        _recruiting = State(initialValue: editing?.recruiting ?? false)
        _capacity = State(initialValue: min(1000, max(2, editing?.maxPeople ?? 20)))
    }

    private var today: Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Self.zone
        return calendar.startOfDay(for: .now)
    }
    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var missing: String? {
        if editing != nil && trimmed.isEmpty { return "请输入队伍名称。" }
        if trimmed.count > 60 { return "队伍名称最多 60 个字。" }
        if meeting.trimmingCharacters(in: .whitespacesAndNewlines).count > 160 { return "集合点最多 160 个字。" }
        if recruiting && (destinationID == nil || !dayEnabled) { return "公开招募需要选择地点和出发日期。" }
        if dayEnabled && dayDate < today { return "出发日期不能早于今天。" }
        if !(2...1000).contains(capacity) { return "人数上限应为 2 至 1000 人。" }
        if capacity < (editing?.members.count ?? 1) { return "人数上限不能少于现有队员数。" }
        return nil
    }

    var body: some View {
        Form {
            Section {
                TextField("队名（默认使用昵称）", text: $name).accessibilityIdentifier("team.form.title")
            }
            Section {
                HStack {
                    Button { choosePlace = true } label: {
                        LabeledContent("关联地点", value: destinationName ?? "未选择")
                    }.buttonStyle(.plain).accessibilityIdentifier("team.form.destination")
                    if destinationID != nil {
                        clear("移除地点") { destinationID = nil; destinationName = nil; recruiting = false }
                    }
                }
                HStack {
                    if dayEnabled {
                        DatePicker("出发日期", selection: $dayDate,
                                   in: today...OutingClock.last, displayedComponents: .date)
                        clear("移除日期") { dayEnabled = false; recruiting = false }
                    } else {
                        Button { dayDate = today; dayEnabled = true } label: {
                            LabeledContent("出发日期", value: "未设置")
                        }.buttonStyle(.plain).accessibilityIdentifier("team.form.hasDay")
                    }
                }
                if editing == nil {
                    HStack {
                        Button { chooseRoute = true } label: {
                            LabeledContent("队伍线路", value: route?.title ?? "未选择")
                        }.buttonStyle(.plain).accessibilityIdentifier("team.form.route")
                        if route != nil { clear("移除线路") { route = nil } }
                    }
                }
            } footer: {
                if editing != nil { Text("更改队伍线路请前往队伍详情。") }
            }
            Section {
                Toggle("公开招募", isOn: $recruiting).accessibilityIdentifier("team.form.recruiting")
            } footer: {
                Text(recruiting ? "队伍将在所选地点的同行日历展示。新成员须经队长同意。" : "仅通过邀请加入，不显示在公开日历中。")
            }
            Section {
                DisclosureGroup("更多设置") {
                    LabeledContent("人数上限（2–1000 人）") {
                        TextField("人数", value: $capacity, format: .number.grouping(.never))
                            .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("team.form.capacity")
                    }
                    Toggle("设置集合时间", isOn: $timeEnabled)
                    if timeEnabled { DatePicker("集合时间", selection: $departure, displayedComponents: .hourAndMinute) }
                    TextField("集合点（仅队员可见）", text: $meeting).accessibilityIdentifier("team.form.meeting")
                }
            }
        }
        .environment(\.timeZone, Self.zone)
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(editing == nil ? "创建队伍" : "编辑队伍")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $choosePlace) {
            TeamPlaceChooser(api: runtime.destinationAPI) { place in
                destinationID = place.id
                destinationName = place.name
                choosePlace = false
            }
        }
        .navigationDestination(isPresented: $chooseRoute) {
            TeamRouteChooser(api: runtime.destinationAPI, destinationID: destinationID) { selected in
                route = selected
                chooseRoute = false
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if let missing { Text(missing).font(.footnote).foregroundStyle(.secondary) }
                Button {
                    if editing?.recruiting == true && !recruiting { confirmPrivate = true }
                    else { save() }
                } label: {
                    HStack {
                        if saving { ProgressView().controlSize(.small) }
                        Text(editing == nil ? "创建队伍" : "保存修改").font(.headline)
                    }.frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
                .accessibilityIdentifier("team.form.submit").disabled(missing != nil)
            }
            .padding(.horizontal, 20).padding(.vertical, 10).background(Color(uiColor: .systemGroupedBackground))
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .confirmationDialog("关闭招募后，未处理的公开申请将失效。", isPresented: $confirmPrivate, titleVisibility: .visible) {
            Button("关闭招募并保存", role: .destructive) { save() }
            Button("取消", role: .cancel) {}
        }
        .teamProblem($failure)
        .tint(HikingDiscoveryStyle.forest)
    }

    private func clear(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label)
    }

    private func save() {
        guard missing == nil, !saving else { return }
        saving = true
        let day = dayEnabled ? Self.formatter("yyyy-MM-dd").string(from: dayDate) : nil
        let time = timeEnabled ? Self.formatter("HH:mm").string(from: departure) : nil
        let place = meeting.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            defer { saving = false }
            do {
                if let editing {
                    guard session.team?.id == editing.id else { throw ChatFailure.stale }
                    try await session.edit(title: trimmed, destinationId: destinationID, day: day, departure: time,
                                           meeting: place.isEmpty ? nil : place, recruiting: recruiting, maxPeople: capacity)
                    guard let updated = session.team, updated.id == editing.id else { throw ChatFailure.stale }
                    created(updated)
                } else {
                    let item = try await session.create(title: trimmed.isEmpty ? nil : trimmed, destinationId: destinationID,
                                                        day: day, departure: time, meeting: place.isEmpty ? nil : place,
                                                        recruiting: recruiting, maxPeople: capacity, routeVersionId: route?.id)
                    created(item)
                }
            } catch { failure = error.localizedDescription }
        }
    }
}

private struct TeamPlaceChooser: View {
    let api: DestinationAPI
    let select: (HikingDestination) -> Void
    @State private var results = [HikingDestination]()
    @State private var search = ""
    @State private var loading = true
    @State private var errorText: String?
    @State private var retry = 0

    var body: some View {
        List {
            if loading { ProgressView("正在查找地点…") }
            if let errorText {
                Text(errorText).foregroundStyle(.secondary)
                Button("重试") { retry += 1 }
            }
            ForEach(results) { item in
                Button { select(item) } label: {
                    Label(item.name, systemImage: "mappin.and.ellipse")
                }.accessibilityIdentifier("team.form.place.\(item.id)")
            }
            if results.isEmpty && !loading && errorText == nil {
                ContentUnavailableView.search(text: search)
            }
        }
        .navigationTitle("选择地点")
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索地点")
        .task(id: "\(search)-\(retry)") {
            loading = true
            errorText = nil
            results = []
            defer { if !Task.isCancelled { loading = false } }
            do {
                if !search.isEmpty { try await Task.sleep(for: .milliseconds(250)) }
                let page = try await api.destinations(query: search.trimmingCharacters(in: .whitespacesAndNewlines))
                try Task.checkCancellation()
                results = page.items
            } catch { if !Task.isCancelled { errorText = error.localizedDescription } }
        }
    }
}
