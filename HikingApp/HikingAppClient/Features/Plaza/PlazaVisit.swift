import SwiftUI

extension Notification.Name {
    static let trailLookSaved = Notification.Name("hiking.trailLookSaved")
}

struct PlazaVisit: Identifiable {
    var team: OutingData.Listing?
    var person: OutingPerson?
    let date: Date
    let looks: [TrailLook]
    var specialties: [String]? = nil
    var id: String { team?.id ?? person?.id ?? "" }
    var name: String { team?.title ?? person?.name ?? "" }
    var routeID: String? { team?.routeId ?? person?.routeId }
    var trail: String? { team?.routeTitle ?? person?.route }
    var label: String {
        if let team { return "\(name) · \(team.size)/\(team.capacity)" }
        return name + (person?.mine == true ? " · 我" : " · 单人")
    }
    var time: String {
        let day = OutingClock.label.string(from: date)
        guard let clock = team?.departure ?? person?.departure, !clock.isEmpty else { return day + " 待定" }
        return day + " " + clock.prefix(5)
    }
    var action: String {
        if let team {
            if team.member { return "我的队伍" }
            if team.pending { return "已申请 · 查看" }
            if team.size >= team.capacity || team.visibility == "invite" { return "查看计划" }
            return "申请加入"
        }
        if person?.mine == true { return "编辑出行" }
        return person?.invites == true ? "聊聊并邀同行" : "聊一聊"
    }
    static func entries(_ data: OutingData, start: Date, mine: TrailLook) -> [Self] {
        let teams = data.teams.map { item in
            // The public contract provides a count, never the roster. Other figures are illustrative.
            var cast = Array(TrailLook.presets.prefix(min(4,max(item.size,1))))
            if item.member { cast[0] = mine }
            return Self(team:item,date:item.day.flatMap(OutingClock.wire.date(from:)) ?? start,looks:cast)
        }
        let people = data.people.filter { $0.visible || $0.mine }.map { p in
            let appearance = p.mine ? mine : p.look
            return Self(person:p,date:p.date,looks:[appearance ?? TrailLook.presets[3]],specialties:appearance.map { [$0.specialty] })
        }
        return (teams+people).sorted {
            if $0.date != $1.date { return $0.date < $1.date }
            let l = $0.team?.departure ?? $0.person?.departure ?? "99"
            let r = $1.team?.departure ?? $1.person?.departure ?? "99"
            return l == r ? $0.id < $1.id : l < r
        }
    }
}

struct PlazaWindow: View {
    let api: DestinationAPI
    let place: OutingPlace
    let routes: [HikingPublishedRoute]
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    var sample: [PlazaVisit]? = nil
    var startExpanded = false
    // A route header and the destination window share the same scene and calendar.
    var routeVersion: String?
    var selectedDate: Binding<Date?>?
    private var header: Bool { routeVersion != nil }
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
    @State private var demoNotice = false
    @State private var visits: [PlazaVisit] = []
    @State private var page: CGFloat = 0
    @State private var focus: Int?
    @State private var loading = true
    @State private var error: String?
    @State private var refresh = 0
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(spacing: 10) {
            if !header {
                HStack {
                    Text(place.name.contains("湖") ? "湖畔小广场" : "徒步小广场").font(.title.bold())
                    Spacer()
                    Button { if sample != nil { demoNotice = true } else { roster = true } } label: {
                        Label("约伴",systemImage:"plus").font(.headline)
                            .padding(.horizontal,16).frame(height:34)
                            .foregroundStyle(Color.outingGreen)
                            .background(Color.green.opacity(0.16),in:Capsule()).frame(minHeight:44)
                    }.buttonStyle(.plain).accessibilityIdentifier("place.create")
                        .alert("本地演示",isPresented:$demoNotice) { Button("知道了") {} }
                            message:{ Text("在正式地点页可以登记单人出行或发起队伍。") }
                }
                .padding(.horizontal,11)
            }
            ZStack {
                if !full {
                    PlazaViewport(visits:visits, routes:routes, page:$page, focus:$focus, preview:true, routeHeader:header, lakePreview:place.name.contains("湖"),
                                  open: { full = true }, activate: { _ in }, showRoute: {_ in})
                }
                VStack {
                    if header { Spacer() }
                    HStack {
                        dateButton
                        Spacer()
                        Button { focus = nil; full = true } label: {
                            Image(systemName:"arrow.up.left.and.arrow.down.right").bold()
                                .frame(width:36,height:36).background(.regularMaterial,in:Circle()).frame(width:44,height:44)
                        }.accessibilityLabel("全屏广场").accessibilityIdentifier("plaza.expand")
                    }
                    if !header { Spacer() }
                    if loading { ProgressView().padding().background(.regularMaterial,in:Circle()) }
                    else if let error {
                        Button(error + " · 重试") { refresh += 1 }.font(.footnote)
                            .padding(10).background(.regularMaterial,in:Capsule())
                    } else if visits.isEmpty {
                        Text(api.accountID == nil ? "暂无公开队伍 · 登录查看单人" : "还没有公开约伴")
                            .font(.subheadline).padding(10).background(.regularMaterial,in:Capsule())
                    }
                }.padding(10).padding(.bottom, header ? 20 : 0)
            }
            .foregroundStyle(.primary)
            .tint(.primary)
            .aspectRatio(header ? 1.18 : 1.62,contentMode:.fit).clipShape(.rect(cornerRadius:header ? 0 : 22))
        }
        .padding(.horizontal,header ? 0 : 6).padding(.top,header ? 0 : 12).padding(.bottom,header ? 0 : 14)
        .task(id:"\(day?.timeIntervalSince1970 ?? 0):\(refresh):\(place.id):\(api.accountID ?? 0)") { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .trailLookSaved)) { event in
            if event.object as? String == TrailLook.key(api) { refresh += 1 }
        }
        .onChange(of: phase) { _,v in if v == .active { refresh += 1 } }
        .sheet(isPresented:$roster,onDismiss:{ refresh += 1 }) {
            NavigationStack {
                if let day {
                    OutingRoster(api:api,place:place,day:day) { self.day = $0 }.id(day)
                } else {
                    ScrollView { OutingCalendar(api:api,place:place) }
                        .navigationTitle("选择约伴日期").navigationBarTitleDisplayMode(.inline)
                }
            }
        }
        .sheet(isPresented:Binding(get:{ calendar && !full },set:{calendar = $0})) { datePicker }
        .fullScreenCover(isPresented:$full,onDismiss:{ focus = nil; refresh += 1 }) {
            PlazaExploration(api:api,place:place,routes:routes,selectRoute:selectRoute,
                             visits:visits,page:$page,focus:$focus,sample:sample != nil,
                             dateControl: { dateButton },reload:{ refresh += 1 },parentVersion:routeVersion)
                .sheet(isPresented:$calendar) { datePicker }
        }
    }

    private var dateButton: some View {
        Menu {
            Button("未来 7 天") { day = nil }
            Button("今天") { day = OutingClock.today }
            Button("指定日期…") {
                pickerDate = day ?? OutingClock.today
                calendar = true
            }
        } label: {
            HStack(spacing:6) {
                Image(systemName:"calendar")
                Text(day.map(OutingClock.label.string(from:)) ?? "未来7天")
                Image(systemName:"chevron.down").font(.caption.bold())
            }
                .font(.subheadline.bold()).padding(.horizontal,12).frame(height:35)
                .foregroundStyle(Color.outingGreen).background(.regularMaterial,in:Capsule()).frame(minHeight:44)
        }.accessibilityIdentifier("plaza.date")
    }

    private var datePicker: some View {
        NavigationStack {
            DatePicker("日期",selection:$pickerDate,in:OutingClock.today...OutingClock.last,displayedComponents:.date)
                .datePickerStyle(.graphical).padding().environment(\.timeZone,OutingClock.calendar.timeZone)
                .toolbar { Button("完成") { day = OutingClock.calendar.startOfDay(for:pickerDate);calendar = false } }
        }.presentationDetents([.medium,.large])
    }

    private func load() async {
        let start = day ?? OutingClock.today
        let count = day == nil ? 7 : 1
        loading = true
        error = nil
        do {
            let fresh: [PlazaVisit]
            if let sample {
                fresh = sample.filter { $0.date >= start && $0.date < OutingClock.add(count,to:start) }
            } else {
                let result = try await api.outingCalendar(place,start,days:count,plaza:true)
                try Task.checkCancellation()
                fresh = PlazaVisit.entries(result,start:start,mine:TrailLook.local(api))
            }
            try Task.checkCancellation()
            let filtered = fresh.filter { routeVersion == nil || $0.routeID == routeVersion }
            if visits.map(\.id) != filtered.map(\.id) { focus = nil; page = 0 }
            visits = filtered
            if startExpanded && !hasOpened { hasOpened = true; full = true }
        } catch {
            if Task.isCancelled { return }
            focus = nil
            visits = []
            self.error = "约伴加载失败"
        }
        loading = false
    }
}
