import SwiftUI

extension OutingRequest {
    static func routeSolo(place: OutingPlace, version: String?, date: Date, invites: Bool) -> Self {
        Self(destinationId: place.id, day: OutingClock.wire.string(from: date),
             routeId: version, visible: true, invites: invites)
    }
}

extension HikingPlanDraft.Fields {
    mutating func setOutingTime(_ date: Date, departure: Bool) {
        let calendar = OutingClock.calendar
        guard let start = startsAt else { return }
        let midnight = calendar.startOfDay(for: start)
        let time = max(midnight, calendar.date(bySettingHour: calendar.component(.hour, from: date),
            minute: calendar.component(.minute, from: date), second: 0, of: midnight) ?? date)
        if departure {
            let lead = min(3600, max(0, start.timeIntervalSince(meetAt ?? start.addingTimeInterval(-1800))))
            startsAt = time
            endsEta = time.addingTimeInterval(6 * 3600)
            meetAt = max(midnight, time.addingTimeInterval(-lead))
        } else {
            meetAt = time
        }
        signupEndsAt = meetAt
    }
}

struct RouteOutingComposer: View {
    let api: DestinationAPI
    let route: HikingPublishedRoute?
    let place: OutingPlace
    @Binding var fields: HikingPlanDraft.Fields
    @Binding var day: Date
    @Binding var expanded: Bool
    let pending: Bool
    let busy: Bool
    let message: String
    let conflict: Bool
    let retry: () -> Void
    let publish: () -> Void
    let registered: (Date) -> Void
    var chooseRoute: (() -> Void)?
    var clearRoute: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State var team = false
    @State private var invites = true
    @State private var sending = false
    @State private var failure: String?
    @State private var requestKey = UUID().uuidString
    @State private var calendarOpen = false
    @State private var noteOpen = false
    @State private var locationOpen = false
    @State private var detent = PresentationDetent.height(386)
    @Namespace private var indicator
    private let green = Color(red: 0.035, green: 0.31, blue: 0.17)
    private var compact: PresentationDetent { .height(386) }
    private var settings: PresentationDetent { .height(666) }
    private var stops: Set<PresentationDetent> {
        if typeSize.isAccessibilitySize { return [.large] }
        if !team { return [compact] }
        return [compact, settings, .large]
    }
    private var locked: Bool { busy || sending }
    private var date: Date { OutingClock.calendar.startOfDay(for: day) }
    private var solo: OutingRequest {
        .routeSolo(place: place, version: route?.versionId ?? fields.routeVersionID, date: date, invites: invites)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 24) {
                tab(false, L10n.ui("单人前往"))
                tab(true, L10n.ui("创建队伍"))
                Spacer(minLength: 0)
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.subheadline.bold()).foregroundStyle(.secondary)
                        .frame(width: 30, height: 30).background(.quaternary, in: Circle())
                        .frame(width: 44, height: 44)
                }.accessibilityLabel(L10n.ui("关闭"))
            }.padding(.top, 18).padding(.bottom, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    banner
                    if team {
                        teamOptions.disabled(pending)
                        if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(.secondary).padding(.vertical, 6) }
                        if conflict { Button(L10n.ui("读取最新安排"), action: retry) }
                    } else {
                        dateRow
                        Divider()
                        Toggle(isOn: $invites) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(L10n.ui("可组队")).font(.headline)
                                Text(L10n.ui("行程默认公开，开启后可接收组队邀请"))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }.padding(.trailing, 5).padding(.vertical, 15).accessibilityIdentifier("route.solo.invites")
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.scrollBounceBehavior(.basedOnSize)
            Button {
                if team { publish() } else { Task { await register() } }
            } label: {
                Group {
                    if locked { ProgressView().tint(.white) }
                    else { Text(team ? (pending ? L10n.ui("核对提交结果") : L10n.ui("发布约伴")) : L10n.ui("确认单人前往")) }
                }.font(.headline).frame(maxWidth: .infinity, minHeight: 54)
                    .foregroundStyle(.white).background(green, in: Capsule())
            }.padding(.vertical, 10).accessibilityIdentifier(team ? "hiking.plan.editorPrimary" : "outing.register")
        }
        .buttonStyle(.plain).tint(.outingGreen).padding(.horizontal, 18)
        .environment(\.timeZone, OutingClock.calendar.timeZone)
        .presentationBackground(Color(.systemBackground))
        .presentationDragIndicator(.visible)
        .presentationDetents(stops, selection: $detent)
        .presentationContentInteraction(.scrolls)
        .interactiveDismissDisabled(locked).disabled(locked)
        .onAppear {
            if pending { team = true; expanded = true }
            if typeSize.isAccessibilitySize { detent = .large } else if expanded { detent = settings }
        }
        .onChange(of: pending) { _, pending in
            if pending && !busy && !team { team = true; expanded = true }
        }
        .onChange(of: detent) { _, value in expanded = value != compact && team }
        .onChange(of: expanded) { _, value in
            if value != (detent != compact) { resize(value) }
        }
        .onChange(of: typeSize) { resize(expanded) }
        .onChange(of: noteOpen || locationOpen) { _, open in
            if open && team && expanded { detent = .large }
        }
        .onChange(of: solo) { requestKey = UUID().uuidString }
        .onChange(of: message) { if team && !message.isEmpty { expanded = true } }
        .alert(L10n.ui("单人前往"), isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button(L10n.ui("确定")) { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private func resize(_ large: Bool) {
        withAnimation(reduceMotion ? nil : .snappy) { detent = typeSize.isAccessibilitySize ? .large : (large ? settings : compact) }
    }

    private func tab(_ isTeam: Bool, _ label: String) -> some View {
        Button {
            guard team != isTeam else { return }
            withAnimation(reduceMotion ? nil : .snappy) {
                team = isTeam
                noteOpen = false
                locationOpen = false
                expanded = false
            }
            resize(false)
        } label: {
            Text(label).font(.headline).foregroundStyle(team == isTeam ? Color.outingGreen : Color.secondary)
                .frame(minHeight: 46).overlay(alignment: .bottom) {
                    if team == isTeam {
                        Capsule().fill(Color.outingGreen).frame(width: 34, height: 4)
                            .matchedGeometryEffect(id: "mode", in: indicator)
                    }
                }
        }.accessibilityAddTraits(team == isTeam ? .isSelected : [])
            .accessibilityIdentifier(isTeam ? "outing.createTeam" : "route.solo")
    }

    private var banner: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                Text(route?.detailTitle ?? fields.routeTitle ?? place.name)
                    .font(.title2.bold()).lineLimit(2).minimumScaleFactor(0.8)
                if let chooseRoute {
                    HStack {
                        Button(action: chooseRoute) {
                            HStack(spacing: 4) {
                                Text(L10n.ui("选择线路"))
                                Image(systemName: "chevron.right").font(.caption.bold())
                            }.frame(minHeight: 44)
                        }
                        if fields.routeVersionID != nil, let clearRoute {
                            Button(L10n.ui("清除"), systemImage: "xmark.circle.fill", action: clearRoute)
                                .labelStyle(.iconOnly).frame(width: 44, height: 44)
                        }
                    }.font(.subheadline.weight(.medium)).foregroundStyle(green).disabled(pending || locked)
                } else if let route {
                    Text(route.difficultyTitle + " · " + String(format: "%.1f km", route.distanceM / 1000))
                        .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                }
            }.padding(.leading, 16)
            Spacer(minLength: 0)
            if let lines = route?.geometry?.lines,
               let preview = HikingPlanRouteThumbnail(lines: lines.map { $0.map { [$0.longitude, $0.latitude] } }) {
                preview.frame(width: 116, height: 104).padding(.trailing, 8).accessibilityHidden(true)
            }
        }.frame(maxWidth: .infinity, minHeight: 110, alignment: .leading)
        .background {
            LinearGradient(colors: [.outingGreen.opacity(0.04), .green.opacity(0.17)], startPoint: .leading, endPoint: .trailing)
                .overlay {
                    Canvas { context, size in
                        for i in 0..<19 {
                            let x = size.width - CGFloat(i) * 12
                            var p = Path()
                            p.move(to: CGPoint(x: x + 36, y: 0))
                            p.addCurve(to: CGPoint(x: x - 48, y: size.height),
                                control1: CGPoint(x: x + 38, y: 92), control2: CGPoint(x: x - 56, y: 12))
                            context.stroke(p, with: .color(.outingGreen.opacity(0.08)), lineWidth: 0.7)
                        }
                    }
                }
        }.clipShape(.rect(cornerRadius: 16))
    }

    private func shortDay(_ value: Date) -> String {
        if value == OutingClock.today { return L10n.ui("今天") }
        if value == OutingClock.add(1, to: OutingClock.today) { return L10n.ui("明天") }
        return OutingClock.display("EEE").string(from: value)
    }

    private var dateRow: some View {
        Button { calendarOpen = true } label: {
            HStack {
                Text(L10n.ui("出发日期"))
                Spacer()
                HStack(spacing: 6) {
                    Text(shortDay(date) + " · " + OutingClock.display("MMMd").string(from: date))
                    Image(systemName: team ? "calendar" : "chevron.down").font(.subheadline.bold())
                }.foregroundStyle(Color.outingGreen)
            }.font(.headline).frame(minHeight: 58).contentShape(Rectangle())
        }.popover(isPresented: $calendarOpen) {
            DatePicker(L10n.ui("出发日期"), selection: Binding(get: { date }, set: {
                day = $0
                calendarOpen = false
            }), in: OutingClock.today...OutingClock.last, displayedComponents: .date)
                .datePickerStyle(.graphical).padding().frame(minWidth: 320).presentationCompactAdaptation(.popover)
        }
    }

    private var days: some View {
        HStack(spacing: 2) {
            ForEach(0..<7, id: \.self) { index in
                let value = OutingClock.add(index, to: OutingClock.today)
                Button { day = value } label: {
                    VStack(spacing: 6) {
                        Text(shortDay(value)).font(.caption).lineLimit(1).minimumScaleFactor(0.6)
                        Text(String(OutingClock.calendar.component(.day, from: value))).font(.headline)
                    }.frame(maxWidth: .infinity, minHeight: 58)
                        .foregroundStyle(value == date ? Color.white : .primary)
                        .background(value == date ? green : Color.clear, in: .rect(cornerRadius: 14))
                }.accessibilityAddTraits(value == date ? .isSelected : [])
            }
        }.padding(.bottom, 12)
    }

    private func timePicker(_ departure: Bool) -> some View {
        let title = departure ? L10n.ui("出发时间") : L10n.ui("集合时间")
        return VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            DatePicker(title, selection: Binding(get: { (departure ? fields.startsAt : fields.meetAt) ?? day },
                set: { fields.setOutingTime($0, departure: departure) }), displayedComponents: .hourAndMinute)
                .labelsHidden().datePickerStyle(.compact)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var teamOptions: some View {
        if expanded {
            dateRow
            days
            Divider()
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                timePicker(false)
                timePicker(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.ui("队伍人数")).font(.caption).foregroundStyle(.secondary)
                    Menu {
                        Button(L10n.ui("减少")) { fields.maxPeople -= 1 }.disabled(fields.maxPeople <= 2)
                        Button(L10n.ui("增加")) { fields.maxPeople += 1 }.disabled(fields.maxPeople >= 1000)
                        ForEach([2, 4, 6, 8, 10, 12, 16, 20], id: \.self) { n in
                            Button(L10n.ui("{1} 人", String(n))) { fields.maxPeople = n }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(L10n.ui("{1} 人", String(fields.maxPeople))).font(.headline)
                            Image(systemName: "chevron.down").font(.caption)
                        }.frame(minHeight: 34)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(.vertical, 14)
            Divider()
            optionalRow(L10n.ui("集合地点"), "mappin", $fields.publicMeetArea, $locationOpen)
            Divider()
            optionalRow(L10n.ui("约伴说明"), "pencil", $fields.intro, $noteOpen)
            Divider()
        } else {
            Button { expanded = true } label: {
                HStack {
                    Text(L10n.ui("{1} 出发", (date <= OutingClock.add(1, to: OutingClock.today) ? shortDay(date) : OutingClock.label.string(from: date)) + " " + OutingClock.clock.string(from: day)))
                    Image(systemName: "chevron.down").font(.subheadline)
                }.font(.title3.bold()).foregroundStyle(Color.outingGreen).frame(minHeight: 60)
            }
        }
        HStack {
            if expanded {
                Menu {
                    Picker(L10n.ui("可见范围"), selection: $fields.visibility) {
                        Text(L10n.ui("公开招募")).tag(HikingPlanVisibility.publicPlan)
                        Text(L10n.ui("仅邀请")).tag(HikingPlanVisibility.invite)
                    }
                } label: { Label(fields.visibility.title, systemImage: "globe").foregroundStyle(Color.outingGreen) }
            } else {
                Text(fields.visibility.title + " · " + L10n.ui("最多 {1} 人", String(fields.maxPeople)))
            }
            Spacer()
            Button { expanded.toggle() } label: {
                HStack(spacing: 4) {
                    Text(expanded ? L10n.ui("收起设置") : L10n.ui("更多设置"))
                    Image(systemName: expanded ? "chevron.down" : "chevron.up").font(.caption)
                }.frame(minHeight: 48)
            }
        }.font(.subheadline).foregroundStyle(.secondary)
    }

    private func optionalRow(_ title: String, _ symbol: String, _ value: Binding<String>, _ open: Binding<Bool>) -> some View {
        VStack(alignment: .leading) {
            Button { open.wrappedValue.toggle() } label: {
                HStack {
                    Label { Text(title) } icon: { Image(systemName: symbol).foregroundStyle(Color.outingGreen) }
                    Spacer()
                    Text(value.wrappedValue.isEmpty ? L10n.ui("选填") : value.wrappedValue).lineLimit(1).foregroundStyle(.secondary)
                    Image(systemName: open.wrappedValue ? "chevron.up" : "chevron.right").font(.caption)
                }.frame(minHeight: 54).contentShape(Rectangle())
            }
            if open.wrappedValue {
                TextField(symbol == "mappin" ? L10n.ui("公开集合区域") : title, text: value, axis: .vertical)
                    .lineLimit(1...5).textFieldStyle(.roundedBorder).padding(.bottom, 10)
            }
        }
    }

    private func register() async {
        guard !sending, !busy else { return }
        sending = true
        defer { sending = false }
        do {
            try await api.outing("solo", solo, key: requestKey)
            registered(date)
        } catch { failure = outingError(error) }
    }
}

struct OutingComposerPresentation: ViewModifier {
    let api: DestinationAPI
    let place: OutingPlace?
    let route: HikingPublishedRoute?
    @Binding var showOuting: Bool
    @Binding var plazaDay: Date?
    @Environment(\.hikingPlanningActions) private var planning
    @State private var publishedTeam: String?
    @State private var openTeam: String?
    @State private var registeredDay: Date?
    @Environment(\.appFeedback) private var feedback

    func body(content: Content) -> some View {
        content
        .sheet(isPresented: $showOuting, onDismiss: {
            if let registeredDay {
                plazaDay = OutingClock.calendar.startOfDay(for: registeredDay)
                self.registeredDay = nil
                if let publishedTeam {
                    openTeam = publishedTeam
                    self.publishedTeam = nil
                } else {
                    feedback.info(L10n.ui("已登记单人前往"), title: route?.detailTitle ?? place?.name ?? "", source: "route.solo")
                }
            }
        }) {
            if let place {
                NavigationStack {
                    HikingPlanEditorView(api: api, initialRoute: route, initialPlace: place, initialDay: plazaDay,
                        onPublished: { plan in
                            registeredDay = plan.startsAt ?? plazaDay ?? OutingClock.today
                            publishedTeam = plan.id
                            PlazaCalendar.shared.invalidate()
                            showOuting = false
                        }, routeRegistration: { day in
                            registeredDay = day
                            showOuting = false
                        })
                }
            }
        }
        .navigationDestination(item: $openTeam) { id in
            HikingPlanDetailView(api: api, planID: id, onStart: planning.start, onSignIn: planning.signIn)
        }
    }
}
