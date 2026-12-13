import SwiftUI

struct HikingHomeView: View {
    @ObservedObject var recording: HikingRecordingSession
    let destinationAPI: DestinationAPI
    let selectPublishedRoute: (HikingPublishedRoute) -> Void
    let openRecording: () -> Void
    let session: UserSession?
    var offlineAccountID: Int64?
    let onAccountEntryTap: () -> Void
    @Environment(\.hikingPlanningActions) private var planning
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage("HikingHome.region") private var region = ""
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var regions: [HikingRegion] = []
    @State private var regionsError = false
    @State private var destinations = HikingHomeFeed<HikingDestination>()
    @State private var routes = HikingHomeFeed<HikingPublishedRoute>()
    @State private var publicPlans = HikingHomeFeed<HikingPlan>()
    @State private var personalPlans: HikingHomePlanCache.Entry?
    @State private var personalScope: Int64?
    @State private var personalRequest: UUID?
    @State private var personalError = false
    @State private var localDraft: HikingPlanDraft?
    @State private var localDraftScope: String?
    @State private var downloadedRoute: HikingDownloadedRoute?
    @State private var appearance = 0
    @State private var personalRetry = 0
    @State private var showsRegions = false

    private var hasActiveRecording: Bool { recording.canResume && recording.canShowActiveActivity }
    private var draftScope: String { planning.api?.accountID.map(String.init) ?? "device" }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                VStack(spacing: 16) {
                    header
                    search
                }
                itinerary
                planShortcuts
                if !hasActiveRecording { discoveryHero }
                shortcuts
                destinationSection
                companionSection
                routeSection
                routeLibrary
                if let downloadedRoute { offlineSummary(downloadedRoute) }
                if let record = recording.records.first { recentActivity(record) }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 22)
            .frame(maxWidth: 740)
            .frame(maxWidth: .infinity)
        }
        .background(HikingHomeColor.paper.ignoresSafeArea())
        .toolbarVisibility(.hidden, for: .navigationBar)
        .refreshable { await refresh() }
        .onAppear { appearance += 1 }
        .task(id: HomeRefresh(region: region, accountID: personalReadAccount,
                              signedIn: planning.api?.accountID != nil, active: scenePhase == .active,
                              appearance: appearance, personalRetry: personalRetry)) {
            if scenePhase == .active { await refresh() }
        }
        .task { await loadRegions() }
        .sheet(isPresented: $showsRegions) { regionPicker }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("Hiking")
                .font(.system(.largeTitle, design: .serif, weight: .bold))
                .foregroundStyle(HikingHomeColor.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 6)
            Button { showsRegions = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "location")
                    Text(region.isEmpty ? "全部地区" : regionName(region))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                }
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                .contentShape(.rect)
                .foregroundStyle(HikingHomeColor.ink)
                .background(HikingHomeColor.surface, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("选择地区")
            .accessibilityValue(region.isEmpty ? "全部地区" : regionName(region))
            .accessibilityIdentifier("hiking.home.region")
            Button(action: onAccountEntryTap) {
                Image(systemName: session?.isDeviceAccount == false ? "person.crop.circle.fill" : "person.crop.circle")
                    .font(.system(size: 24))
                    .frame(width: 44, height: 44)
                    .foregroundStyle(HikingHomeColor.ink)
                    .background(HikingHomeColor.surface, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("账户")
            .accessibilityIdentifier("hiking.home.account")
        }
    }

    private var search: some View {
        NavigationLink {
            discover(startSearching: true)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").fontWeight(.semibold)
                Text("搜索目的地或线路")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
            }
            .font(.subheadline)
            .foregroundStyle(HikingHomeColor.muted)
            .padding(.horizontal, 15)
            .frame(minHeight: 51)
            .background(HikingHomeColor.surface, in: RoundedRectangle(cornerRadius: 15))
            .overlay {
                RoundedRectangle(cornerRadius: 15)
                    .strokeBorder(HikingHomeColor.border)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("hiking.home.search")
    }

    private var discoveryHero: some View {
        NavigationLink {
            discover()
        } label: {
            HikingHomeHero()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("探索徒步线路")
        .accessibilityIdentifier("hiking.home.explore")
    }

    private var currentActivity: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(recording.phase == .paused ? recording.pauseReason?.title ?? "徒步已暂停" : "正在记录徒步",
                  systemImage: recording.phase == .paused ? "pause.circle.fill" : "record.circle")
                .font(.title2.bold())
            TimelineView(.periodic(from: .now, by: 15)) { _ in
                Text("\(duration(recording.seconds)) · \(recording.distanceMeters / 1_000, format: .number.precision(.fractionLength(2))) km · ↑ \(Int(recording.ascentMeters)) m")
                    .font(.subheadline.monospacedDigit()).foregroundStyle(HikingHomeColor.cream)
            }
            HStack(spacing: 18) {
                if recording.phase == .paused {
                    Button("继续记录") {
                        recording.resume()
                        openRecording()
                    }.accessibilityIdentifier("hiking.home.resume")
                }
                Button(action: openRecording) {
                    Label(recording.phase == .paused ? "查看活动" : "返回录制地图", systemImage: "arrow.right")
                }.accessibilityIdentifier("hiking.home.continue")
            }.font(.subheadline.bold()).buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .leading)
        .padding(20)
        .foregroundStyle(.white)
        .background(HikingHomeColor.pine, in: RoundedRectangle(cornerRadius: 22))
    }

    private var shortcuts: some View {
        let layout = dynamicType.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            if !hasActiveRecording {
                Button(action: openRecording) {
                    actionRow("记录徒步", symbol: "figure.hiking")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("hiking.home.record")
            }
            NavigationLink {
                history
            } label: {
                actionRow("活动历史", symbol: "clock.arrow.circlepath")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hiking.home.history")
        }
    }

    private func actionRow(_ title: String, symbol: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.headline)
                .frame(width: 35, height: 35)
                .background(HikingHomeColor.moss, in: Circle())
            Text(title)
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(HikingHomeColor.ink)
        .padding(10)
        .frame(minHeight: 59)
        .background(HikingHomeColor.surface, in: RoundedRectangle(cornerRadius: 15))
        .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(HikingHomeColor.border) }
        .contentShape(.rect)
    }

    private var routeLibrary: some View {
        VStack(spacing: 10) {
            NavigationLink {
                HikingSavedRoutesView(api: destinationAPI, selectRoute: selectPublishedRoute)
                    .toolbarVisibility(.visible, for: .navigationBar)
            } label: {
                actionRow("收藏与离线线路", symbol: "arrow.down.to.line")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hiking.home.savedRoutes")

            if session?.isDeviceAccount == false {
                NavigationLink {
                    HikingRoutePublicationView(initialSource: .gpx)
                        .toolbarVisibility(.visible, for: .navigationBar)
                } label: {
                    actionRow("导入 GPX 并发布线路", symbol: "square.and.arrow.up")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("hiking.home.importRoute")
            }
        }
    }

    private var destinationSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeading("目的地") {
                NavigationLink("全部地点") { discover() }
            }
            switch destinations.content(for: region) {
            case .loading:
                loadingRow("正在加载目的地")
            case .failed:
                statusRow("暂时无法加载目的地", symbol: "wifi.exclamationmark") {
                    Button("重试") { Task { await loadDestinations(region) } }
                }
            case .ready(let items, let cacheDate):
                if let cacheDate { cacheLabel(cacheDate) }
                if items.isEmpty {
                    statusRow("这个地区暂无公开目的地", symbol: "mappin.slash") { EmptyView() }
                } else {
                    let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: dynamicType.isAccessibilitySize ? 1 : 2)
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(items) { place in
                            NavigationLink {
                                HikingDestinationDetailView(api: destinationAPI, initial: place, selectRoute: selectPublishedRoute)
                                    .toolbarVisibility(.visible, for: .navigationBar)
                            } label: {
                                HikingHomeDestinationCard(place: place, regionName: regionName(place.regionCode))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("hiking.home.destination.\(place.id)")
                        }
                    }
                }
            }
        }
    }

    private var routeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeading("可探索的线路") {
                EmptyView()
            }
            switch routes.content(for: region) {
            case .loading:
                loadingRow("正在加载线路")
            case .failed:
                statusRow("暂时无法加载线路", symbol: "wifi.exclamationmark") {
                    Button("重试") { Task { await loadRoutes(region) } }
                }
            case .ready(let items, let cacheDate):
                if let cacheDate { cacheLabel(cacheDate) }
                if items.isEmpty {
                    statusRow("这个地区暂无公开线路", symbol: "map") { EmptyView() }
                } else {
                    VStack(spacing: 0) {
                        ForEach(items) { route in
                            if route.id != items.first?.id {
                                Divider().padding(.horizontal, 14)
                            }
                            NavigationLink {
                                HikingPublishedRouteView(api: destinationAPI, initial: route, selectRoute: selectPublishedRoute)
                            } label: {
                                HikingHomeRouteRow(route: route)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("hiking.home.route.\(route.id)")
                        }
                    }
                    .background(HikingHomeColor.surface, in: RoundedRectangle(cornerRadius: 16))
                    .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(HikingHomeColor.border) }
                }
            }
        }
    }

    private func recentActivity(_ record: HikingSavedRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeading("最近活动") {
                NavigationLink("查看历史") { history }
            }
            NavigationLink {
                HikingSavedActivityView(session: recording, record: record, onOpenRecording: openRecording)
                    .toolbarVisibility(.visible, for: .navigationBar)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "figure.hiking")
                        .font(.title3)
                        .frame(width: 47, height: 47)
                        .background(HikingHomeColor.moss, in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(record.activity).font(.headline)
                        Text(record.startedAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(HikingHomeColor.muted)
                        Text("\(record.distanceMeters / 1_000, format: .number.precision(.fractionLength(2))) km · \(duration(record.seconds))")
                            .font(.subheadline.weight(.medium))
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.footnote)
                }
                .foregroundStyle(HikingHomeColor.ink)
                .padding(14)
                .background(HikingHomeColor.surface, in: RoundedRectangle(cornerRadius: 15))
                .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(HikingHomeColor.border) }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hiking.home.recentActivity")
        }
    }

    private func sectionHeading<Trailing: View>(_ title: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.title2.bold())
                .foregroundStyle(HikingHomeColor.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing()
                .font(.footnote.weight(.semibold))
                .foregroundStyle(HikingHomeColor.ink)
        }
    }

    private func loadingRow(_ title: String) -> some View {
        ProgressView(title)
            .font(.subheadline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(13)
            .foregroundStyle(HikingHomeColor.muted)
            .background(HikingHomeColor.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    private func statusRow<Action: View>(_ title: String, symbol: String, @ViewBuilder action: () -> Action) -> some View {
        HStack {
            Label(title, systemImage: symbol)
                .font(.subheadline)
                .foregroundStyle(HikingHomeColor.muted)
            Spacer(minLength: 8)
            action().font(.footnote.weight(.semibold)).tint(HikingHomeColor.ink)
        }
        .padding(14)
        .background(HikingHomeColor.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    private func cacheLabel(_ date: Date) -> some View {
        Label("上次更新 \(date.formatted(date: .abbreviated, time: .shortened))", systemImage: "clock.arrow.circlepath")
            .font(.footnote)
            .foregroundStyle(HikingHomeColor.muted)
    }

    private var regionPicker: some View {
        NavigationStack {
            List {
                regionOption(code: "", name: "全部地区")
                ForEach(regions) { item in
                    regionOption(code: item.regionCode, name: item.name)
                }
                if regionsError {
                    Button("重新加载地区") { Task { await loadRegions() } }
                }
            }
            .navigationTitle("选择地区")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showsRegions = false }
                }
            }
        }
        .tint(HikingHomeColor.ink)
        .presentationDetents([.medium, .large])
    }

    private func regionOption(code: String, name: String) -> some View {
        Button {
            region = code
            showsRegions = false
        } label: {
            HStack {
                Text(name)
                Spacer()
                if code == region { Image(systemName: "checkmark") }
            }
        }
        .accessibilityAddTraits(code == region ? .isSelected : [])
    }

    private func regionName(_ code: String) -> String {
        regions.first { $0.regionCode == code }?.name ?? code
    }

    private func discover(startSearching: Bool = false) -> some View {
        HikingDestinationDiscoveryView(api: destinationAPI, selectRoute: selectPublishedRoute, initialRegion: region,
                                       startSearching: startSearching)
            .toolbarVisibility(.visible, for: .navigationBar)
    }

    private var history: some View {
        HikingHistoryView(session: recording, onOpenRecording: openRecording)
            .toolbarVisibility(.visible, for: .navigationBar)
    }

    private func duration(_ seconds: Int) -> String {
        if seconds < 60 { return "\(max(0, seconds)) 秒" }
        let minutes = seconds / 60
        return minutes < 60 ? "\(minutes) 分钟" : "\(minutes / 60) 小时 \(minutes % 60) 分钟"
    }

    private func refresh() async {
        let current = region
        let api = planning.api
        localDraft = api.flatMap { try? HikingPlanDraftStore(baseURL: $0.baseURL, accountID: $0.accountID, planID: nil).load() }
        localDraftScope = draftScope
        downloadedRoute = HikingOfflineRouteStore.shared.packages(server: destinationAPI.baseURL).first
        recording.reloadVisibleRecords()
        async let places: Void = loadDestinations(current)
        async let listedRoutes: Void = loadRoutes(current)
        async let companionPlans: Void = loadPublicPlans(current)
        async let myItinerary: Void = loadPersonalPlans(api, offlineAccount: offlineAccountID)
        _ = await (places, listedRoutes, companionPlans, myItinerary)
    }

    private func loadDestinations(_ current: String) async {
        let request = destinations.start(region: current)
        var cacheDate: Date?
        do {
            let page = try await destinationAPI.destinations(region: current) { cacheDate = $0 }
            guard !Task.isCancelled, region == current else { return }
            destinations.complete(request, items: Array(page.items.filter { $0.publishedRouteCount > 0 }.prefix(4)), cacheDate: cacheDate)
        } catch {
            guard !Task.isCancelled, region == current else { return }
            destinations.fail(request)
        }
    }

    private func loadRoutes(_ current: String) async {
        let request = routes.start(region: current)
        var cacheDate: Date?
        do {
            let page = try await destinationAPI.homeRoutes(region: current, limit: 4) { cacheDate = $0 }
            guard !Task.isCancelled, region == current else { return }
            routes.complete(request, items: page.items, cacheDate: cacheDate)
        } catch {
            guard !Task.isCancelled, region == current else { return }
            routes.fail(request)
        }
    }

    private func loadRegions() async {
        regionsError = false
        let previous = regions
        var choices: [HikingRegion] = []
        var cursor: String?
        do {
            repeat {
                let page = try await destinationAPI.regions(cursor: cursor)
                try Task.checkCancellation()
                choices += page.items
                cursor = page.nextCursor
            } while cursor != nil && choices.count < 500
            regions = choices
        } catch {
            guard !Task.isCancelled else { return }
            regions = previous
            regionsError = true
        }
    }

    private struct HomeRefresh: Equatable {
        let region: String
        let accountID: Int64?
        let signedIn: Bool
        let active: Bool
        let appearance: Int
        let personalRetry: Int
    }
}

private extension HikingHomeView {
    var personalReadAccount: Int64? {
        planning.api?.accountID ?? offlineAccountID
    }

    var personalPlanScopeMatches: Bool {
        personalScope != nil && personalScope == personalReadAccount
    }

    var itinerary: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let personal = personalPlanScopeMatches ? personalPlans : nil
            let summary = personal?.summary ?? HikingHomePlanSummary(items: [])
            let stale = personalPlanScopeMatches && personalError
            let items = HikingHomeItinerary.plans(
                in: summary,
                draft: localDraftScope == draftScope ? localDraft : nil,
                now: personal?.serverNow(at: context.date) ?? context.date,
                isCached: stale
            )
            if hasActiveRecording || !items.isEmpty || planning.api?.accountID != nil {
                VStack(alignment: .leading, spacing: 9) {
                    sectionHeading("我的行程") {
                        if let api = planning.api, api.accountID != nil {
                            myPlansLink(api)
                        }
                    }
                    if stale {
                        if let personal { cacheLabel(personal.savedAt) }
                        if planning.api?.accountID != nil {
                            statusRow("行程状态暂未更新", symbol: "wifi.exclamationmark") {
                                Button("重试") { personalRetry += 1 }
                                    .accessibilityIdentifier("hiking.home.retryMyPlans")
                            }
                        }
                    }
                    if let api = planning.api, api.accountID != nil {
                        OutingMyTrips(api: api, firstOnly: true).id(api.accountID)
                    }
                    if hasActiveRecording {
                        currentActivity
                        if let secondary = items.first(where: \.isUrgent), let api = planning.api {
                            itineraryLink(secondary, api: api, prominent: false)
                        }
                    } else if let first = items.first, let api = planning.api {
                        itineraryLink(first, api: api, prominent: true)
                        if let secondary = items.dropFirst().first {
                            itineraryLink(secondary, api: api, prominent: false)
                        }
                    }
                }
            }
        }
    }

    func myPlansLink(_ api: DestinationAPI) -> some View {
        NavigationLink {
            HikingMyPlansView(api: api, onStart: planning.start, onSignIn: planning.signIn)
                .toolbarVisibility(.visible, for: .navigationBar)
        } label: {
            Label("我的计划", systemImage: "calendar")
                .frame(minHeight: 44)
        }
        .accessibilityIdentifier("hiking.home.myPlans")
    }

    func itineraryLink(_ item: HikingHomeItinerary, api: DestinationAPI, prominent: Bool) -> some View {
        Group {
            if api.accountID == nil, item.plan != nil {
                HikingHomeItineraryCard(item: item, prominent: prominent, showsAction: false)
            } else {
                NavigationLink {
                    itineraryDestination(item, api: api)
                        .toolbarVisibility(.visible, for: .navigationBar)
                } label: {
                    HikingHomeItineraryCard(item: item, prominent: prominent)
                }
                .buttonStyle(.plain)
            }
        }
        .accessibilityIdentifier(prominent ? "hiking.home.itinerary.\(item.id)" : "hiking.home.reminder.\(item.id)")
    }

    @ViewBuilder func itineraryDestination(_ item: HikingHomeItinerary, api: DestinationAPI) -> some View {
        switch item.action {
        case .localDraft:
            HikingPlanEditorView(api: api)
        case .edit:
            if let plan = item.plan { HikingPlanEditorView(api: api, editing: plan) }
        case .detail:
            if let plan = item.plan { planDetail(plan, api: api) }
        case .briefing:
            if let plan = item.plan {
                HikingPlanBriefingView(api: api, planID: plan.id, title: plan.displayTitle, route: plan.route,
                                      startAllowed: plan.canStartPersonalRecording,
                                      expectedItineraryRevision: plan.itineraryRevision, onStart: planning.start)
            }
        }
    }

    func planDetail(_ plan: HikingPlan, api: DestinationAPI) -> some View {
        HikingPlanDetailView(api: api, planID: plan.id, onStart: planning.start,
                             onSignIn: { planning.signInForPlan(plan.id) }, cancellationNoticeID: plan.homeNoticeId)
    }

    var planShortcuts: some View {
        let layout = dynamicType.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            NavigationLink {
                discover()
            } label: {
                HikingHomePlanShortcut(title: "找线路", symbol: "map")
            }
            .accessibilityIdentifier("hiking.home.findRoutes")
            if let api = planning.api {
                NavigationLink {
                    findCompanions(api)
                } label: {
                    HikingHomePlanShortcut(title: "找同行", symbol: "person.2")
                }
                .accessibilityIdentifier("hiking.home.findCompanions")
                NavigationLink {
                    HikingPlanEditorView(api: api)
                        .toolbarVisibility(.visible, for: .navigationBar)
                } label: {
                    HikingHomePlanShortcut(title: "发起计划", symbol: "calendar.badge.plus")
                }
                .accessibilityIdentifier("hiking.home.createPlan")
            }
        }
        .buttonStyle(.plain)
    }

    func findCompanions(_ api: DestinationAPI) -> some View {
        HikingPlanDiscoveryView(api: api, initialRegion: region.isEmpty ? nil : region,
                                initialRegionName: region.isEmpty ? nil : regionName(region))
    }

    @ViewBuilder var companionSection: some View {
        if let api = planning.api {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeading("同行计划") {
                    NavigationLink("全部同行计划") { findCompanions(api) }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("hiking.home.allPlans")
                }
                switch publicPlans.content(for: region) {
                case .loading:
                    loadingRow("正在查找同行")
                case .failed:
                    statusRow("暂时无法加载同行计划", symbol: "wifi.exclamationmark") {
                        Button("重试") { Task { await loadPublicPlans(region) } }
                            .accessibilityIdentifier("hiking.home.retryPlans")
                    }
                case .ready(let items, let cacheDate):
                    if let cacheDate {
                        HStack {
                            cacheLabel(cacheDate)
                            Spacer()
                            Button("重试") { Task { await loadPublicPlans(region) } }
                                .font(.footnote.weight(.semibold))
                                .frame(minHeight: 44)
                                .accessibilityIdentifier("hiking.home.retryPlans")
                        }
                    }
                    if items.isEmpty {
                        statusRow("这个地区暂无可报名的同行计划", symbol: "person.2") {
                            Button("更换地区") { showsRegions = true }
                                .frame(minHeight: 44)
                        }
                    } else {
                        VStack(spacing: 0) {
                            ForEach(items) { plan in
                                if plan.id != items.first?.id { Divider() }
                                NavigationLink {
                                    planDetail(plan, api: api)
                                } label: {
                                    HikingPlanDiscoveryCard(plan: plan, isCached: cacheDate != nil, showsDepartureDate: true)
                                }
                                .accessibilityIdentifier("hiking.home.plan.\(plan.id)")
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 14)
                        .background(HikingHomeColor.surface, in: .rect(cornerRadius: 16))
                        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(HikingHomeColor.border).allowsHitTesting(false) }
                    }
                }
            }
        }
    }

    func offlineSummary(_ package: HikingDownloadedRoute) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeading("已下载线路") { EmptyView() }
            NavigationLink {
                HikingOfflineRouteView(api: destinationAPI, package: package, selectRoute: selectPublishedRoute)
                    .toolbarVisibility(.visible, for: .navigationBar)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Label(package.route.title, systemImage: "arrow.down.circle.fill")
                        .font(.headline)
                    Text("版本 \(package.id.versionNo) · 已下载于 \(package.downloadedAt.formatted(date: .abbreviated, time: .shortened))")
                    Text("轨迹可离线查看，地图底图需联网")
                }
                .font(.footnote)
                .foregroundStyle(HikingHomeColor.ink)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(HikingHomeColor.surface, in: .rect(cornerRadius: 15))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hiking.home.offlineRoute")
        }
    }

    func loadPublicPlans(_ current: String) async {
        guard let api = planning.api else { return }
        let request = publicPlans.start(region: current)
        var cacheDate: Date?
        do {
            let page = try await api.plans(.init(region: current, seatsAvailable: true), limit: 3) { cacheDate = $0 }
            guard !Task.isCancelled, region == current else { return }
            publicPlans.complete(request, items: page.items, cacheDate: cacheDate)
        } catch {
            guard !Task.isCancelled, region == current else { return }
            publicPlans.fail(request)
        }
    }

    func loadPersonalPlans(_ api: DestinationAPI?, offlineAccount: Int64?) async {
        guard let api, let account = api.accountID else {
            personalScope = offlineAccount
            personalRequest = nil
            personalPlans = offlineAccount.flatMap {
                HikingHomePlanCache(server: destinationAPI.baseURL, accountID: $0).load()
            }
            personalError = personalPlans != nil
            return
        }
        let request = UUID()
        let cache = HikingHomePlanCache(server: api.baseURL, accountID: account)
        personalRequest = request
        if personalScope != account {
            personalScope = account
            personalPlans = cache.load()
            personalError = personalPlans != nil
        }
        do {
            let result = try await api.homePlans()
            guard !Task.isCancelled, personalRequest == request else { return }
            let latest = HikingHomePlanCache.Entry(summary: result, savedAt: .now)
            personalPlans = latest
            personalError = false
            try? cache.save(latest)
        } catch {
            guard !Task.isCancelled, personalRequest == request else { return }
            if case let DestinationAPIError.http(status, _) = error, (400..<500).contains(status) {
                cache.clear()
                personalPlans = nil
            } else if case DestinationAPIError.signIn = error {
                cache.clear()
                personalPlans = nil
            } else if HikingPlanMemberLabels.canUseOfflineAfter(error) {
                personalPlans = cache.load()
            } else if case let DestinationAPIError.http(status, _) = error, (500...599).contains(status) {
                personalPlans = cache.load()
            } else {
                personalPlans = nil
            }
            personalError = true
        }
    }
}

private struct HikingHomeFeed<Item> {
    enum Content {
        case loading
        case failed
        case ready([Item], cacheDate: Date?)
    }

    private var region: String?
    private var request: UUID?
    private var loadedAt: Date?
    private var content: Content = .loading

    func content(for region: String) -> Content {
        self.region == region ? content : .loading
    }

    mutating func start(region: String) -> UUID {
        let id = UUID()
        request = id
        if self.region != region {
            self.region = region
            content = .loading
            loadedAt = nil
        } else if case .failed = content {
            content = .loading
        }
        return id
    }

    mutating func complete(_ id: UUID, items: [Item], cacheDate: Date?) {
        guard request == id else { return }
        loadedAt = cacheDate ?? .now
        content = .ready(items, cacheDate: cacheDate)
    }

    mutating func fail(_ id: UUID) {
        guard request == id else { return }
        if case .ready(let items, _) = content {
            content = .ready(items, cacheDate: loadedAt)
        } else {
            content = .failed
        }
    }
}
