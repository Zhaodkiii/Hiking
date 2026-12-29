import SwiftUI
import MapKit

enum HikingHomeDestination: Identifiable, Hashable {
    static func == (lhs: HikingHomeDestination, rhs: HikingHomeDestination) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    case route(HikingPublishedRoute)
    case place(HikingDestination)
    case nearby(HikingDestination)
    case favorites

    var id: String {
        switch self {
        case .route(let route): "route-" + route.versionId
        case .place(let place): "place-" + place.id
        case .nearby(let place): "nearby-" + place.id
        case .favorites: "favorites"
        }
    }
}

struct HikingHomeView: View {
    @ObservedObject var recording: HikingRecordingSession
    let destinationAPI: DestinationAPI
    let selectPublishedRoute: (HikingPublishedRoute) -> Void
    let openRecording: () -> Void
    let session: UserSession?
    var cloudReady = true
    let onAccountEntryTap: () -> Void
    let detailTransition: Namespace.ID
    @Binding var searching: Bool
    @State private var locationTarget: HikingHomeMapLocation?
    let openDetail: (HikingHomeDestination, Bool) -> Void

    private func navigate(_ item: HikingHomeDestination) {
        if case .route(let route) = item {
            let grouped = route.destinationId.map { id in
                loadedRoutes.lazy.filter { $0.destinationId == id && distance.includes($0.distanceM) }.prefix(2).count > 1
            } ?? false
            openDetail(item, selection == nil && (layer == .routes || (!grouped && layer == .mixed)))
        } else {
            openDetail(item, false)
        }
    }

    @Environment(\.hikingPlanningActions) private var planning
    @Environment(\.scenePhase) private var scenePhase

    @State private var launch = HomeMapLaunch()
    @AppStorage("HikingHome.regionName") private var selectedRegionName = ""
    @AppStorage(HomeMapLaunch.ipKey) private var allowIP = false
    @State private var confirmIP = false
    @AppStorage("HikingHome.region") private var region = ""
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var regions: [HikingRegion] = []
    @State private var regionsError = false
    @State private var routes = HikingHomeFeed<HikingPublishedRoute>()
    @State private var mapSnapshot: HomeMapSnapshot?
    @State private var spinnerKey: String?
    private var places: [HikingDestination] { mapSnapshot?.places ?? [] }
    private var density: [HomeDensity]? { mapSnapshot?.density }
    @State private var layer = HomeLayer.mixed
    @State private var area: MKMapRect?
    @State private var order = HomeRouteOrder.recommended
    private var window: HomeWindow? {
        if let area { return HomeWindow(rect: area, distance: distance, layer: layer) }
        switch launch.opening {
        case .pending: return nil
        case .overview: return HomeWindow(rect: nil, distance: distance, layer: layer)
        case .history(let rect): return HomeWindow(rect: rect, distance: distance, layer: layer)
        case .nearby(let frame):
            return HomeWindow(rect: frame.rect(size: CGSize(width: 390, height: 810), bottom: 0),
                              distance: distance, layer: layer)
        }
    }
    private var routeKey: String { region + "|" + (window?.key ?? "pending") }
    private var retainedMap: HomeMapSnapshot? {
        guard !isReady, let window, let mapSnapshot,
              mapSnapshot.matches(window, region: region) else { return nil }
        return mapSnapshot
    }
    private var clusters: [HomeDensity] { (isReady ? density : retainedMap?.density) ?? [] }
    @State private var nextCursor: String?
    @State private var recommendationFailed = false
    @State private var requestID: UUID?
    @State private var moreFailed = false
    @State private var selection: String?
    @State private var photoPin: HomePhotoPin?
    @State private var requestedPlace: HomeExploreGroup?
    @State private var liveGroup: HomeExploreGroup?
    @State private var publicPlans = HikingHomeFeed<HikingPlan>()
    @State private var personalPlans: HikingHomePlanCache.Entry?
    @State private var personalScope: Int64?
    @State private var personalRequest: UUID?
    @State private var personalError = false
    @State private var localDraft: HikingPlanDraft?
    @State private var localDraftScope: String?
    @State private var downloadedRoute: HikingDownloadedRoute?
    @State private var refreshLifecycle = HomeRefreshLifecycle()
    @State private var appearance = 0
    @State private var personalRetry = 0
    @State private var showsRegions = false

    private var hasActiveRecording: Bool { recording.canResume && recording.canShowActiveActivity }
    private var draftScope: String { planning.api?.accountID.map(String.init) ?? "device" }

    @State private var detent: HomePanelStop = .map
    @State private var browsingSnapshot: [HomeExploreGroup]?

    @State private var searchSession = HomeSearchSession()

    private func beginSearch() {
        searchSession = HomeSearchSession()
        searching = true
    }

    private var drawerSearch: HomeSearchDrawer? {
        guard searching else { return nil }
        return HomeSearchDrawer(session: searchSession, api: destinationAPI, region: region, close: { searching = false },
                                showPlace: { requestedPlace = $0 }) { item in
            openDetail(item, false)
        } showLocation: { coordinate in
            detent = .map
            locationTarget = HikingHomeMapLocation(coordinate: coordinate)
            searching = false
        }
    }
    private func startRecording() { openRecording() }
    private func useRoute(_ route: HikingPublishedRoute) { selectPublishedRoute(route) }

    @State private var distance = HomeDistance.all
    @State private var draftDistance = HomeDistance.all
    @State private var showsDistance = false

    private var loadedRoutes: [HikingPublishedRoute] {
        if case .ready(let items, _) = routes.content(for: routeKey) { return items }
        return []
    }

    private func exploreGroups(_ distance: HomeDistance) -> [HomeExploreGroup] {
        let visible = HomeRouteResults(routes: loadedRoutes, area: nil).filtered(distance, order: order)
        return HomeExploreGroup.make(routes: visible, places: isReady ? places : [],
                                     layer: layer, area: area, distance: distance)
    }

    var body: some View {
        // Keep the map pins and the visible rows in sync while new pages arrive.
        let groups = browsingSnapshot ?? exploreGroups(distance)
        // Only the map may keep the prior window. The drawer and pagination
        // always belong to the requested key.
        let mapGroups = retainedMap?.groups(distance: distance, order: order, layer: layer) ?? groups
        let selected = HomeBrowsePreview(groups: mapGroups, selection: selection, layer: layer)
        HikingHomePanel(stop: $detent, search: drawerSearch, hidden: liveGroup != nil,
                        routePreview: selected?.route != nil && detent == .map && !searching,
                        browsingChanged: { busy in browsingSnapshot = busy ? groups : nil }) { inset in
            HikingHomeMap(searchSession: searching ? searchSession : nil, preview: selected, photoPin: photoPin, groups: mapGroups, density: clusters, launch: launch, region: region, loading: requestID != nil, layer: $layer, area: $area, selection: $selection,
                          account: onAccountEntryTap, controlsInset: inset, locationTarget: locationTarget,
                          liveGroup: $liveGroup, requestedPlace: $requestedPlace, selectRoute: selectPublishedRoute)
                .id(ObjectIdentifier(launch))
                .task(id: ObjectIdentifier(launch)) {
                    await launch.start(region: region, name: selectedRegionName, consent: allowIP)
                }
                .overlay(alignment: .top) {
                    if !searching && liveGroup == nil && !isReady && detent == .map {
                        Group {
                            if case .failed = routes.content(for: routeKey) {
                                Button(L10n.ui("加载失败，重试")) { Task { await loadRoutes(region) } }
                            } else if spinnerKey == routeKey {
                                ProgressView().controlSize(.small).accessibilityLabel(L10n.ui("加载地点与线路"))
                            }
                        }.padding(12).background(.regularMaterial, in: Capsule()).padding(.top, 12)
                    }
                }
        } header: {
            if let selected, detent == .map {
                preview(selected, groups: mapGroups).transition(.identity)
            } else {
                HikingHomeSearchHeader(
                    detent: $detent,
                    searchTitle: area == nil ? L10n.ui("搜索地点或线路") : L10n.ui("当前地图范围"),
                    search: beginSearch,
                    regionTitle: regionTitle,
                    distance: distance,
                    recordingTitle: hasActiveRecording ? (recording.phase == .paused ? L10n.ui("徒步已暂停") : L10n.ui("返回录制地图")) : nil,
                    startRecording: startRecording,
                    selectRegion: { showsRegions = true },
                    selectDistance: { draftDistance = distance; showsDistance = true },
                    navigate: navigate
                ).transition(.identity)
            }
        } results: {
            HikingHomeResultList {
                listSections(groups)
            }
            .id([routeKey, distance.rawValue, order.rawValue, layer.rawValue])
        }
        .sheet(isPresented: $showsDistance) { distancePicker }
        .sheet(isPresented: $showsRegions) { regionPicker }
        .environment(\.placeOpenRecording, { startRecording() })
        .onChange(of: region) {
            browsingSnapshot = nil
            restartMap()
            liveGroup = nil
            nextCursor = nil
            recommendationFailed = false
            moreFailed = false
        }
        .toolbarVisibility(searching || liveGroup != nil ? .hidden : .automatic, for: .tabBar)
        .onChange(of: layer) { selection = nil }
        .onChange(of: distance) { selection = nil }
        .onChange(of: selection) {
            if photoPin?.route.id != selection { photoPin = nil }
            if selection != nil { detent = .map }
        }
        .onChange(of: detent) { if detent != .map { selection = nil } }
        .tint(HikingHomeColor.ink)
        .onReceive(NotificationCenter.default.publisher(for: .hikingDiscoveryChanged)) { notification in
            if notification.object as? Bool == true {
                routes = .init()
                mapSnapshot = nil
                browsingSnapshot = nil
                liveGroup = nil
                selection = nil
                nextCursor = nil
            }
            appearance += 1
        }
        .onAppear { appearance += 1 }
        .onChange(of: scenePhase, initial: true) { _, phase in
            refreshLifecycle.update(phase)
        }
        .task(id: HomeRefresh(region: region, accountID: personalReadAccount,
                              signedIn: cloudReady && planning.api?.accountID != nil, active: refreshLifecycle.active,
                              appearance: appearance, personalRetry: personalRetry)) {
            if refreshLifecycle.active { await refresh() }
        }
        .task(id: WindowRefresh(key: routeKey, active: refreshLifecycle.active, appearance: appearance)) {
            guard refreshLifecycle.active, window != nil else { return }
            await HomeWindow.afterMovement(dragging: area != nil) {
                await loadRoutes(region)
            }
        }
        .task(id: routeKey) {
            spinnerKey = nil
            guard !isReady, retainedMap == nil else { return }
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            if !isReady && retainedMap == nil { spinnerKey = routeKey }
        }
        .task { await loadRegions() }
    }

    private var isReady: Bool {
        if case .ready = routes.content(for: routeKey) { return true }
        return false
    }

    @ViewBuilder private func preview(_ selected: HomeBrowsePreview, groups: [HomeExploreGroup]) -> some View {
        let group = selected.group
        if let place = group.place, group.id == selection {
            HikingHomePlaceCard(api: destinationAPI, place: place, routes: group.routes,
                                region: regionName(place.regionCode), preview: true, navigate: navigate,
                                focus: { selection = $0 })
                .padding(.horizontal, 16).padding(.bottom, 8)
                .overlay(alignment: .topTrailing) {
                    Button { selection = nil } label: {
                        Image(systemName: "xmark.circle.fill").font(.title2).frame(width: 44, height: 44)
                    }.offset(y: -31).accessibilityLabel(L10n.ui("关闭地点预览"))
                }
        } else {
            let carousel = selected.parentID != nil ? group.routes : groups.filter { $0.routes.count == 1 }.flatMap(\.routes).filter { $0.homeStart != nil || $0.id == selection }
            HikingHomeRoutePreview(api: destinationAPI, routes: carousel, selection: $selection,
                                   open: { navigate(.route($0)) }, place: group.place,
                                   openPlace: { navigate(.place($0)) }, grouped: selected.parentID != nil, pinChanged: { photoPin = $0 })
                .padding(.bottom, 8)
        }
    }

    @ViewBuilder private func listSections(_ visible: [HomeExploreGroup]) -> some View {
        if hasActiveRecording { itinerary }
        routeSection(visible)
        if !hasActiveRecording { itinerary }
        planShortcuts
        companionSection
        shortcuts
        routeLibrary
        if let downloadedRoute { offlineSummary(downloadedRoute) }
        if let record = recording.records.first { recentActivity(record) }
        Button(L10n.ui("刷新首页"), systemImage: "arrow.clockwise") { Task { await HikingDiscoveryReader.$intent.withValue(.refresh) { await refresh() } } }
            .frame(maxWidth: .infinity, minHeight: 44)
            .disabled(requestID != nil)
    }

    private var distancePicker: some View {
        NavigationStack {
            List {
                Section {
                    Picker(L10n.ui("线路距离"), selection: $draftDistance) {
                        ForEach(HomeDistance.allCases, id: \.self) { Text(L10n.ui($0.rawValue)).tag($0) }
                    }.pickerStyle(.inline).labelsHidden()
                } footer: {
                    Text(L10n.ui("当前范围已加载 {1} 条线路", "\(exploreGroups(.all).flatMap(\.routes).count)"))
                }
            }
            .navigationTitle(L10n.ui("线路距离"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.ui("取消")) { showsDistance = false }
                }
            }
            .safeAreaInset(edge: .bottom) {
                let count = exploreGroups(draftDistance).flatMap(\.routes).count
                Button(L10n.ui("显示 {1} 条线路", "\(count)")) {
                    distance = draftDistance
                    detent = .list
                    showsDistance = false
                }.buttonStyle(.glassProminent).controlSize(.large)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var currentActivity: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(recording.phase == .paused ? recording.pauseReason?.title ?? L10n.ui("徒步已暂停") : L10n.ui("正在记录徒步"),
                  systemImage: recording.phase == .paused ? "pause.circle.fill" : "record.circle")
                .font(.title2.bold())
            TimelineView(.periodic(from: .now, by: 15)) { _ in
                Text("\(duration(recording.seconds)) · \(recording.distanceMeters / 1_000, format: .number.precision(.fractionLength(2))) km · ↑ \(Int(recording.ascentMeters)) m")
                    .font(.subheadline.monospacedDigit()).foregroundStyle(HikingHomeColor.cream)
            }
            HStack(spacing: 18) {
                if recording.phase == .paused {
                    Button(L10n.ui("继续记录")) {
                        recording.resume()
                        startRecording()
                    }.accessibilityIdentifier("hiking.home.resume")
                }
                Button(action: startRecording) {
                    Label(recording.phase == .paused ? L10n.ui("查看活动") : L10n.ui("返回录制地图"), systemImage: "arrow.right")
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
                Button(action: startRecording) {
                    actionRow(L10n.ui("记录徒步"), symbol: "figure.hiking")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("hiking.home.record")
            }
            NavigationLink {
                history
            } label: {
                actionRow(L10n.ui("活动历史"), symbol: "clock.arrow.circlepath")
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
                HikingSavedRoutesView(api: destinationAPI, selectRoute: useRoute)
                    .toolbarVisibility(.visible, for: .navigationBar)
            } label: {
                actionRow(L10n.ui("收藏与离线线路"), symbol: "arrow.down.to.line")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hiking.home.savedRoutes")


        }
    }

    @ViewBuilder private func routeSection(_ visible: [HomeExploreGroup]) -> some View {
        switch routes.content(for: routeKey) {
        case .loading:
            loadingRow(L10n.ui("正在加载地点与线路"))
        case .failed:
            statusRow(L10n.ui("暂时无法加载线路"), symbol: "wifi.exclamationmark") {
                Button(L10n.ui("重试")) { Task { await loadRoutes(region) } }
            }
        case .ready(_, let cacheDate):
            if let cacheDate { cacheLabel(cacheDate) }
            if recommendationFailed {
                statusRow(L10n.ui("线路暂时无法更新"), symbol: "wifi.exclamationmark") {
                    Button(L10n.ui("重试")) { Task { await loadRoutes(region) } }
                }
            }
            HStack {
                let count = density?.reduce(0) { $0 + $1.routes } ?? visible.reduce(0) { $0 + $1.routes.count }
                let placeCount = density?.reduce(0) { $0 + $1.places } ?? visible.compactMap(\.place).count
                let prefix = nextCursor == nil ? "" : L10n.ui("已加载 ")
                let summary = count == 0 && placeCount > 0 ? L10n.ui("{1} 个地点", "\(placeCount)")
                    : (placeCount > 0 ? L10n.ui("{1} 个地点 · ", "\(placeCount)") : "") + L10n.ui("{1} 条线路", "\(count)")
                Text(prefix + summary).monospacedDigit()
                Spacer()
                Picker(L10n.ui("排序"), selection: $order) {
                    ForEach(HomeRouteOrder.allCases, id: \.self) { Text(L10n.ui($0.rawValue)).tag($0) }
                }.pickerStyle(.menu)
            }.font(.subheadline.weight(.semibold))
            if area != nil || layer != .mixed {
                HStack {
                    if area != nil { Button(L10n.ui("清除地图范围"), systemImage: "map") { restartMap() } }
                    if layer != .mixed { Button(L10n.ui(layer.rawValue), systemImage: "xmark.circle") { layer = .mixed } }
                }.font(.subheadline)
            }
            if !clusters.isEmpty {
                Label(L10n.ui("放大地图或点按聚合标记查看附近线路"), systemImage: "plus.magnifyingglass")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else if visible.isEmpty && nextCursor == nil && !recommendationFailed {
                ContentUnavailableView {
                    Label(L10n.ui("当前范围暂无结果"), systemImage: "map")
                } description: {
                    Text(L10n.ui("试试放大搜索范围或调整筛选"))
                } actions: {
                    Button(L10n.ui("清除筛选")) { distance = .all; restartMap(); region = ""; layer = .mixed }
                }
            }
            ForEach(visible) { group in
                if let place = group.place, group.routes.count != 1 || layer == .places {
                    HikingHomePlaceCard(api: destinationAPI, place: place, routes: group.routes,
                                        region: regionName(place.regionCode), preview: false, navigate: navigate,
                                        focus: { _ in requestedPlace = group })
                } else if let route = group.routes.first {
                    HikingHomeRouteCard(api: destinationAPI, detailTransition: detailTransition,
                                        navigate: navigate, showMap: { selection = route.id },
                                        route: route, place: group.place)
                }
            }
            if let nextCursor {
                if moreFailed {
                    Button(L10n.ui("加载失败，点此重试")) { Task { await loadRoutes(region, cursor: nextCursor) } }
                } else {
                    Button(L10n.ui("加载更多地点与线路")) { Task { await loadRoutes(region, cursor: nextCursor) } }
                        .disabled(requestID != nil)
                }
            }
        }
    }

    private func recentActivity(_ record: HikingSavedRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeading(L10n.ui("最近活动")) {
                NavigationLink(L10n.ui("查看历史")) { history }
            }
            NavigationLink {
                HikingSavedActivityView(session: recording, record: record, onOpenRecording: startRecording)
                    .toolbarVisibility(.visible, for: .navigationBar)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "figure.hiking")
                        .font(.title3)
                        .frame(width: 47, height: 47)
                        .background(HikingHomeColor.moss, in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(L10n.ui(record.activity)).font(.headline)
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
        Label(L10n.ui("上次更新 {1}", "\(date.formatted(date: .abbreviated, time: .shortened))"), systemImage: "clock.arrow.circlepath")
            .font(.footnote)
            .foregroundStyle(HikingHomeColor.muted)
    }

    private var regionTitle: String {
        if !region.isEmpty { return regionName(region) }
        guard area == nil, let city = launch.city else { return L10n.ui("全部地区") }
        return launch.usedIP ? L10n.ui("约在{1}", "\(city)") : "📍\(city)"
    }

    private func restartMap() {
        launch.interrupt()
        launch = HomeMapLaunch()
        UserDefaults.standard.removeObject(forKey: HomeMapLaunch.historyKey)
        locationTarget = nil
        area = nil
        selection = nil
    }

    private func setIP(_ enabled: Bool) {
        allowIP = enabled
        guard region.isEmpty, !launch.interrupted, area == nil else { return }
        switch launch.opening {
        case .history: return
        case .nearby where !launch.usedIP: return
        default:
            restartMap()
        }
    }

    private var regionPicker: some View {
        NavigationStack {
            List {
                Section {
                    Toggle(L10n.ui("用 IP 估算城市"), isOn: Binding(get: { allowIP }, set: { enabled in
                        if enabled { confirmIP = true } else { setIP(false) }
                    }))
                } footer: {
                    Text(L10n.ui("仅在尚未选择系统定位权限时用于首页地图，不改变地区筛选。拒绝定位后不查询。城市数据来自 IP Trust Check 和 DB-IP。"))
                }
                regionOption(code: "", name: L10n.ui("全部地区"))
                ForEach(regions) { item in
                    regionOption(code: item.regionCode, name: item.name)
                }
                if regionsError {
                    Button(L10n.ui("重新加载地区")) { Task { await loadRegions() } }
                }
            }
            .alert(L10n.ui("允许用 IP 估算城市？"), isPresented: $confirmIP) {
                Button(L10n.ui("允许")) { setIP(true) }
                Button(L10n.ui("取消"), role: .cancel) {}
            } message: {
                Text(L10n.ui("App 将直连第三方 IP Trust Check，对方会收到你的公网 IP。仅使用城市名称和大致坐标来展示附近地图，不发送 GPS 坐标或账号。结果可能受 VPN 影响，可随时在这里关闭。"))
            }
            .navigationTitle(L10n.ui("选择地区"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.ui("关闭")) { showsRegions = false }
                }
            }
        }
        .tint(HikingHomeColor.ink)
        .presentationDetents([.medium, .large])
    }

    private func regionOption(code: String, name: String) -> some View {
        Button {
            selectedRegionName = code.isEmpty ? "" : name
            if code == region { restartMap() }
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

    private var history: some View {
        HikingHistoryView(session: recording, onOpenRecording: startRecording)
            .toolbarVisibility(.visible, for: .navigationBar)
    }

    private func duration(_ seconds: Int) -> String {
        if seconds < 60 { return L10n.ui("{1} 秒", "\(max(0, seconds))") }
        let minutes = seconds / 60
        return minutes < 60 ? L10n.ui("{1} 分钟", "\(minutes)") : L10n.ui("{1} 小时 {2} 分钟", "\(minutes / 60)", "\(minutes % 60)")
    }

    private func refresh() async {
        let current = region
        let api = planning.api
        localDraft = api.flatMap { try? HikingPlanDraftStore(baseURL: $0.baseURL, accountID: $0.accountID, planID: nil).load() }
        localDraftScope = draftScope
        downloadedRoute = HikingOfflineRouteStore.shared.packages(server: destinationAPI.baseURL).first
        recording.reloadVisibleRecords()
        if HikingDiscoveryReader.intent == .refresh { await loadRoutes(current) }
        async let companionPlans: Void = loadPublicPlans(current)
        async let myItinerary: Void = loadPersonalPlans(cloudReady ? api : nil, offlineAccount: personalReadAccount)
        _ = await (companionPlans, myItinerary)
    }

    private func loadRoutes(_ current: String, cursor: String? = nil) async {
        guard let window else { return }
        if let cursor, cursor != nextCursor || requestID != nil { return }
        let key = routeKey
        let request = routes.start(region: key)
        requestID = request
        defer { if requestID == request { requestID = nil } }
        if cursor == nil { nextCursor = nil }
        var cacheDate: Date?
        do {
            let page = try await HikingDiscoveryReader.$preview.withValue({ snapshot, date in
                guard cursor == nil, selection == nil, routeKey == key, requestID == request,
                      let cached = snapshot as? HomeWindowPage else { return }
                mapSnapshot = HomeMapSnapshot(window: window, region: current, area: area,
                                              items: cached.items, places: cached.destinations, density: cached.clusters)
                nextCursor = cached.nextCursor
                routes.complete(request, items: cached.items, cacheDate: date)
            }) {
                try await destinationAPI.window(window, region: current, cursor: cursor) { cacheDate = $0 }
            }
            guard !Task.isCancelled, routeKey == key, requestID == request else { return }
            var items = cursor == nil ? [] : loadedRoutes
            var destinations = cursor == nil ? [] : places
            var seen = Set(items.map(\.id))
            var ids = Set(destinations.map(\.id))
            items += page.items.filter { seen.insert($0.id).inserted }
            destinations += page.destinations.filter { ids.insert($0.id).inserted }
            nextCursor = page.nextCursor
            moreFailed = false
            recommendationFailed = false
            mapSnapshot = HomeMapSnapshot(window: window, region: current, area: area,
                                          items: items, places: destinations, density: page.clusters)
            routes.complete(request, items: items, cacheDate: cacheDate)
            if let selection, !seen.contains(selection), !ids.contains(where: { "place-" + $0 == selection }) {
                self.selection = nil
            }
        } catch {
            guard !Task.isCancelled, routeKey == key, requestID == request else { return }
            if case DestinationAPIError.http(let code, _) = error, [401, 403, 404, 410].contains(code) {
                mapSnapshot = nil
                browsingSnapshot = nil
                liveGroup = nil
                selection = nil
                nextCursor = nil
                routes.deny(request)
            } else {
                routes.fail(request)
            }
            moreFailed = nextCursor != nil
            recommendationFailed = isReady && !moreFailed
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

    private struct WindowRefresh: Equatable {
        let key: String
        let active: Bool
        let appearance: Int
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
        planning.api?.accountID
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
                    sectionHeading(L10n.ui("我的行程")) {
                        if let api = planning.api, api.accountID != nil {
                            myPlansLink(api)
                        }
                    }
                    if stale {
                        if let personal { cacheLabel(personal.savedAt) }
                        if planning.api?.accountID != nil {
                            statusRow(L10n.ui("行程状态暂未更新"), symbol: "wifi.exclamationmark") {
                                Button(L10n.ui("重试")) { personalRetry += 1 }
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
            Label(L10n.ui("我的计划"), systemImage: "calendar")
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
                HikingPlanBriefingView(api: api, planID: plan.id, title: plan.displayTitle, route: nil,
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
            Button(action: beginSearch) {
                HikingHomePlanShortcut(title: L10n.ui("找线路"), symbol: "map")
            }
            .accessibilityIdentifier("hiking.home.findRoutes")
            if let api = planning.api {
                NavigationLink {
                    findCompanions(api)
                } label: {
                    HikingHomePlanShortcut(title: L10n.ui("找同行"), symbol: "person.2")
                }
                .accessibilityIdentifier("hiking.home.findCompanions")
                NavigationLink {
                    HikingPlanEditorView(api: api)
                        .toolbarVisibility(.visible, for: .navigationBar)
                } label: {
                    HikingHomePlanShortcut(title: L10n.ui("发起计划"), symbol: "calendar.badge.plus")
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
                sectionHeading(L10n.ui("同行计划")) {
                    NavigationLink(L10n.ui("全部同行计划")) { findCompanions(api) }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("hiking.home.allPlans")
                }
                switch publicPlans.content(for: region) {
                case .loading:
                    loadingRow(L10n.ui("正在查找同行"))
                case .failed:
                    statusRow(L10n.ui("暂时无法加载同行计划"), symbol: "wifi.exclamationmark") {
                        Button(L10n.ui("重试")) { Task { await loadPublicPlans(region) } }
                            .accessibilityIdentifier("hiking.home.retryPlans")
                    }
                case .ready(let items, let cacheDate):
                    if let cacheDate {
                        HStack {
                            cacheLabel(cacheDate)
                            Spacer()
                            Button(L10n.ui("重试")) { Task { await loadPublicPlans(region) } }
                                .font(.footnote.weight(.semibold))
                                .frame(minHeight: 44)
                                .accessibilityIdentifier("hiking.home.retryPlans")
                        }
                    }
                    if items.isEmpty {
                        statusRow(L10n.ui("这个地区暂无可报名的同行计划"), symbol: "person.2") {
                            Button(L10n.ui("更换地区")) { showsRegions = true }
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
            sectionHeading(L10n.ui("已下载线路")) { EmptyView() }
            NavigationLink {
                HikingOfflineRouteView(api: destinationAPI, package: package, selectRoute: useRoute)
                    .toolbarVisibility(.visible, for: .navigationBar)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Label(package.route.title, systemImage: "arrow.down.circle.fill")
                        .font(.headline)
                    Text(L10n.ui("版本 {1} · 已下载于 {2}", "\(package.id.versionNo)", "\(package.downloadedAt.formatted(date: .abbreviated, time: .shortened))"))
                    Text(L10n.ui("轨迹可离线查看，地图底图需联网"))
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

struct HomeRefreshLifecycle {
    private(set) var active = false

    mutating func update(_ phase: ScenePhase) {
        // Notification Center briefly interrupts interaction without leaving the foreground.
        switch phase {
        case .active: active = true
        case .background: active = false
        case .inactive: break
        @unknown default: break
        }
    }
}

struct HikingHomeFeed<Item> {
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

    mutating func deny(_ id: UUID) {
        guard request == id else { return }
        loadedAt = nil
        content = .failed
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

enum HomeDistance: String, CaseIterable {
    case all = "不限距离", short = "5 公里以内", medium = "5–10 公里", long = "10 公里以上"

    func includes(_ meters: Double) -> Bool {
        switch self {
        case .all: true
        case .short: meters <= 5000
        case .medium: meters > 5000 && meters <= 10000
        case .long: meters > 10000
        }
    }
}

extension HomeWindow {
    @MainActor static func afterMovement(dragging: Bool, load: () async -> Void) async {
        if dragging {
            do { try await Task.sleep(for: .milliseconds(280)) } catch { return }
        }
        guard !Task.isCancelled else { return }
        await load()
    }
}

/// The last accepted page stays anchored to its own map bounds during a pan.
struct HomeMapSnapshot {
    let window: HomeWindow
    let region: String
    let area: MKMapRect?
    let items: [HikingPublishedRoute]
    let places: [HikingDestination]
    let density: [HomeDensity]?

    func matches(_ next: HomeWindow, region: String) -> Bool {
        self.region == region && window.distance == next.distance && window.layer == next.layer &&
            window.west < next.east && window.east > next.west &&
            window.south < next.north && window.north > next.south
    }

    func groups(distance: HomeDistance, order: HomeRouteOrder, layer: HomeLayer) -> [HomeExploreGroup] {
        let visible = HomeRouteResults(routes: items, area: nil).filtered(distance, order: order)
        return HomeExploreGroup.make(routes: visible, places: places, layer: layer, area: area, distance: distance)
    }
}
