import SwiftUI
import MapKit

struct HikingPlanDetailView: View {
    let api: DestinationAPI
    let planID: String
    let onStart: (String, String?, HikingPublishedRoute?) -> Void
    let onSignIn: () -> Void
    var cancellationNoticeID: String?

    @Environment(\.hikingPlanningActions) private var planning
    @State private var plan: HikingPlan?
    @State private var application: HikingPlanApplication?
    @State private var offlineBriefing: HikingPlanBriefingCache.Entry?
    @State private var loading = true
    @State private var sending = false
    @State private var offerNotifications = false
    @State private var unavailable: String?
    @State private var actionError: String?
    @State private var showingApplication = false
    @State private var showingExit = false
    @State private var showingReconfirm = false
    @State private var showingReport = false
    @State private var showingBlock = false
    @State private var requestKeys: [String: String] = [:]

    private var cache: HikingPlanBriefingCache? {
        api.accountID.map { HikingPlanBriefingCache(server: api.baseURL, accountID: $0) }
    }

    var body: some View {
        Group {
            if let plan {
                details(plan)
            } else if let offlineBriefing {
                List {
                    Section {
                        Label("离线行前卡", systemImage: "wifi.slash")
                        Text("保存于 " + offlineBriefing.savedAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        NavigationLink("打开已保存的行前卡") {
                            HikingPlanBriefingView(api: api, planID: planID, title: offlineBriefing.title,
                                                  route: nil, startAllowed: false, onStart: onStart)
                        }
                        Button("重新加载") { Task { await load() } }
                    }
                }
            } else if loading {
                ProgressView("加载行程")
            } else {
                ContentUnavailableView {
                    Label("暂时无法查看行程", systemImage: "calendar.badge.exclamationmark")
                } description: {
                    Text(unavailable ?? "该计划可能已取消或失效。")
                } actions: {
                    Button("重试") { Task { await load() } }
                    if api.accountID == nil { Button("登录", action: onSignIn) }
                }
            }
        }
        .tint(HikingHomeColor.ink)
        .noticeGuide(isPresented: $offerNotifications)
        .navigationTitle("同行详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.visible, for: .navigationBar)
        .task(id: api.accountID) {
            plan = nil
            application = nil
            offlineBriefing = nil
            requestKeys = [:]
            await load()
        }
        .refreshable { await load() }
        .sheet(isPresented: $showingApplication) {
            if let plan {
                HikingPlanApplicationForm(api: api, plan: plan, refreshing: plan.allowedActions.contains("refresh")) {
                    await load()
                }
            }
        }
        .sheet(isPresented: $showingReport) {
            if let plan {
                HikingPlanReportForm(api: api, planID: plan.id)
            }
        }
        .confirmationDialog("退出这个行程？", isPresented: $showingExit, titleVisibility: .visible) {
            if plan?.applicationStatus == "accepted", let start = plan?.startsAt, start > Date() {
                Button("退出并保留匿名单人登记") { Task { await updateApplication("withdraw", keepSolo: true) } }
            }
            Button("确认退出", role: .destructive) { Task { await updateApplication("withdraw") } }
            Button("继续查看", role: .cancel) {}
        }
        .confirmationDialog("确认变更后的行程？", isPresented: $showingReconfirm, titleVisibility: .visible) {
            Button("接受新安排") { Task { await updateApplication("reconfirm", decision: "accept") } }
            Button("退出行程", role: .destructive) { Task { await updateApplication("reconfirm", decision: "decline") } }
            Button("稍后决定", role: .cancel) {}
        }
        .confirmationDialog("屏蔽发起人？", isPresented: $showingBlock, titleVisibility: .visible) {
            Button("确认屏蔽", role: .destructive) { Task { await blockOrganizer() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("屏蔽后将无法与对方发起新的招募交互。")
        }
    }

    private func details(_ plan: HikingPlan) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    TeamLandscape()
                    Text(plan.displayTitle).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    if let date = plan.startsAt {
                        Text(HikingPlanTimeZone.dateLabel(date, timeZone: plan.timeZone) + " 出发")
                            .foregroundStyle(.secondary)
                    }
                    if let route = plan.route {
                        HStack(alignment: .top) {
                            metric("距离", String(format: "%.1f km", route.distanceM / 1000))
                            if let ascent = route.ascentM { metric("爬升", "\(Int(ascent)) m") }
                            metric("难度", route.difficultyTitle)
                        }.padding(.vertical, 6)
                    }
                    Divider()
                    if let name = plan.destinationName { Label(name, systemImage: "mappin") }
                    if let organizer = plan.organizer {
                        Label(organizer.displayName + " 发起", systemImage: "person.crop.circle")
                    }
                    if let seats = plan.seatsRemaining, let max = plan.maxPeople, plan.visibility != "private" {
                        Label("上限 \(max) 人 · 余 \(seats) 位", systemImage: "person.2")
                    }
                    Text(plan.statusLabel).font(.subheadline.weight(.medium)).foregroundStyle(Color.hikingPine)
                    if plan.role != "organizer" && plan.applicationStatus != "accepted" && plan.visibility != "private" {
                        Label("具体集合点仅队伍成员可见", systemImage: "lock")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }.listRowBackground(Color.clear)
            }
            if (plan.role == "organizer" || plan.applicationStatus == "accepted"),
               plan.lifecycle != "draft", (plan.maxPeople ?? 2) > 1 {
                Section {
                    HikingChatEntry(planID: plan.id)
                    if let id = plan.destinationId {
                        if let date = plan.startsAt, OutingClock.calendar.isDateInToday(date) {
                            HikingChatEntry(destinationID: id)
                        }
                    }
                }
            }
            if let intro = plan.intro, !intro.isEmpty {
                Section("行程介绍") { Text(intro) }
            }
            if let reason = plan.cancelReason, !reason.isEmpty {
                Section { LabeledContent("取消原因", value: reason) }
            }
            itinerary(plan)
            preparation(plan)
            participantStatus(plan)
            actions(plan)
            if let actionError {
                Section { Text(actionError).foregroundStyle(.red) }
            }
            if api.accountID != nil, plan.role != "organizer", plan.lifecycle != "draft" {
                Section {
                    Button("举报计划", systemImage: "flag") { showingReport = true }
                    if plan.organizer != nil {
                        Button("屏蔽发起人", systemImage: "person.crop.circle.badge.xmark") { showingBlock = true }
                    }
                }
                .disabled(sending)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color(uiColor: .systemBackground))
        .safeAreaInset(edge: .bottom, spacing: 0) { primaryAction(plan) }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func itinerary(_ plan: HikingPlan) -> some View {
        Group {
            if plan.displayRouteTitle != nil || plan.routeVersionId != nil {
                Section("徒步线路") { routeCard(plan) }
            }
            Section("集合与出发") {
                PlanAlarmOption(id:planID).task { await NoticeHub.shared.current?.reschedule() }
                scheduleRow("集合", icon: "person.2", value: HikingPlanMemberLabels.schedule(plan.meetAt, in: plan.timezone))
                scheduleRow("出发", icon: "figure.hiking", value: HikingPlanMemberLabels.schedule(plan.startsAt, in: plan.timezone))
                if let ends = plan.endsEta {
                    scheduleRow("预计结束", icon: "flag.checkered", value: HikingPlanMemberLabels.schedule(ends, in: plan.timezone))
                }
                if let area = plan.publicMeetArea, !area.isEmpty {
                    scheduleRow("集合区域", icon: "mappin", value: area)
                }
                if let signup = plan.signupEndsAt, plan.visibility != "private" {
                    scheduleRow("报名截止", icon: "calendar.badge.clock", value: HikingPlanMemberLabels.schedule(signup, in: plan.timezone))
                }
                if let timezone = plan.timezone {
                    LabeledContent("行程时区", value: timezone).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func scheduleRow(_ label: String, icon: String, value: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(HikingHomeColor.ink)
                .frame(width: 36, height: 36)
                .background(HikingHomeColor.moss, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.body.weight(.medium))
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func routeCard(_ plan: HikingPlan) -> some View {
        if let route = plan.route, plan.routeAvailable != false {
            NavigationLink {
                HikingPublishedRouteView(api: api, initial: route, selectRoute: nil)
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    if let geometry = route.geometry {
                        HikingPlanRouteMap(geometry: geometry, waypoints: route.waypoints ?? [])
                    }
                    Text(route.title).font(.headline)
                    Text("第 \(route.versionNo) 版 · " + route.difficultyTitle + " · " +
                         (route.distanceM / 1_000).formatted(.number.precision(.fractionLength(1))) + " km")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } else if let title = plan.routeTitle, !title.isEmpty {
            LabeledContent("线路", value: title)
        }
        if plan.routeAvailable == false, plan.routeVersionId != nil {
            Label("线路版本已不可用，等待发起人调整。", systemImage: "exclamationmark.circle")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func preparation(_ plan: HikingPlan) -> some View {
        let details = [
            ("报名要求", plan.requirements),
            ("装备准备", plan.equipment),
            ("交通准备", plan.transportNote),
            ("取消安排", plan.cancellationNote),
            ("费用预算", estimate(plan)),
        ].compactMap { title, text in
            text.flatMap { $0.isEmpty ? nil : (title, $0) }
        }
        if !details.isEmpty {
            Section("行前准备") {
                ForEach(details, id: \.0) { detail in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(detail.0).font(.headline)
                        Text(detail.1).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder private func participantStatus(_ plan: HikingPlan) -> some View {
        if let status = application?.status ?? plan.applicationStatus {
            Section("我的报名") {
                Text(HikingPlanMemberLabels.participation(status))
                if let note = application?.note, !note.isEmpty { Text(note).foregroundStyle(.secondary) }
                if let due = HikingPlanMemberLabels.date(application?.reconfirmDueAt) {
                    LabeledContent("重新确认截止", value: HikingPlanMemberLabels.schedule(due, in: plan.timezone))
                }
            }
        }
    }

    @ViewBuilder private func actions(_ plan: HikingPlan) -> some View {
        Section {
            if plan.allowedActions.contains("edit"), plan.allowedActions.contains("manage") {
                NavigationLink(plan.lifecycle == "draft" ? "继续编辑草稿" : "修改行程") {
                    HikingPlanEditorView(api: api, editing: plan)
                }
            }
            if plan.allowedActions.contains("briefing"),
               plan.allowedActions.contains("manage") || plan.allowedActions.contains("reconfirm") {
                NavigationLink(plan.allowedActions.contains("reconfirm") ? "核对变更后的行程" : "查看行前卡") {
                    HikingPlanBriefingView(
                        api: api, planID: plan.id, title: plan.title, route: plan.route,
                        startAllowed: plan.canStartPersonalRecording,
                        expectedItineraryRevision: plan.itineraryRevision, onStart: onStart
                    )
                }
            }
            if plan.allowedActions.contains("withdraw") {
                Button(plan.applicationStatus == "pending" ? "撤回报名" : "退出行程", role: .destructive) {
                    showingExit = true
                }
                    .disabled(sending)
            }
        }
    }

    private func primaryAction(_ plan: HikingPlan) -> some View {
        Group {
            if plan.allowedActions.contains("apply") {
                Button {
                    if api.accountID == nil { planning.signInForPlan(plan.id) }
                    else { showingApplication = true }
                } label: {
                    footerLabel(api.accountID == nil ? "登录后报名" : "申请加入", icon: "person.badge.plus")
                }
                .accessibilityIdentifier("hiking.plan.apply")
            } else if plan.allowedActions.contains("refresh") {
                Button { showingApplication = true } label: {
                    footerLabel("按新安排更新报名", icon: "arrow.clockwise")
                }
            } else if plan.allowedActions.contains("reconfirm") {
                Button { showingReconfirm = true } label: {
                    footerLabel("重新确认行程", icon: "checkmark.circle")
                }
                .disabled(sending)
            } else if plan.allowedActions.contains("manage") {
                NavigationLink {
                    HikingPlanOrganizerView(api: api, initial: plan)
                } label: { footerLabel("管理报名与队伍", icon: "person.2") }
            } else if plan.allowedActions.contains("briefing") {
                NavigationLink {
                    HikingPlanBriefingView(api: api, planID: plan.id, title: plan.title, route: plan.route,
                                           startAllowed: plan.canStartPersonalRecording,
                                           expectedItineraryRevision: plan.itineraryRevision, onStart: onStart)
                } label: { footerLabel("查看行前卡", icon: "map") }
            } else if plan.allowedActions.contains("edit") {
                NavigationLink {
                    HikingPlanEditorView(api: api, editing: plan)
                } label: { footerLabel(plan.lifecycle == "draft" ? "继续编辑草稿" : "修改行程", icon: "pencil") }
            } else if let status = application?.status ?? plan.applicationStatus {
                let pending = status == "pending"
                Label(pending ? "已报名 · 等待发起人审核" : "我的报名 · " + HikingPlanMemberLabels.participation(status),
                      systemImage: pending ? "clock" : "person.crop.circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(HikingHomeColor.ink)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .padding(.horizontal, 20)
                    .background(.bar)
                    .accessibilityIdentifier("hiking.plan.participationStatus")
            }
        }
        .buttonStyle(.plain)
    }

    private func footerLabel(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.headline)
            .foregroundStyle(HikingHomeColor.cream)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(HikingHomeColor.pine, in: Capsule())
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .background(.bar)
    }

    private func load() async {
        loading = true
        unavailable = nil
        offlineBriefing = nil
        defer { loading = false }
        do {
            let latest = try await api.plan(planID)
            try Task.checkCancellation()
            plan = latest
            if latest.lifecycle == "confirmed",latest.role == "organizer" || latest.applicationStatus == "accepted",
               let service = NoticeHub.shared.current, service.account == api.accountID {
                if service.permission == "unknown" { await service.inspectPermission() }
                let key = "notice.prompted."+service.scope
                if service.permission == "notDetermined", !UserDefaults.standard.bool(forKey:key),!Task.isCancelled {
                    UserDefaults.standard.set(true,forKey:key)
                    offerNotifications = true
                }
            }
            application = nil
            if !latest.allowedActions.contains("briefing") {
                cache?.remove(planID)
            } else if let stored = cache?.load(planID),
                      stored.briefing.itineraryRevision != latest.itineraryRevision
                          || (stored.startAllowed && !latest.canStartPersonalRecording) {
                cache?.remove(planID)
            }
            if latest.applicationStatus != nil, api.accountID != nil, latest.role != "organizer" {
                application = try? await api.planApplication(planID)
            }
            if latest.lifecycle == "cancelled", let cancellationNoticeID, !Task.isCancelled {
                try? await api.readPlanNotice(cancellationNoticeID, key: UUID().uuidString)
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            plan = nil
            application = nil
            if HikingPlanMemberLabels.canUseOfflineAfter(error) { offlineBriefing = cache?.load(planID) }
            if case let DestinationAPIError.http(status, _) = error, [401, 403, 404].contains(status) {
                cache?.remove(planID)
            }
            unavailable = HikingPlanMemberLabels.message(error)
        }
    }

    private func updateApplication(_ action: String, decision: String? = nil, keepSolo: Bool? = nil) async {
        guard let plan, !sending else { return }
        sending = true
        actionError = nil
        defer { sending = false }
        let operation = "\(keepSolo == true)-\(action)-\(plan.itineraryRevision)-\(decision ?? "")"
        let key = requestKeys[operation] ?? UUID().uuidString
        requestKeys[operation] = key
        do {
            try await api.changePlanApplication(planID, action: action, itineraryRevision: plan.itineraryRevision,
                                                decision: decision, keepSolo: keepSolo, key: key)
            requestKeys.removeValue(forKey: operation)
            if action == "withdraw" || decision == "decline" { cache?.remove(planID) }
            await load()
            await NoticeHub.shared.current?.reschedule(force:true)
        } catch {
            if case DestinationAPIError.http(409, _) = error { await load() }
            actionError = HikingPlanMemberLabels.message(error)
        }
    }

    private func blockOrganizer() async {
        guard let id = plan?.organizer?.id, !sending else { return }
        sending = true
        actionError = nil
        defer { sending = false }
        let operation = "block-\(id)"
        let key = requestKeys[operation] ?? UUID().uuidString
        requestKeys[operation] = key
        do {
            try await api.blockPlanOrganizer(id, key: key)
            requestKeys.removeValue(forKey: operation)
            await load()
            actionError = "已屏蔽该发起人。"
        } catch {
            actionError = HikingPlanMemberLabels.message(error)
        }
    }

    private func estimate(_ plan: HikingPlan) -> String? {
        guard let currency = plan.currency, let low = plan.costLowMinor, let high = plan.costHighMinor else {
            return nil
        }
        let style = Decimal.FormatStyle.Currency(code: currency)
        let lower = (Decimal(low) / 100).formatted(style)
        let upper = (Decimal(high) / 100).formatted(style)
        return low == high ? lower : "\(lower) 至 \(upper)"
    }
}


private struct HikingPlanRouteMap: View {
    let geometry: HikingGeometry
    let waypoints: [HikingOfflineWaypoints.Waypoint]

    var body: some View {
        let segments = HikingCoordinates.project(geometry.lines).filter { $0.count >= 2 }
        let points = waypoints.filter { $0.location != nil }
        Map(interactionModes: []) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                MapPolyline(coordinates: segment)
                    .stroke(HikingHomeColor.pine, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            }
            ForEach(Array(points.enumerated()), id: \.element.id) { index, waypoint in
                if let location = waypoint.location {
                    Annotation(waypoint.name, coordinate: HikingCoordinates.mapPoint(location)) {
                        Text(String(index + 1))
                            .font(.caption2.monospacedDigit().bold())
                            .foregroundStyle(HikingHomeColor.cream)
                            .frame(minWidth: 22, minHeight: 22)
                            .background(HikingHomeColor.pine, in: Circle())
                            .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                    }
                    .annotationTitles(.hidden)
                }
            }
            if points.isEmpty, let start = segments.first?.first {
                Marker("起点", systemImage: "figure.hiking", coordinate: start).tint(HikingHomeColor.pine)
            }
        }
        .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll))
        .frame(height: 165)
        .clipShape(.rect(cornerRadius: 14))
        .allowsHitTesting(false)
        .accessibilityLabel(points.isEmpty ? "线路轨迹预览" : "线路轨迹和 \(points.count) 个航点")
    }
}

struct HikingPlanTripHeading: View {
    let icon: String
    let eyebrow: String
    let title: String
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(eyebrow, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(HikingHomeColor.cream.opacity(0.88))
            Text(title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            if let detail, !detail.isEmpty {
                Text(detail).font(.subheadline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(HikingHomeColor.cream)
        .padding(.vertical, 7)
        .listRowBackground(HikingHomeColor.pine)
        .accessibilityElement(children: .combine)
    }
}
