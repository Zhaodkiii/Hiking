import CoreLocation
import SwiftUI

struct HikingPlanEditorView: View {
    let api: DestinationAPI
    var editing: HikingPlan?
    var initialRoute: HikingPublishedRoute?
    var initialDestination: HikingDestination?
    var initialPlace: OutingPlace?
    var initialDay: Date?
    var presentedAsSheet = false
    var onPublished: ((HikingPlan) -> Void)?
    var routeRegistration: ((Date) -> Void)? = nil
    var importGuestDraft = false

    @Environment(\.hikingPlanningActions) private var actions

    var body: some View {
        let current = actions.api ?? api
        if editing != nil || routeRegistration != nil, current.accountID != api.accountID {
            ContentUnavailableView(L10n.ui("请重新打开计划"), systemImage: "person.crop.circle")
        } else {
            HikingPlanEditor(api: current, editing: editing, initialRoute: initialRoute,
                             initialDestination: initialDestination,
                             initialPlace: initialPlace, initialDay: initialDay, presentedAsSheet: presentedAsSheet, onPublished: onPublished,
                             routeRegistration: routeRegistration, importGuestDraft: importGuestDraft)
                .id(current.accountID)
        }
    }
}

private struct HikingPlanEditor: View {
    let api: DestinationAPI
    var editing: HikingPlan?
    var initialRoute: HikingPublishedRoute?
    var initialDestination: HikingDestination?
    var initialPlace: OutingPlace?
    var initialDay: Date?
    var presentedAsSheet = false
    var onPublished: ((HikingPlan) -> Void)?
    var routeRegistration: ((Date) -> Void)? = nil
    let importGuestDraft: Bool

    private var quickCreate: Bool { editing == nil && draft.fields.visibility != .privatePlan }

    private enum Step: Int, CaseIterable {
        case itinerary, preview

        var title: String {
            switch self {
            case .itinerary: L10n.ui("行程安排")
            case .preview: L10n.ui("发布预览")
            }
        }
    }

    private enum Sheet: String, Identifiable {
        case destinations, routes, meeting
        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.hikingPlanningActions) private var actions
    @State private var draft = HikingPlanDraft()
    @State private var basePlan: HikingPlan?
    @State private var chosenRoute: HikingPublishedRoute?
    @State private var place: HikingDestination?
    @State private var regions = HikingPlanRegions()
    @State private var step = Step.itinerary
    @State private var showingSheet: Sheet?
    @State private var moreSettings = false
    @State private var customSchedule = false
    @State private var choosingDay = false
    @State private var loaded = false
    @State private var restored = false
    @State private var membershipPreview = false
    @State private var issues: [String] = []
    @State private var busy = false
    @State private var status: String?
    @State private var problem: String?
    @State private var saveProblem: String?
    @State private var result: HikingPlan?
    @State private var conflict = false
    @State private var confirmReplaceDestination = false
    @State private var nextDestination: HikingDestination?

    var body: some View {
        Group {
            if !loaded && routeRegistration == nil {
                ProgressView(L10n.ui("正在读取计划草稿…"))
            } else if let result {
                finished(result)
            } else if let routeRegistration, let destination = initialPlace {
                RouteOutingComposer(api: api, route: initialRoute ?? chosenRoute, place: destination, fields: $draft.fields,
                    day: departureDate, expanded: $moreSettings, pending: draft.pending != nil, busy: busy,
                    message: (issues + [problem, saveProblem, status].compactMap { $0 }).joined(separator: "\n"),
                    conflict: conflict, retry: { Task { await fetchLatest() } },
                    publish: proceed, registered: routeRegistration,
                    chooseRoute: initialRoute == nil ? { showingSheet = .routes } : nil,
                    clearRoute: { chosenRoute = nil; draft.fields.clearRoute() })
                    .disabled(!loaded)
                    .opacity(loaded ? 1 : 0)
            } else {
                form
            }
        }
        .tint(HikingHomeColor.ink)
        .navigationTitle(quickCreate ? L10n.ui("发起队伍") : (editing == nil ? L10n.ui("发起计划") : L10n.ui("编辑计划")))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(routeRegistration == nil ? .visible : .hidden, for: .navigationBar)
        .interactiveDismissDisabled(busy)
        .toolbar {
            if presentedAsSheet {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.ui("关闭"), systemImage: "xmark") { dismiss() }.disabled(busy)
                }
            }
        }
        // Keep the compact sheet mounted from its first layout. Draft reads are local and synchronous.
        .onAppear { if !loaded { load() } }
        .onChange(of: draft.fields) { _, _ in
            if loaded && result == nil { persist() }
        }
        .sheet(item: $showingSheet, content: sheet)
        .confirmationDialog(L10n.ui("更换目的地并清除所选线路？"), isPresented: $confirmReplaceDestination, titleVisibility: .visible) {
            Button(L10n.ui("更换目的地")) {
                if let nextDestination { use(nextDestination) }
                nextDestination = nil
            }
            Button(L10n.ui("取消"), role: .cancel) { nextDestination = nil }
        } message: {
            Text(L10n.ui("请重新选择该目的地下的线路，并核对成员集合点。"))
        }
    }

    private var form: some View {
        ScrollViewReader { scroll in
            editorList
                .onChange(of: issues) { _, value in
                    if !value.isEmpty { scroll.scrollTo("issues", anchor: .center) }
                }
                .onChange(of: problem) { _, value in
                    if value != nil { scroll.scrollTo("issues", anchor: .center) }
                }
        }
    }

    private var editorList: some View {
        List {
            if !quickCreate || draft.fields.destinationID == nil || restored || status != nil {
                Section {
                    VStack(alignment: .leading, spacing: 14) {
                        if quickCreate && draft.fields.destinationID == nil {
                            TeamLandscape().frame(maxWidth: 200).frame(maxWidth: .infinity)
                                .accessibilityHidden(true)
                        } else if !quickCreate {
                            HStack(spacing: 5) {
                                ForEach(Step.allCases, id: \.rawValue) { item in
                                    Capsule()
                                        .fill(item.rawValue <= step.rawValue ? HikingHomeColor.ink : HikingHomeColor.moss)
                                        .frame(height: 4)
                                }
                            }
                            .accessibilityHidden(true)
                            HStack(alignment: .firstTextBaseline) {
                                Text(step.title).font(.title.bold())
                                Spacer()
                                Text("\(step.rawValue + 1) / 2")
                                    .font(.subheadline.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(HikingHomeColor.ink)
                                    .accessibilityLabel(L10n.ui("第 {1} 步，共 2 步", "\(step.rawValue + 1)"))
                            }
                        }
                        if restored {
                            Label(L10n.ui("已恢复本机草稿"), systemImage: "clock.arrow.circlepath")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
                    }
                    .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 4, trailing: 12))
                    .listRowBackground(Color.clear)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                }
            }
            if draft.pending != nil {
                Section {
                    Label(L10n.ui("提交结果待核对"), systemImage: "clock.arrow.circlepath")
                    Text(L10n.ui("恢复网络后可重试同一次提交。"))
                        .foregroundStyle(.secondary)
                }
            } else {
                switch step {
                case .itinerary: itinerary
                case .preview: preview
                }
            }
            if !issues.isEmpty || problem != nil || saveProblem != nil {
                Section(L10n.ui("待处理")) {
                    ForEach(issues, id: \.self) { Text($0).foregroundStyle(.red) }
                    if let problem { Text(problem).foregroundStyle(.red) }
                    if let saveProblem { Text(saveProblem).foregroundStyle(.red) }
                    if conflict {
                        Button(L10n.ui("获取最新版本并保留本机编辑")) { Task { await fetchLatest() } }
                    }
                }
                .id("issues")
            }
            if draft.pending == nil && (!quickCreate || moreSettings) {
                Section {
                    Button(L10n.ui("保存到本机")) {
                        if persist() { dismiss() }
                    }
                    if api.accountID == nil {
                        Button(L10n.ui("登录后继续")) { signInToContinue() }
                    } else if isDraft {
                        Button(L10n.ui("保存到我的草稿")) { Task { await submit(publish: false) } }
                    }
                } footer: {
                    Text(L10n.ui("本机草稿可离线编辑。登录并联网后可保存到「我的计划」。"))
                }
                .disabled(busy)
            }
        }
        .id(step)
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(HikingHomeColor.paper)
        .scrollDismissesKeyboard(.interactively)
        .environment(\.timeZone, draft.fields.timeZone)
        .safeAreaInset(edge: .bottom) {
            progressActions
        }
    }

    private var itinerary: some View {
        Group {
            if quickCreate {
                Section {
                    destinationButton
                    Button { choosingDay = true } label: {
                        HStack {
                            Label(L10n.ui("出发日期"), systemImage: "calendar")
                            Spacer()
                            Text(departureDate.wrappedValue, format: .dateTime.year().month().day())
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(HikingHomeColor.moss, in: Capsule())
                        }.contentShape(Rectangle())
                    }
                    .popover(isPresented: $choosingDay) {
                        DatePicker(L10n.ui("出发日期"), selection: Binding(get: { departureDate.wrappedValue }, set: { day in
                            departureDate.wrappedValue = day
                            choosingDay = false
                        }), in: OutingClock.today..., displayedComponents: .date)
                            .datePickerStyle(.graphical)
                            .padding(8)
                            .frame(minWidth: 320)
                            .presentationCompactAdaptation(.popover)
                    }
                } footer: {
                    if let start = draft.fields.startsAt, let meet = draft.fields.meetAt {
                        Text(L10n.ui("{1} 集合 · {2} 出发 · 最多 {3} 人", meet.formatted(date: .omitted, time: .shortened), start.formatted(date: .omitted, time: .shortened), "\(draft.fields.maxPeople)"))
                    }
                }
            } else {
                Section(L10n.ui("基本信息")) {
                    TextField(L10n.ui("计划名称"), text: $draft.fields.title)
                        .accessibilityIdentifier("hiking.plan.title")
                    destinationButton
                }
                Section {
                    if !isDraft && basePlan?.visibility == "private" {
                        LabeledContent(L10n.ui("计划范围"), value: L10n.ui("仅自己可见"))
                    } else {
                        Picker(L10n.ui("计划范围"), selection: $draft.fields.visibility) {
                            if isDraft && draft.fields.visibility == .privatePlan {
                                Text(L10n.ui("仅自己可见")).tag(HikingPlanVisibility.privatePlan)
                            }
                            Text(L10n.ui("公开招募")).tag(HikingPlanVisibility.publicPlan)
                            Text(L10n.ui("仅邀请")).tag(HikingPlanVisibility.invite)
                        }
                        .pickerStyle(.segmented)
                    }
                } header: {
                    Text(L10n.ui("谁可以参加"))
                } footer: {
                    if draft.fields.visibility == .invite {
                        Text(L10n.ui("地点页仅你可见，队友可通过邀请加入。"))
                    } else if draft.fields.visibility == .publicPlan {
                        Text(L10n.ui("招募期间，其他人可在地点页找到队伍并申请加入。"))
                    }
                    if !isDraft, let basePlan, basePlan.visibility != draft.fields.visibility.rawValue {
                        Text(L10n.ui("保存后原邀请码和邀请链接将失效，已加入的队员不受影响。"))
                    }
                }
                Section(L10n.ui("出发时间")) {
                    DatePicker(L10n.ui("出发日期"), selection: departureDate, in: OutingClock.today..., displayedComponents: .date)
                        .disabled(!isDraft && pastStart)
                    if let start = draft.fields.startsAt {
                        Text(L10n.ui("{1} 出发 · 含发起人最多 {2} 人", start.formatted(date: .omitted, time: .shortened), "\(draft.fields.seatMaximum)"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                DisclosureGroup(quickCreate ? L10n.ui("补充信息（选填）") : L10n.ui("更多设置"), isExpanded: $moreSettings) {
                    if quickCreate {
                        TextField(L10n.ui("队伍名称（自动生成）"), text: $draft.fields.title)
                            .accessibilityIdentifier("hiking.plan.title")
                    }
                    if let startsAt = draft.fields.startsAt {
                        datePicker(L10n.ui("集合"), field: $draft.fields.meetAt, fallback: startsAt)
                        datePicker(L10n.ui("出发"), field: $draft.fields.startsAt, fallback: startsAt)
                        datePicker(L10n.ui("预计结束"), field: $draft.fields.endsEta, fallback: startsAt)
                        if draft.fields.visibility != .privatePlan {
                            datePicker(L10n.ui("报名截止"), field: $draft.fields.signupEndsAt, fallback: startsAt)
                        }
                    }
                    NavigationLink {
                        HikingPlanTimeZonePicker(selection: $draft.fields.timezone)
                    } label: {
                        LabeledContent(L10n.ui("当地时区"), value: draft.fields.timezone)
                    }
                    .disabled(!isDraft && pastStart)
                }
            }
            if moreSettings {
                Section(L10n.ui("徒步线路（选填）")) {
                    Button { showingSheet = .routes } label: {
                        let version = draft.fields.routeVersionNo.map { L10n.ui(" · 第 {1} 版", "\($0)") } ?? ""
                        selectionRow(L10n.ui("徒步线路"), value: draft.fields.routeTitle.map { $0 + version }
                                     ?? (draft.fields.destinationID == nil ? L10n.ui("先选择目的地") : L10n.ui("选择线路")),
                                     symbol: "point.topleft.down.to.point.bottomright.curvepath")
                    }
                    .disabled(draft.fields.destinationID == nil)
                    if let route = chosenRoute, let geometry = route.geometry {
                        HikingDestinationMapPreview(geometry: nil, line: geometry)
                            .accessibilityLabel(L10n.ui("所选线路的起点与终点"))
                    }
                }
                Section {
                    TextField(L10n.ui("公开集合区域"), text: $draft.fields.publicMeetArea, axis: .vertical)
                        .accessibilityIdentifier("hiking.plan.publicMeetArea")
                    Button { showingSheet = .meeting } label: {
                        LabeledContent(L10n.ui("在地图设置集合点"), value: draft.fields.meeting.coordinate == nil ? L10n.ui("待设置") : L10n.ui("已设置"))
                    }
                    if draft.fields.meeting.coordinate != nil {
                        Button(L10n.ui("清除集合点"), role: .destructive) {
                            draft.fields.meeting.lon = nil
                            draft.fields.meeting.lat = nil
                        }
                    }
                    TextField(L10n.ui("成员集合地址"), text: meetingField(\.address), axis: .vertical)
                    TextField(L10n.ui("如何到达集合点"), text: meetingField(\.instructions), axis: .vertical)
                    TextField(L10n.ui("应急联络指引"), text: meetingField(\.emergencyGuidance), axis: .vertical)
                    TextField(draft.fields.routeType == "point_to_point" ? L10n.ui("终点接驳与交通") : L10n.ui("往返交通"), text: $draft.fields.transportNote, axis: .vertical)
                } header: {
                    Text(L10n.ui("集合与交通"))
                } footer: {
                    Text(L10n.ui("公开集合区域可出现在招募页。精确坐标、成员地址和集合指引通过报名审核后可见。"))
                }
                recruitment
            }
        }
        .listRowBackground(HikingHomeColor.surface)
        .disabled(busy)
    }

    private var destinationButton: some View {
        let id = draft.fields.destinationID
        let selected = place?.id == id ? place : nil
        let title = id == nil ? nil : (selected?.name ?? draft.fields.destinationName)
        return Button { showingSheet = .destinations } label: {
            HikingPlanPlaceCard(place: selected, name: title,
                                region: selected.flatMap { regions.label($0.regionCode) },
                                mode: .editor)
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .accessibilityIdentifier("hiking.plan.destination")
        .task(id: id) {
            // Restored drafts and route entry points may only provide the ID and name.
            guard let id else { return }
            if selected == nil, let loadedPlace = try? await api.destination(id),
               !Task.isCancelled, draft.fields.destinationID == id, loadedPlace.id == id {
                place = loadedPlace
            }
            guard !Task.isCancelled, let current = place, current.id == id,
                  regions.label(current.regionCode) == nil else { return }
            regions = await HikingPlanRegions.load(api)
        }
    }

    private func selectionRow(_ title: String, value: String, symbol: String) -> some View {
        HStack(spacing: 13) {
            Image(systemName: symbol)
                .font(.title3.weight(.medium))
                .frame(width: 42, height: 42)
                .background(HikingHomeColor.moss, in: .rect(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.headline).foregroundStyle(.primary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary).accessibilityHidden(true)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var recruitment: some View {
        Group {
            Section(L10n.ui("计划说明")) {
                TextField(L10n.ui("行程简介"), text: $draft.fields.intro, axis: .vertical).lineLimit(3...6)
                TextField(L10n.ui("报名要求与体能条件"), text: $draft.fields.requirements, axis: .vertical)
                TextField(L10n.ui("装备与补给"), text: $draft.fields.equipment, axis: .vertical)
                TextField(L10n.ui("取消、撤退或折返安排"), text: $draft.fields.cancellationNote, axis: .vertical)
            }
            if draft.fields.visibility != .privatePlan {
                Section {
                    Stepper(L10n.ui("最少 {1} 人", "\(draft.fields.minPeople)"), value: $draft.fields.minPeople, in: 1...1000)
                    Stepper(L10n.ui("最多 {1} 人", "\(draft.fields.maxPeople)"), value: $draft.fields.maxPeople, in: 2...1000)
                } header: {
                    Text(L10n.ui("同行人数"))
                } footer: {
                    Text(L10n.ui("人数包含发起人。收到报名后由发起人审批。"))
                }
            }
            Section {
                TextField(L10n.ui("最低预估（选填）"), text: $draft.fields.costLow).keyboardType(.decimalPad)
                TextField(L10n.ui("最高预估（选填）"), text: $draft.fields.costHigh).keyboardType(.decimalPad)
            } header: {
                Text(L10n.ui("人均费用 · 人民币"))
            } footer: {
                Text(L10n.ui("留空表示未提供预算。费用只用于行前参考。"))
            }
            if !isDraft {
                Section(L10n.ui("变更说明")) {
                    TextField(L10n.ui("告诉成员变更原因"), text: $draft.fields.changeReason, axis: .vertical)
                }
            }
        }
        .listRowBackground(HikingHomeColor.surface)
        .disabled(busy)
    }

    private var preview: some View {
        Group {
            if draft.fields.visibility != .privatePlan {
                Section {
                    if typeSize.isAccessibilitySize { audiencePicker.pickerStyle(.menu) }
                    else { audiencePicker.pickerStyle(.segmented) }
                }
            }
            Section(draft.fields.visibility.title) {
                VStack(alignment: .leading, spacing: 9) {
                    Text(draft.fields.title).font(.title2.bold())
                    Label(draft.fields.destinationName ?? L10n.ui("目的地待选"), systemImage: "mappin")
                        .font(.subheadline).foregroundStyle(HikingHomeColor.muted)
                    if let routeTitle = draft.fields.routeTitle {
                        Label(routeTitle, systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                            .font(.subheadline).foregroundStyle(HikingHomeColor.ink)
                    }
                }
                .padding(.vertical, 6)
                LabeledContent(L10n.ui("当地时区"), value: draft.fields.timezone)
                if let startsAt = draft.fields.startsAt {
                    LabeledContent(L10n.ui("出发"), value: HikingPlanTimeZone.dateLabel(startsAt, timeZone: draft.fields.timeZone))
                }
                if let meetAt = draft.fields.meetAt {
                    LabeledContent(L10n.ui("集合"), value: HikingPlanTimeZone.dateLabel(meetAt, timeZone: draft.fields.timeZone))
                }
                if let endsEta = draft.fields.endsEta {
                    LabeledContent(L10n.ui("预计结束"), value: HikingPlanTimeZone.dateLabel(endsEta, timeZone: draft.fields.timeZone))
                }
                if draft.fields.visibility != .privatePlan {
                    if !draft.fields.publicMeetArea.isEmpty { LabeledContent(L10n.ui("集合区域"), value: draft.fields.publicMeetArea) }
                    LabeledContent(L10n.ui("人数"), value: L10n.ui("{1}–{2} 人", "\(draft.fields.minPeople)", "\(draft.fields.maxPeople)"))
                    if let closes = draft.fields.signupEndsAt {
                        LabeledContent(L10n.ui("报名截止"), value: HikingPlanTimeZone.dateLabel(closes, timeZone: draft.fields.timeZone))
                    }
                }
                if draft.fields.hasCost {
                    LabeledContent(L10n.ui("人均预估"), value: costLabel)
                }
                if !draft.fields.intro.isEmpty { Text(draft.fields.intro) }
                if !draft.fields.requirements.isEmpty { LabeledContent(L10n.ui("报名要求"), value: draft.fields.requirements) }
                if !draft.fields.equipment.isEmpty { LabeledContent(L10n.ui("装备与补给"), value: draft.fields.equipment) }
            }
            if membershipPreview || draft.fields.visibility == .privatePlan {
                Section(L10n.ui("集合点")) {
                    if let coordinate = draft.fields.meeting.coordinate {
                        Text("\(coordinate.latitude, format: .number.precision(.fractionLength(5))), \(coordinate.longitude, format: .number.precision(.fractionLength(5)))")
                    } else { Text(L10n.ui("待设置")).foregroundStyle(.secondary) }
                    if let address = draft.fields.meeting.address { Text(address) }
                    if let guide = draft.fields.meeting.instructions { Text(guide) }
                    if let emergency = draft.fields.meeting.emergencyGuidance { Text(emergency) }
                }
            }
            if !isDraft, let basePlan, basePlan.startsAt != draft.fields.startsAt || basePlan.routeVersionId != draft.fields.routeVersionID {
                Section(L10n.ui("关键安排变更")) {
                    if let old = basePlan.startsAt {
                        LabeledContent(L10n.ui("原出发时间"), value: HikingPlanTimeZone.dateLabel(old, timeZone: basePlan.timeZone))
                    }
                    if let route = basePlan.displayRouteTitle { LabeledContent(L10n.ui("原线路"), value: route) }
                    Text(L10n.ui("成员将在「我的计划」收到重新确认安排的提示。"))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listRowBackground(HikingHomeColor.surface)
    }

    private var audiencePicker: some View {
        Picker(L10n.ui("预览范围"), selection: $membershipPreview) {
            Text(L10n.ui("访客")).tag(false)
            Text(L10n.ui("通过后成员")).tag(true)
        }
    }

    private var costLabel: String {
        switch (draft.fields.costLowMinor, draft.fields.costHighMinor) {
        case (.some(let low), .some(let high)):
            return "¥\((Double(low) / 100).formatted(.number))–¥\((Double(high) / 100).formatted(.number))"
        case (.some(let low), nil): return L10n.ui("¥{1} 起", "\((Double(low) / 100).formatted(.number))")
        case (nil, .some(let high)): return L10n.ui("最多 ¥{1}", "\((Double(high) / 100).formatted(.number))")
        default: return L10n.ui("未提供")
        }
    }

    private var progressActions: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 6))
            : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            if draft.pending == nil, let previous = Step(rawValue: step.rawValue - 1) {
                Button(L10n.ui("上一步")) { step = previous; issues = [] }
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
            }
            if quickCreate && draft.pending == nil {
                Picker(L10n.ui("可见范围"), selection: $draft.fields.visibility) {
                    Text(L10n.ui("公开招募")).tag(HikingPlanVisibility.publicPlan)
                    Text(L10n.ui("仅邀请")).tag(HikingPlanVisibility.invite)
                }
                .pickerStyle(.menu)
                .fixedSize()
            }
            Button(action: proceed) {
                Group {
                    if busy { ProgressView().tint(HikingHomeColor.surface) }
                    else { Text(primaryTitle) }
                }
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .font(.headline)
            .foregroundStyle(HikingHomeColor.surface)
            .background(HikingHomeColor.ink, in: Capsule())
            .buttonStyle(.plain)
            .disabled(busy)
            .accessibilityIdentifier("hiking.plan.editorPrimary")
        }
        .disabled(busy)
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(HikingHomeColor.surface)
    }

    private var primaryTitle: String {
        if draft.pending != nil { return L10n.ui("核对提交结果") }
        if quickCreate { return api.accountID == nil ? L10n.ui("登录后继续") : L10n.ui("发布队伍") }
        switch step {
        case .itinerary: return L10n.ui("预览计划")
        case .preview:
            if api.accountID == nil { return L10n.ui("登录后继续") }
            if !isDraft { return L10n.ui("确认保存变更") }
            switch draft.fields.visibility {
            case .privatePlan: return L10n.ui("保存私人计划")
            case .publicPlan: return L10n.ui("确认发布招募")
            case .invite: return L10n.ui("创建邀请计划")
            }
        }
    }

    private func proceed() {
        if draft.pending != nil {
            Task { await submit(publish: false) }
            return
        }
        problem = nil
        if quickCreate {
            guard draft.fields.destinationID != nil else { showingSheet = .destinations; return }
            draft.fields.fillTeamTitle()
            if api.accountID == nil {
                signInToContinue()
            } else {
                Task {
                    await submit(publish: true)
                    if !issues.isEmpty { moreSettings = true }
                }
            }
            return
        }
        switch step {
        case .itinerary:
            issues = draft.fields.itineraryErrors + draft.fields.recruitmentErrors
            if issues.isEmpty { step = .preview } else { moreSettings = true }
        case .preview:
            if api.accountID == nil {
                signInToContinue()
            } else {
                Task { await submit(publish: true) }
            }
        }
    }

    private func signInToContinue() {
        guard persist() else { return }
        actions.signInForDraft()
    }

    private func finished(_ plan: HikingPlan) -> some View {
        let heading: String
        if plan.lifecycle == "draft" {
            heading = L10n.ui("草稿已保存")
        } else if editing?.lifecycle == "scheduled" || editing?.lifecycle == "confirmed" {
            heading = L10n.ui("计划变更已保存")
        } else {
            heading = plan.visibility == "private" ? L10n.ui("私人计划已保存") : L10n.ui("招募已发布")
        }
        return ContentUnavailableView {
            Label(heading, systemImage: "checkmark.circle")
        } description: {
            VStack(spacing: 6) {
                Text(plan.displayTitle)
                if plan.lifecycle != "draft", plan.visibility != "private" { Text(plan.statusLabel) }
                if let saveProblem { Text(saveProblem) }
                if let count = plan.affectedCount, count > 0, let deadline = plan.reconfirmDueAt {
                    Text(L10n.ui("{1} 位成员需在 {2} 前重新确认。", "\(count)", "\(HikingPlanTimeZone.dateLabel(deadline, timeZone: plan.timeZone))"))
                }
            }
        } actions: {
            NavigationLink {
                HikingPlanDetailView(api: api, planID: plan.id, onStart: actions.start, onSignIn: actions.signIn)
            } label: { Text(L10n.ui("查看计划")) }.buttonStyle(.borderedProminent)
            if plan.lifecycle != "draft", plan.visibility == "public",
               let url = URL(string: "hiking://plan/\(plan.id)") {
                ShareLink(item: url) { Label(L10n.ui("分享计划链接"), systemImage: "square.and.arrow.up") }
                    .buttonStyle(.bordered)
            }
            Button(L10n.ui("返回"), action: { dismiss() }).buttonStyle(.bordered)
        }
    }

    private func sheet(_ item: Sheet) -> some View {
        Group {
            switch item {
            case .destinations:
                HikingPlanDestinationPicker(api: api, selectedID: draft.fields.destinationID) { selection in
                    if draft.fields.destinationID != selection.id &&
                        (draft.fields.routeVersionID != nil || !draft.fields.meeting.isEmpty) {
                        nextDestination = selection
                        confirmReplaceDestination = true
                    } else { use(selection) }
                }
            case .routes:
                if let id = draft.fields.destinationID {
                    HikingPlanRoutePicker(api: api, destinationID: id, selectedVersionID: draft.fields.routeVersionID) {
                        chosenRoute = $0
                        draft.fields.selectRoute($0)
                    }
                }
            case .meeting:
                HikingPlanMeetingPicker(initial: draft.fields.meeting.coordinate, hint: place?.center,
                                        route: chosenRoute?.geometry) { coordinate in
                    draft.fields.meeting.lon = coordinate?.longitude
                    draft.fields.meeting.lat = coordinate?.latitude
                }
            }
        }
    }

    private func use(_ destination: HikingDestination) {
        if draft.fields.destinationID != destination.id {
            if draft.fields.hasSuggestedTitle {
                draft.fields.title = HikingPlanDraft.Fields.suggestedTitle(for: destination.name)
            }
            chosenRoute = nil
            draft.fields.meeting = HikingPlanMeeting()
        }
        draft.fields.selectDestination(destination)
        place = destination
    }

    private var departureDate: Binding<Date> {
        Binding(get: { draft.fields.startsAt ?? OutingClock.today }, set: { day in
            guard let start = draft.fields.startsAt else { return }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = draft.fields.timeZone
            let offset = calendar.dateComponents([.day], from: calendar.startOfDay(for: start),
                                                  to: calendar.startOfDay(for: day)).day ?? 0
            if !customSchedule && routeRegistration == nil {
                draft.fields.setSchedule(day: day)
            } else {
                for key in [\HikingPlanDraft.Fields.startsAt, \.meetAt, \.endsEta, \.signupEndsAt] {
                    if let value = draft.fields[keyPath: key] {
                        draft.fields[keyPath: key] = calendar.date(byAdding: .day, value: offset, to: value)
                    }
                }
                if quickCreate && draft.fields.repairTeamSchedule() {
                    customSchedule = false
                    status = L10n.ui("原时间已失效，已按新日期重新安排。")
                }
            }
        })
    }

    private func datePicker(_ title: String, field: Binding<Date?>, fallback: Date) -> some View {
        DatePicker(title, selection: Binding(get: { field.wrappedValue ?? fallback }, set: { customSchedule = true; field.wrappedValue = $0 }),
                   displayedComponents: [.date, .hourAndMinute])
    }

    private func meetingField(_ path: WritableKeyPath<HikingPlanMeeting, String?>) -> Binding<String> {
        Binding(get: { draft.fields.meeting[keyPath: path] ?? "" }, set: {
            draft.fields.meeting[keyPath: path] = $0.isEmpty ? nil : $0
        })
    }

    private var isDraft: Bool { basePlan == nil || basePlan?.lifecycle == "draft" }
    private var pastStart: Bool { (basePlan?.startsAt ?? .distantFuture) < .now }
    private var store: HikingPlanDraftStore {
        HikingPlanDraftStore(baseURL: api.baseURL, accountID: api.accountID, planID: editing?.id,
                             routeVersionID: routeRegistration == nil ? nil : initialRoute?.versionId,
                             destinationID: routeRegistration != nil && initialRoute == nil ? initialPlace?.id : nil)
    }

    private func load() {
        loaded = false
        basePlan = editing
        restored = false
        draft = editing.map(HikingPlanDraft.init(plan:)) ?? HikingPlanDraft()
        chosenRoute = editing?.matchingPreview(initialRoute)
        if let chosenRoute { draft.fields.selectRoute(chosenRoute) }
        place = nil
        if editing == nil {
            draft.fields.visibility = .publicPlan
            draft.fields.setSchedule(day: initialDay)
            if let initialPlace {
                draft.fields.destinationID = initialPlace.id
                draft.fields.destinationName = initialPlace.name
            }
            if let initialDestination { use(initialDestination) }
            if let initialRoute, initialRoute.coverage == "complete", initialRoute.demo != true {
                if draft.fields.destinationID == nil {
                    draft.fields.destinationID = initialRoute.destinationId
                    draft.fields.destinationName = initialRoute.destinationName
                }
                if draft.fields.destinationID == initialRoute.destinationId {
                    draft.fields.selectRoute(initialRoute)
                    chosenRoute = initialRoute
                }
            }
        }
        do {
            var saved = try store.load()
            if importGuestDraft, api.accountID != nil, editing == nil {
                let guest = HikingPlanDraftStore(baseURL: api.baseURL, accountID: nil, planID: nil)
                if let local = try guest.load() {
                    if saved == nil {
                        try store.save(local)
                        saved = local
                        try? guest.remove()
                    } else {
                        status = L10n.ui("已打开此账号的草稿。游客草稿仍保存在本机，退出登录后可继续编辑。")
                    }
                }
            }
            if let saved, routeRegistration == nil || ((initialRoute == nil || saved.fields.routeVersionID == initialRoute?.versionId) &&
                saved.fields.destinationID == initialPlace?.id) {
                draft = saved
                if chosenRoute?.versionId != draft.fields.routeVersionID { chosenRoute = nil }
                if place?.id != draft.fields.destinationID { place = nil }
                restored = true
            }
        } catch {
            saveProblem = L10n.ui("本机草稿读取失败。{1}", "\(error.localizedDescription)")
        }
        if draft.pending == nil {
            if draft.fields.startsAt == nil { draft.fields.setSchedule(day: initialDay) }
            draft.fields.fillTeamTitle()
            moreSettings = editing != nil
            customSchedule = editing != nil || restored
            if quickCreate && draft.fields.repairTeamSchedule() {
                customSchedule = false
                status = L10n.ui("草稿时间已失效，已重新安排，请核对出发日期。")
            }
        }
        if routeRegistration != nil, restored, draft.pending == nil, let initialDay {
            departureDate.wrappedValue = initialDay
        }
        loaded = true
        if let id = draft.fields.routeVersionID, chosenRoute == nil {
            Task {
                let latest = await api.routePreview(versionID: id)
                if let latest, draft.fields.routeVersionID == latest.versionId, latest.versionId == id,
                   draft.fields.routeID == latest.id {
                    chosenRoute = latest
                    draft.fields.selectRoute(latest)
                }
            }
        }
    }

    @discardableResult private func persist() -> Bool {
        do {
            try store.save(draft)
            saveProblem = nil
            return true
        } catch {
            saveProblem = L10n.ui("本机草稿保存失败。{1}", "\(error.localizedDescription)")
            return false
        }
    }

    private func fetchLatest() async {
        guard let id = draft.planID else { return }
        busy = true
        defer { busy = false }
        do {
            let latest = try await api.plan(id)
            basePlan = latest
            draft.revision = latest.revision
            conflict = false
            problem = nil
            step = .itinerary
            status = L10n.ui("已读取最新安排并保留本机字段，请核对变更再提交。")
            persist()
        } catch {
            problem = error.localizedDescription
        }
    }

    private func submit(publish requestedPublish: Bool) async {
        guard api.accountID != nil, !busy else { return }
        if draft.pending == nil && requestedPublish {
            issues = draft.fields.itineraryErrors + draft.fields.recruitmentErrors
            if isDraft {
                let now = Date.now
                if let meeting = draft.fields.meetAt, meeting <= now {
                    issues.append(L10n.ui("请选择未来的集合时间。"))
                }
                if draft.fields.visibility != .privatePlan, let cutoff = draft.fields.signupEndsAt, cutoff <= now {
                    issues.append(L10n.ui("报名截止须晚于当前时间。"))
                }
            }
            guard issues.isEmpty else { return }
        }
        busy = true
        problem = nil
        conflict = false
        defer { busy = false }
        do {
            let previous = draft.pending
            let shouldPublish = previous?.continuesToPublish ?? requestedPublish
            var response: HikingPlan
            if previous?.kind == .publish {
                response = try await sendMutation(.publish, continuesToPublish: true)
            } else {
                response = try await sendMutation(draft.planID == nil ? .create : .update, continuesToPublish: shouldPublish)
                basePlan = response
                if shouldPublish && response.lifecycle == "draft" {
                    response = try await sendMutation(.publish, continuesToPublish: true)
                }
            }
            result = response
            do { try store.remove() }
            catch { saveProblem = L10n.ui("计划已保存，本机草稿清理失败。下次打开可核对提交结果。") }
            if response.lifecycle != "draft", (response.maxPeople ?? 1) > 1 { onPublished?(response) }
        } catch {
            if case DestinationAPIError.http(let code, let reason) = error,
               (400..<500).contains(code), ![408, 429].contains(code) {
                draft.pending = nil
                persist()
                conflict = code == 409 && reason == "REVISION_CONFLICT" && draft.planID != nil
            }
            problem = HikingPlanMemberLabels.message(error)
        }
    }

    private func sendMutation(_ kind: HikingPlanDraft.Mutation.Kind, continuesToPublish: Bool) async throws -> HikingPlan {
        let operation = draft.pending ?? .init(kind: kind, key: UUID(), continuesToPublish: continuesToPublish)
        draft.pending = operation
        guard persist() else { throw DraftError.persistence }
        let response: HikingPlan
        switch kind {
        case .create:
            response = try await api.createPlan(.init(draft: draft, isCreate: true), key: operation.key)
        case .update:
            guard let id = draft.planID, draft.revision != nil else { throw DraftError.missingPlan }
            response = try await api.updatePlan(id, request: .init(draft: draft, isCreate: false), key: operation.key)
        case .publish:
            guard let id = draft.planID, let revision = draft.revision else { throw DraftError.missingPlan }
            response = try await api.publishPlan(id, revision: revision, visibility: draft.fields.visibility.rawValue, key: operation.key)
        }
        // Keep the original receipt on disk until the final result is consumed. A relaunch
        // after a lost response or failed cleanup can replay the identical request.
        guard kind != .publish, continuesToPublish, response.lifecycle == "draft" else { return response }
        let snapshot = draft
        draft.planID = response.id
        draft.revision = response.revision
        draft.pending = .init(kind: .publish, key: UUID(), continuesToPublish: true)
        guard persist() else {
            draft = snapshot
            throw DraftError.persistence
        }
        return response
    }

    private enum DraftError: LocalizedError {
        case persistence, missingPlan

        var errorDescription: String? {
            switch self {
            case .persistence: L10n.ui("无法记录本次提交。请先恢复本机存储再重试。")
            case .missingPlan: L10n.ui("计划草稿未完成，重新打开后再试。")
            }
        }
    }
}

private struct HikingPlanTimeZonePicker: View {
    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        List {
            ForEach(TimeZone.knownTimeZoneIdentifiers.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) },
                    id: \.self) { id in
                Button {
                    selection = id
                    dismiss()
                } label: {
                    HStack {
                        Text(id)
                        Spacer()
                        if id == selection { Image(systemName: "checkmark") }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(id == selection ? .isSelected : [])
            }
        }
        .searchable(text: $query, prompt: L10n.ui("搜索时区名称"))
        .navigationTitle(L10n.ui("选择时区"))
    }
}
