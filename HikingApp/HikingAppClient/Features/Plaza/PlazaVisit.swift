import SwiftUI

extension Notification.Name {
    static let trailLookSaved = Notification.Name("hiking.trailLookSaved")
}

struct PlazaVisit: Identifiable {
    var team: OutingData.Listing?
    var person: OutingPerson?
    let date: Date
    let looks: [TrailLook]
    // The 2D roster keeps every slot, including private or unconfigured appearances.
    var portraits: [TrailLook?]? = nil
    var specialties: [String]? = nil
    var id: String { team?.id ?? person?.id ?? "" }
    var name: String { team?.title ?? person?.name ?? "" }
    var routeID: String? { team?.routeId ?? person?.routeId }
    var trail: String? { team?.routeTitle ?? person?.route }
    var label: String {
        if let team { return "\(name) · \(team.size)/\(team.capacity)" }
        return name + (person?.mine == true ? L10n.ui(" · 我") : L10n.ui(" · 单人"))
    }
    var time: String {
        let day = OutingClock.label.string(from: date)
        guard let clock = team?.departure ?? person?.departure, !clock.isEmpty else { return day + L10n.ui(" 待定") }
        return day + " " + clock.prefix(5)
    }
    var action: String {
        if let team {
            if team.member { return L10n.ui("我的队伍") }
            if team.pending { return L10n.ui("已申请 · 查看") }
            if team.size >= team.capacity || team.visibility == "invite" { return L10n.ui("查看计划") }
            return L10n.ui("申请加入")
        }
        if person?.mine == true { return L10n.ui("编辑出行") }
        return person?.invites == true ? L10n.ui("聊聊并邀同行") : L10n.ui("聊一聊")
    }
    static func entries(_ data: OutingData, start: Date, mine: TrailLook?, preferLocal: Bool = true) -> [Self] {
        let teams = data.teams.map { item in
            var portraits = item.memberLooks ?? Array(repeating: nil, count: max(1, item.size))
            if item.member, !portraits.isEmpty, preferLocal || portraits[0] == nil, let mine { portraits[0] = mine }
            // The original 3D stage fits four actors. Its fallback cast stays on that stage.
            let cast = portraits.prefix(4).enumerated().map { $0.element ?? TrailLook.presets[$0.offset] }
            return Self(team:item,date:item.day.flatMap(OutingClock.wire.date(from:)) ?? start,
                        looks:cast, portraits:portraits)
        }
        let people = data.people.filter { $0.visible || $0.mine }.map { p in
            let appearance = p.mine && (preferLocal || p.look == nil) ? (mine ?? p.look) : p.look
            return Self(person:p,date:p.date,looks:[appearance ?? TrailLook.presets[3]],portraits:[appearance],specialties:appearance.map { [$0.specialty] })
        }
        return (teams+people).sorted {
            if $0.date != $1.date { return $0.date < $1.date }
            let l = $0.team?.departure ?? $0.person?.departure ?? "99"
            let r = $1.team?.departure ?? $1.person?.departure ?? "99"
            return l == r ? $0.id < $1.id : l < r
        }
    }
}

struct PlazaWindow<Overview: View>: View {
    let api: DestinationAPI
    let place: OutingPlace
    let routes: [HikingPublishedRoute]
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    var sample: [PlazaVisit]? = nil
    var startExpanded = false
    // A route header and the destination window share the same scene and calendar.
    var routeVersion: String?
    var selectedDate: Binding<Date?>?
    var onCreate: (() -> Void)?
    @ViewBuilder var overview: () -> Overview
    private var header: Bool { routeVersion != nil }
    private var timeline: Bool {
        guard !header, !startExpanded else { return false }
        #if DEBUG
        // Only local UI fixtures may override the app's single build setting.
        if sample != nil {
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-plaza-3d") { return false }
            if args.contains("-plaza-2d") { return true }
        }
        #endif
        return SupportAppEnvironment.destinationPlazaStyle == .timeline2D
    }
    @State private var hasOpened = false
    @State private var localDay: Date?
    private var day: Date? {
        get {
            if let selectedDate { return selectedDate.wrappedValue }
            return localDay
        }
        nonmutating set {
            if let selectedDate { selectedDate.wrappedValue = newValue }
            else { localDay = newValue }
        }
    }
    @State private var pickerDate = OutingClock.today
    @State private var calendar = false
    @State private var full = false
    @State private var roster = false
    @Environment(\.appFeedback) private var feedback
    @State private var visits: [PlazaVisit] = []
    @State private var page: CGFloat = 0
    @State private var focus: Int?
    @State private var loading = true
    @State private var error: String?
    @State private var refresh = 0
    @State private var lifecycle = AppRefreshLifecycle()
    @State private var loadedRange: DateInterval?
    @Environment(\.scenePhase) private var phase

    @Environment(\.hikingPlanningActions) private var planning

    private var emptyTimeline: Bool {
        !loading && error == nil && visits.isEmpty
    }

    private func createOuting() {
        if sample != nil { feedback.info(L10n.ui("在正式地点页可以登记单人出行或发起队伍。"), title: L10n.ui("本地演示"), source: "plaza.visit"); return }
        if api.accountID == nil { planning.signIn() } else { onCreate?() }
    }

    private var createButton: some View {
        Button(action: createOuting) {
            Label(L10n.ui("约伴"), systemImage: "plus").font(.subheadline.bold())
                .padding(.horizontal, 14).frame(minHeight: 34)
                .foregroundStyle(Color.outingGreen)
                .background(Color.green.opacity(0.16), in: Capsule())
                .frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("place.create")
    }

    var body: some View {
        VStack(spacing: 10) {
            if !header && !timeline {
                HStack {
                    Text(place.name.contains("湖") ? L10n.ui("湖畔小广场") : L10n.ui("徒步小广场")).font(.title.bold())
                    Spacer()
                    createButton
                }
                .padding(.horizontal, 11)
            }
            if !timeline { gamePreview }
            if header { overview() }
            if header || timeline {
                outings
                    .padding(.horizontal, header ? 6 : 0)
                    .padding(.bottom, header ? 14 : 0)
            }
        }
        .padding(.horizontal,header ? 0 : 6).padding(.top,header ? 0 : 12).padding(.bottom,header ? 0 : 14)
        .onChange(of: phase, initial: true) { _, phase in lifecycle.update(phase) }
        .task(id: "\(day?.timeIntervalSince1970 ?? 0):\(refresh):\(place.id):\(api.accountID ?? 0):\(lifecycle.active):\(PlazaCalendar.shared.revision)") {
            guard lifecycle.active else { return }
            await load()
        }
        .onReceive(NotificationCenter.default.publisher(for: .trailLookSaved)) { event in
            if event.object as? String == TrailLook.key(api) { refresh += 1 }
        }
        .sheet(isPresented:$roster,onDismiss:{ refresh += 1 }) {
            NavigationStack {
                if header, let route = routes.first(where: { $0.versionId == routeVersion }) {
                    let date = day ?? OutingClock.today
                    OutingRoster(api: api, place: place, day: date, initialRoute: route) { self.day = $0 }.id(date)
                } else if let day {
                    OutingRoster(api:api,place:place,day:day) { self.day = $0 }.id(day)
                } else {
                    ScrollView { OutingCalendar(api:api,place:place) }
                        .navigationTitle(L10n.ui("选择约伴日期")).navigationBarTitleDisplayMode(.inline)
                }
            }
        }
        .sheet(isPresented:Binding(get:{ calendar && !full },set:{calendar = $0})) { datePicker }
        .fullScreenCover(isPresented:$full,onDismiss: {
            if header { day = nil }
            focus = nil
            refresh += 1
        }) {
            PlazaExploration(api:api,place:place,routes:routes,selectRoute:selectRoute,
                             visits:visits,page:$page,focus:$focus,sample:sample != nil,
                             dateControl: { dateButton },reload:{ refresh += 1 },parentVersion:routeVersion)
                .sheet(isPresented:$calendar) { datePicker }
        }
    }

    @ViewBuilder private var outings: some View {
        if emptyTimeline {
            EmptyTrailInvitation(guest: api.accountID == nil, look: TrailLook.cached(api), showTitle: !header) {
                createOuting()
            }
            .padding(.horizontal, 11)
        } else {
            PlazaTimeline(visits: visits, loading: loading, error: error, guest: api.accountID == nil,
                          retry: { refresh += 1 }, create: { createButton }) { visit in
                PlazaExploration(api: api, place: place, routes: routes, selectRoute: selectRoute,
                                 visits: visits, page: $page, focus: $focus, sample: sample != nil,
                                 dateControl: { EmptyView() }, reload: { refresh += 1 }, parentVersion: routeVersion, timelineVisit: visit)
            }
        }
    }

    private var gamePreview: some View {
        ZStack {
            if !full {
                PlazaViewport(visits:visits, routes:routes, page:$page, focus:$focus, preview:true, routeHeader:header, lakePreview:place.name.contains("湖"),
                              open: { full = true }, activate: { _ in }, showRoute: {_ in})
            }
            VStack {
                if header { Spacer() }
                HStack {
                    if !header { dateButton }
                    Spacer()
                    Button { focus = nil; full = true } label: {
                        Image(systemName:"arrow.up.left.and.arrow.down.right").bold()
                            .frame(width:36,height:36).background(.regularMaterial,in:Circle()).frame(width:44,height:44)
                    }.accessibilityLabel(L10n.ui("全屏广场")).accessibilityIdentifier("plaza.expand")
                }
                if !header {
                    Spacer()
                    if loading { ProgressView().padding().background(.regularMaterial,in:Circle()) }
                    else if let error {
                        Button(error + L10n.ui(" · 重试")) { refresh += 1 }.font(.footnote)
                            .padding(10).background(.regularMaterial,in:Capsule())
                    } else if visits.isEmpty {
                        Text(api.accountID == nil ? L10n.ui("暂无公开队伍 · 登录查看单人") : L10n.ui("还没有公开约伴"))
                            .font(.subheadline).padding(10).background(.regularMaterial,in:Capsule())
                    }
                }
            }.padding(10).padding(.bottom, header ? 20 : 0)
        }
        .foregroundStyle(.primary)
        .tint(.primary)
        .aspectRatio(header ? 1.50 : 1.62,contentMode:.fit).clipShape(.rect(cornerRadius:header ? 0 : 22))
    }

    private var dateButton: some View {
        Menu {
            Button(header ? L10n.ui("未来30天") : L10n.ui("未来 7 天")) { day = nil }
            Button(L10n.ui("今天")) { day = OutingClock.today }
            Button(L10n.ui("指定日期…")) {
                pickerDate = day ?? OutingClock.today
                calendar = true
            }
            if sample == nil {
                Divider()
                Button(L10n.ui("查看同行")) { roster = true }
            }
        } label: {
            HStack(spacing:6) {
                Image(systemName:"calendar")
                Text(day.map(OutingClock.label.string(from:)) ?? (header ? L10n.ui("未来30天") : L10n.ui("未来7天")))
                Image(systemName:"chevron.down").font(.caption.bold())
            }
                .font(.subheadline.bold()).padding(.horizontal,12).frame(height:35)
                .foregroundStyle(Color.outingGreen).background { if !timeline { Capsule().fill(.regularMaterial) } }.frame(minHeight:44)
        }.accessibilityIdentifier("plaza.date")
    }

    private var datePicker: some View {
        NavigationStack {
            DatePicker(L10n.ui("日期"),selection:$pickerDate,in:OutingClock.today...OutingClock.last,displayedComponents:.date)
                .datePickerStyle(.graphical).padding().environment(\.timeZone,OutingClock.calendar.timeZone)
                .toolbar { Button(L10n.ui("完成")) { day = OutingClock.calendar.startOfDay(for:pickerDate);calendar = false } }
        }.presentationDetents([.medium,.large])
    }

    private func load() async {
        let start = day ?? OutingClock.today
        let count = day == nil ? (header ? 30 : 7) : 1
        let range = DateInterval(start: start, end: OutingClock.add(count, to: start))
        loading = loadedRange != range || error != nil
        error = nil
        do {
            let fresh: [PlazaVisit]
            if let sample {
                fresh = sample.filter { $0.date >= start && $0.date < OutingClock.add(count,to:start) }
            } else {
                let result = try await PlazaCalendar.shared.calendar(api: api, place: place, start: start, days: count)
                try Task.checkCancellation()
                fresh = PlazaVisit.entries(result,start:start,mine:TrailLook.cached(api),
                                           preferLocal:TrailLook.preferredLocal(api))
            }
            try Task.checkCancellation()
            let filtered = fresh.filter { routeVersion == nil || $0.routeID == routeVersion }
            if visits.map(\.id) != filtered.map(\.id) { focus = nil; page = 0 }
            visits = filtered
            loadedRange = range
            if startExpanded && !hasOpened { hasOpened = true; full = true }
        } catch {
            if Task.isCancelled || error is CancellationError { return }
            focus = nil
            visits = []
            self.error = L10n.ui("约伴加载失败")
        }
        loading = false
    }
}
