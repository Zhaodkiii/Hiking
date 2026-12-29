import MapKit
import SwiftUI

struct TeamLandscape: View {
    var people = 0
    private let path: [CGPoint] = [
        .init(x: 0.204, y: 0.672), .init(x: 0.306, y: 0.624), .init(x: 0.368, y: 0.569),
        .init(x: 0.453, y: 0.535), .init(x: 0.466, y: 0.438), .init(x: 0.571, y: 0.397),
        .init(x: 0.633, y: 0.325), .init(x: 0.715, y: 0.205)
    ]

    var body: some View {
        Image("TeamMountain").resizable().scaledToFit()
            .overlay {
                GeometryReader { proxy in
                    ForEach(0..<min(people, path.count), id: \.self) { index in
                        Image(systemName: "figure.hiking")
                            .font(.system(size: proxy.size.width * 0.052, weight: .bold))
                            .foregroundStyle(Color(red: 0.06, green: 0.26, blue: 0.21))
                            .shadow(color: .white, radius: 1)
                            .position(x: proxy.size.width * path[index].x,
                                      y: proxy.size.height * path[index].y - proxy.size.width * 0.026)
                    }
                }
            }
            .accessibilityHidden(true)
    }
}

enum TeamSchedule {
    static func activeCreatedTeams(_ plans: [HikingPlan], now: Date) -> [HikingPlan] {
        plans.filter { plan in
            guard plan.role == "organizer", ["public", "invite"].contains(plan.visibility) else { return false }
            switch plan.lifecycle {
            case "scheduled": return (plan.meetAt ?? .distantPast) > now
            case "confirmed": return (plan.endsEta ?? .distantFuture) > now
            default: return false
            }
        }
    }

    static func upcoming(_ plans: [HikingPlan], recordingID: String?, now: Date) -> [HikingPlan] {
        plans.filter {
            $0.visibility != "private" && ["scheduled", "confirmed"].contains($0.lifecycle)
                && ($0.endsEta ?? .distantFuture) > now
                && ($0.role == "organizer" || ["accepted", "pending", "reconfirm"].contains($0.applicationStatus ?? ""))
        }.sorted { left, right in
            func rank(_ plan: HikingPlan) -> Int {
                if plan.id == recordingID { return 0 }
                if plan.applicationStatus == "pending" { return 3 }
                if plan.applicationStatus == "reconfirm" || plan.homeAttention == "route_unavailable" { return 1 }
                return 2
            }
            return (rank(left), left.meetAt ?? left.startsAt ?? .distantFuture) <
                   (rank(right), right.meetAt ?? right.startsAt ?? .distantFuture)
        }
    }

    static func filters(weekend: Bool, now: Date) -> HikingPlanFilters {
        var filter = HikingPlanFilters(from: now, seatsAvailable: true)
        if weekend, let monday = OutingClock.calendar.dateInterval(of: .weekOfYear, for: now)?.start {
            filter.from = max(now, OutingClock.add(5, to: monday))
            filter.until = OutingClock.add(7, to: monday)
        }
        return filter
    }
}

struct HikingTeamsView: View {
    let api: DestinationAPI
    let openRecording: () -> Void
    var createdPlans: [HikingPlan]? = nil
    @Environment(\.hikingPlanningActions) private var planning
    @Environment(ChatRuntime.self) private var runtime
    @EnvironmentObject private var recording: HikingRecordingSession
    @Environment(\.scenePhase) private var phase
    @State var selectedPlanID: String? = nil
    @State private var team = TrailTeamSession()
    @State private var plans = [HikingPlan]()
    @State private var suggestions = [HikingPlan]()
    @State private var meeting: HikingPlanMeeting?
    @State private var request: HikingPlanApplication?
    @State private var panel: TeamPanel?
    @State private var review: HikingPlanApplication?
    @State private var weekend = false
    @State private var loading = true
    @State private var failed = false
    @State private var generation = UUID()
    @State private var refresh = UUID()
    @Environment(\.appFeedback) private var feedback
    @State private var continueDraft = false
    @State private var inviteAfterPublish: String?
    @State private var confirming = false
    @State private var confirmError: String?
    @State private var confirmationKeys: [String: String] = [:]

    private var activeID: String? {
        guard recording.canResume else { return nil }
        return recording.liveInteraction.team.team?.id ?? recording.chatPlanID
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text(L10n.ui("队伍")).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button(L10n.ui("发起队伍"), systemImage: "plus") { panel = .create }
                        .labelStyle(.iconOnly).buttonStyle(.glass).buttonBorderShape(.circle)
                        .controlSize(.large).accessibilityIdentifier("teams.create")
                }
                if failed {
                    Button(L10n.ui("队伍加载失败，轻点重试"), systemImage: "arrow.clockwise") { refresh = UUID() }
                } else if let plan = plans.first {
                    current(plan)
                    ForEach(plans.dropFirst()) { other in
                        Button {
                            selectedPlanID = other.id
                            reload()
                        } label: { row(other) }
                            .buttonStyle(.plain)
                            .accessibilityHint(L10n.ui("切换到这个队伍"))
                    }
                } else if loading && suggestions.isEmpty {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                } else {
                    discover
                }
                if let last = recording.records.first(where: { $0.planID != nil }) {
                    NavigationLink {
                        HikingSavedActivityView(session: recording, record: last, onOpenRecording: openRecording)
                    } label: {
                        HStack {
                            Image(systemName: "figure.hiking")
                            Text(last.endedAt, format: .dateTime.month().day())
                            Text(L10n.ui("· 查看徒步记录"))
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption)
                        }.frame(minHeight: 44)
                    }
                }
                links
            }
            .padding(.horizontal, 22).padding(.vertical, 16)
            .frame(maxWidth: 650)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemBackground))
        .tint(.hikingPine)
        .task(id: refresh) { await load() }
        .onChange(of: createdTeamVersions) { reload() }
        .onChange(of: phase) { if phase == .active { refresh = UUID() } }
        .onChange(of: activeID) { selectedPlanID = activeID; reload() }
        .onChange(of: weekend) { refresh = UUID() }
        .refreshable { await refreshTeams() }
        .sheet(item: $panel, onDismiss: {
            if continueDraft {
                continueDraft = false
                planning.signInForDraft()
            } else { reload() }
        }) { page in
            if page == .create {
                NavigationStack {
                    HikingPlanEditorView(api: api, presentedAsSheet: true) { published in
                        plans.removeAll { $0.id == published.id }
                        plans.insert(published, at: 0)
                        selectedPlanID = published.id
                        inviteAfterPublish = published.visibility == "invite" ? published.id : nil
                        panel = nil
                    }
                        .environment(\.hikingPlanningActions, sheetActions)
                }
            } else {
                TeamPanelView(panel: page, team: team, enter: { id in
                    let info = try await team.fetch(planID: id)
                    team.enter(info)
                }, focus: { _ in }, follow: { _ in }, recordingMode: false)
                .task { await team.run() }
            }
        }
        .sheet(item: $review, onDismiss: reload) { item in
            if let plan = plans.first, plan.id == item.planId {
                TeamDecisionView(api: api, plan: plan, item: item)
            }
        }
    }

    private var sheetActions: HikingPlanningActions {
        var actions = planning
        actions.signInForDraft = {
            continueDraft = true
            panel = nil
        }
        return actions
    }

    private var createdTeamVersions: [String] {
        (createdPlans ?? []).map { "\($0.id):\($0.revision)" }
    }

    private func refreshTeams() async {
        if createdPlans != nil {
            NotificationCenter.default.post(name: .createdTeamsChanged, object: nil)
        }
        await load()
    }

    private func reload() { refresh = UUID() }

    private func detail(_ plan: HikingPlan) -> some View {
        HikingPlanDetailView(api: api, planID: plan.id, onStart: planning.start, onSignIn: planning.signIn)
    }

    private var links: some View {
        VStack(spacing: 0) {
            NavigationLink {
                HikingPlanDiscoveryView(api: api)
            } label: { link(L10n.ui("找同行"), "magnifyingglass") }
            if api.accountID != nil {
                Button { panel = .join } label: { link(L10n.ui("加入队伍"), "qrcode.viewfinder") }
                NavigationLink {
                    HikingMyPlansView(api: api, onStart: planning.start, onSignIn: planning.signIn)
                } label: { link(L10n.ui("我的计划"), "calendar") }
            } else {
                Button(action: planning.signIn) { link(L10n.ui("登录查看我的队伍"), "person.crop.circle") }
            }
        }.buttonStyle(.plain)
    }

    private func link(_ title: String, _ symbol: String) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
            }.padding(.vertical, 16)
        }.contentShape(Rectangle())
    }

    private var discover: some View {
        VStack(alignment: .leading, spacing: 16) {
            Menu {
                Picker(L10n.ui("出发时间"), selection: $weekend) {
                    Text(L10n.ui("最近出发")).tag(false)
                    Text(L10n.ui("本周末")).tag(true)
                }
            } label: {
                HStack { Text(weekend ? L10n.ui("本周末") : L10n.ui("最近出发")); Image(systemName: "chevron.down").font(.caption.bold()) }
                    .font(.headline).frame(minHeight: 44)
            }
            if let first = suggestions.first {
                NavigationLink {
                    detail(first)
                } label: {
                    VStack(alignment: .leading, spacing: 12) {
                        TeamLandscape()
                        Text(first.displayTitle).font(.title.bold())
                        summary(first)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                ForEach(suggestions.dropFirst()) { other in
                    NavigationLink { detail(other) } label: { row(other) }.buttonStyle(.plain)
                }
            } else {
                TeamLandscape()
                Text(weekend ? L10n.ui("本周末暂无招募") : L10n.ui("暂时没有招募中的队伍")).font(.title2.bold())
                Button(weekend ? L10n.ui("查看最近出发") : L10n.ui("发起队伍")) {
                    if weekend { weekend = false } else { panel = .create }
                }.buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
    }

    private func row(_ plan: HikingPlan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider().padding(.bottom, 6)
            HStack {
                Text(plan.displayTitle).font(.headline)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
            }
            summary(plan)
        }.contentShape(Rectangle())
    }

    private func summary(_ plan: HikingPlan) -> some View {
        HStack {
            if let date = plan.startsAt { Text(HikingPlanTimeZone.dateLabel(date, timeZone: plan.timeZone)) }
            Spacer()
            if plan.applicationStatus == "pending" { Text(L10n.ui("待审核")) }
            else if plan.applicationStatus == "reconfirm" { Text(L10n.ui("待确认")) }
            else if plan.homeAttention == "route_unavailable" { Text(L10n.ui("线路变更")) }
            else if plan.id == activeID { Text(L10n.ui("徒步中")) }
            else if plan.applicationStatus == "accepted" { Text(L10n.ui("已加入")) }
            else if plan.role == "organizer" { Text(L10n.ui("我发起的")) }
            else if let seats = plan.seatsRemaining { Text(L10n.ui("余 {1} 位", "\(seats)")) }
        }.font(.subheadline).foregroundStyle(.secondary)
    }

    private func current(_ plan: HikingPlan) -> some View {
        let snapshot = team.team.flatMap { $0.id == plan.id ? $0 : nil }
        let pending = plan.applicationStatus == "pending"
        let changed = plan.applicationStatus == "reconfirm" || plan.homeAttention == "route_unavailable"
        let date = plan.meetAt ?? plan.startsAt
        let live = activeID == plan.id
        return VStack(alignment: .leading, spacing: 14) {
            NavigationLink {
                detail(plan)
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    if let date {
                        Text(date, format: .dateTime.month().day().weekday(.wide))
                            .foregroundStyle(.secondary)
                    }
                    if live || pending || changed {
                        Text(live ? L10n.ui("徒步中") : pending ? L10n.ui("报名待审核") : L10n.ui("行程有变更")).font(.largeTitle.bold())
                    } else if let date {
                        HStack(alignment: .firstTextBaseline) {
                            Text(date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Locale(identifier: "en_GB"), timeZone: plan.timeZone)))
                                .font(.system(size: 64, weight: .semibold, design: .rounded))
                            Text(plan.meetAt == nil ? L10n.ui("出发") : L10n.ui("集合")).font(.title2.bold())
                        }.minimumScaleFactor(0.65).lineLimit(1)
                    }
                    HStack {
                        Text(plan.displayTitle).font(.title2.weight(.semibold))
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
                    }
                    if !pending && !changed && !live {
                        Text(plan.lifecycle == "confirmed" ? L10n.ui("已成行") :
                             (plan.allowedActions.contains("confirm") ? L10n.ui("人数已达标，待确认成行") : L10n.ui("等待成行")))
                            .foregroundStyle(.secondary)
                    }
                    TeamLandscape(people: snapshot?.members.count ?? 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if let snapshot {
                members(snapshot)
                if let request, request.planId == plan.id {
                    Button { review = request } label: {
                        link((request.user?.displayName ?? L10n.ui("新队友")) + L10n.ui(" 申请加入"), "person.badge.plus")
                    }
                }
            }
            if let confirmError { Text(confirmError).font(.footnote).foregroundStyle(.red) }
            Group {
                if live {
                    Button(action: openRecording) { primary(L10n.ui("返回徒步地图"), "map.fill") }
                } else if plan.role == "organizer", plan.lifecycle == "scheduled",
                          !changed, plan.allowedActions.contains("confirm") {
                    Button { Task { await confirmTeam(plan) } } label: {
                        primary(confirming ? L10n.ui("正在确认…") : L10n.ui("确认成行"), "checkmark.seal")
                    }
                    .disabled(confirming)
                    .accessibilityIdentifier("teams.confirm")
                } else if let snapshot, !changed, plan.lifecycle == "confirmed",
                          let start = plan.startsAt, start <= Date.now {
                    NavigationLink {
                        HikingChatConversation(roomID: snapshot.roomId, startOnTeamMap: true)
                    } label: { primary(L10n.ui("查看队友"), "map.fill") }
                } else if let coordinate = meeting?.coordinate, plan.lifecycle == "confirmed",
                          !changed, let date, date.timeIntervalSinceNow < 86400 {
                    Button {
                        let item = MKMapItem(location: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude), address: nil)
                        item.name = meeting?.address ?? plan.displayTitle
                        if !item.openInMaps(launchOptions: [
                            MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDefault
                        ]) {
                            feedback.error(L10n.ui("无法打开地图"), source: "teams.navigation")
                        }
                    } label: { primary(L10n.ui("导航到集合点"), "location.fill") }
                } else {
                    NavigationLink { detail(plan) } label: {
                        primary(pending ? L10n.ui("查看申请") : changed ? L10n.ui("查看变更") : L10n.ui("查看计划"), "calendar")
                    }
                }
            }.buttonStyle(.glassProminent).controlSize(.large)
        }.environment(\.timeZone, plan.timeZone)
    }

    private func confirmTeam(_ plan: HikingPlan) async {
        guard !confirming, plans.first?.id == plan.id else { return }
        confirming = true
        defer { confirming = false }
        confirmError = nil
        let operation = "\(plan.id)-\(plan.revision)"
        let key = confirmationKeys[operation] ?? UUID().uuidString
        confirmationKeys[operation] = key
        do {
            try await api.changePlanState(plan.id, action: "confirm", revision: plan.revision, reason: nil, key: key)
            confirmationKeys.removeValue(forKey: operation)
            reload()
        } catch {
            if plans.first?.id == plan.id { confirmError = HikingPlanMemberLabels.message(error) }
            if case DestinationAPIError.http(409, _) = error { reload() }
        }
    }

    private func primary(_ title: String, _ icon: String) -> some View {
        Label(title, systemImage: icon).font(.headline).frame(maxWidth: .infinity, minHeight: 32)
    }

    private func members(_ info: PlanLiveSnapshot) -> some View {
        HStack {
            Button { panel = .details } label: {
                HStack {
                    HStack(spacing: -10) {
                        ForEach(info.members.prefix(4)) { member in
                            Image(systemName: "person.fill").foregroundStyle(.secondary)
                                .frame(width: 36, height: 36).background(.quaternary)
                                .overlay { AvatarPhoto(url: member.avatarUrl) }.clipShape(Circle())
                                .overlay(Circle().stroke(Color(uiColor: .systemBackground), lineWidth: 2))
                        }
                    }.accessibilityHidden(true)
                    Text(L10n.ui("{1} 人同行", "\(info.members.count)")).font(.headline)
                }
            }.buttonStyle(.plain)
            Spacer()
            if info.isLeader {
                Button(L10n.ui("邀请队友"), systemImage: "person.badge.plus") { panel = .invite }
                    .labelStyle(.iconOnly).buttonStyle(.glass).buttonBorderShape(.circle)
            }
            NavigationLink {
                HikingChatConversation(roomID: info.roomId)
            } label: { Label(L10n.ui("队伍聊天"), systemImage: "bubble.left").labelStyle(.iconOnly) }
                .buttonStyle(.glass).buttonBorderShape(.circle)
        }.padding(.bottom, 8)
    }

    private func load() async {
        let token = UUID()
        generation = token
        team.bind(runtime, recording: false)
        defer { if generation == token { loading = false } }
        do {
            let mine: [HikingPlan]
            if let createdPlans { mine = createdPlans }
            else { mine = api.accountID == nil ? [] : try await api.homePlans().items }
            guard generation == token, !Task.isCancelled else { return }
            var upcoming = TeamSchedule.upcoming(mine, recordingID: activeID, now: .now)
            if let selectedPlanID, let index = upcoming.firstIndex(where: { $0.id == selectedPlanID }) {
                let selected = upcoming.remove(at: index)
                upcoming.insert(selected, at: 0)
            } else {
                selectedPlanID = nil
            }
            if plans.first?.id != upcoming.first?.id || upcoming.first?.lifecycle == "confirmed" { confirmError = nil }
            plans = upcoming
            meeting = nil
            request = nil
            failed = false
            guard let first = upcoming.first else {
                team.close(onlyCurrent: true)
                let page = try await api.plans(TeamSchedule.filters(weekend: weekend, now: .now), limit: 5)
                guard generation == token, !Task.isCancelled else { return }
                suggestions = page.items.filter { $0.visibility == "public" && ($0.seatsRemaining ?? 0) > 0 }
                return
            }
            guard first.role == "organizer" || first.applicationStatus == "accepted" else {
                team.close(onlyCurrent: true)
                return
            }
            let snapshot = try? await team.fetch(planID: first.id)
            guard generation == token, !Task.isCancelled else { return }
            if let snapshot { team.enter(snapshot) } else { team.close(onlyCurrent: true) }
            if inviteAfterPublish == first.id, first.visibility == "invite",
               let snapshot, snapshot.isLeader, panel == nil {
                inviteAfterPublish = nil
                panel = .invite
            }
            if first.allowedActions.contains("briefing"), first.lifecycle == "confirmed",
               let date = first.meetAt ?? first.startsAt, date.timeIntervalSinceNow < 86400 {
                let briefing = try? await api.planBriefing(first.id)
                guard generation == token, !Task.isCancelled else { return }
                if briefing?.itineraryRevision == first.itineraryRevision { meeting = briefing?.meeting }
            }
            if first.role == "organizer", snapshot?.requests.isEmpty == false {
                let page = try? await api.planApplications(first.id, status: "pending", cursor: nil)
                guard generation == token, !Task.isCancelled else { return }
                request = page?.items.first
            }
        } catch {
            if generation == token && !Task.isCancelled { failed = true }
        }
    }
}

struct TeamDecisionView: View {
    let api: DestinationAPI
    let plan: HikingPlan
    let item: HikingPlanApplication
    @Environment(\.dismiss) private var dismiss
    @State private var sending = false
    @State private var problem: String?
    @State private var rejecting = false
    @State private var approveKey = UUID()
    @State private var rejectKey = UUID()

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "person.crop.circle.fill").font(.system(size: 64)).foregroundStyle(.secondary)
                Text((item.user?.displayName ?? L10n.ui("新队友")) + L10n.ui(" 申请加入")).font(.title2.bold())
                Text(plan.displayTitle).font(.headline)
                if let seats = item.seatsRemaining ?? plan.seatsRemaining { Text(L10n.ui("还剩 {1} 个名额", "\(seats)")).foregroundStyle(.secondary) }
                if let note = item.note, !note.isEmpty { Text(note).frame(maxWidth: .infinity, alignment: .leading) }
                if let problem { Text(problem).foregroundStyle(.red) }
                if item.allowedActions?.contains("approve") == true {
                    Button { Task { await decide("approve") } } label: {
                        Text(L10n.ui("同意加入")).frame(maxWidth: .infinity)
                    }.buttonStyle(.glassProminent).controlSize(.large)
                } else {
                    Text(L10n.ui("当前无法通过，请在计划详情中核对报名和名额。")).font(.footnote)
                }
                if item.allowedActions?.contains("reject") == true {
                    Button(L10n.ui("拒绝"), role: .destructive) { rejecting = true }
                }
                if sending { ProgressView() }
            }.padding(28).disabled(sending)
        }
        .tint(.hikingPine)
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .interactiveDismissDisabled(sending)
        .confirmationDialog(L10n.ui("拒绝这次申请？"), isPresented: $rejecting, titleVisibility: .visible) {
            Button(L10n.ui("确认拒绝"), role: .destructive) { Task { await decide("reject") } }
        }
    }

    private func decide(_ action: String) async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        do {
            try await api.decidePlanApplication(plan.id, applicationID: item.id, decision: action,
                revision: item.revision ?? plan.revision, reason: nil,
                key: (action == "approve" ? approveKey : rejectKey).uuidString)
            dismiss()
        } catch DestinationAPIError.http(409, _) {
            problem = L10n.ui("报名信息有变，请关闭后重新查看。")
        } catch { problem = HikingPlanMemberLabels.message(error) }
    }
}
