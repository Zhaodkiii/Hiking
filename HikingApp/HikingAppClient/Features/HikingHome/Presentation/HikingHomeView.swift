import SwiftUI
import MapKit

enum HikingHomeDestination: Identifiable, Hashable {
    static func == (lhs: HikingHomeDestination, rhs: HikingHomeDestination) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    case route(HikingPublishedRoute)
    case place(HikingDestination, HomePlaceGallery? = nil)
    case nearby(HikingDestination)
    case favorites

    var id: String {
        switch self {
        case .route(let route): "route-" + route.versionId
        case .place(let place, _): "place-" + place.id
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

    @Environment(\.scenePhase) private var scenePhase

    @State private var launch = HomeMapLaunch()
    @AppStorage("HikingHome.regionName") private var selectedRegionName = ""
    @AppStorage(HomeMapLaunch.ipKey) private var allowIP = false
    @State private var confirmIP = false
    @AppStorage("HikingHome.region") private var region = ""
    @State private var regions: [HikingRegion] = []
    @State private var regionsError = false
    @State private var routes = HikingHomeFeed<HikingPublishedRoute>()
    @State private var mapSnapshot: HomeMapSnapshot?
    @State private var spinnerKey: String?
    private var places: [HikingDestination] { mapSnapshot?.places ?? [] }
    @State private var layer = HomeLayer.places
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
    @State private var nextCursor: String?
    @State private var recommendationFailed = false
    @State private var requestID: UUID?
    @State private var moreFailed = false
    @State private var selection: String?
    @State private var photoPin: HomePhotoPin?
    @State private var stopGroup: PublicRouteStops?
    @State private var singleStop: PublicRouteStops?

    private func showRouteStops(_ stops: PublicRouteStops?) {
        photoPin = nil
        singleStop = nil
        stopGroup = nil
        guard let stops, stops.route.id == selection, !stops.points.isEmpty else { return }
        if stops.isCluster { stopGroup = stops }
        else { singleStop = stops }
    }
    @State private var requestedPlace: HomeExploreGroup?
    @State private var liveGroup: HomeExploreGroup?
    @State private var refreshLifecycle = AppRefreshLifecycle()
    @State private var appearance = 0
    @State private var showsRegions = false

    private var hasActiveRecording: Bool { recording.canResume && recording.canShowActiveActivity }
    @State private var detent: HomePanelStop = .map
    @State private var browsingCursor: String?
    @State private var homeVisible = false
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
                        browsingChanged: { busy in
                            browsingSnapshot = busy ? groups : nil
                            browsingCursor = busy ? nextCursor : nil
                        }) { inset in
            HikingHomeMap(searchSession: searching ? searchSession : nil, preview: selected, photoPin: photoPin, previewStops: showRouteStops, groups: mapGroups,
                          markers: (isReady ? mapSnapshot : retainedMap)?.markers ?? [], launch: launch, region: region,
                          loading: requestID != nil, layer: $layer, area: $area, selection: $selection,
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
                    searchTitle: area == nil ? L10n.ui("搜索地点、线路或区域") : L10n.ui("当前地图范围"),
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
                routeSection(groups)
            }
            .environment(\.homeStatsEnabled, homeVisible && scenePhase == .active && detent != .map
                         && !searching && liveGroup == nil && !showsDistance && !showsRegions && browsingSnapshot == nil)
            .id([routeKey, distance.rawValue, order.rawValue, layer.rawValue])
        }
        .sheet(item: $stopGroup) { stops in
            HomeRouteStopDetail(stops: stops, api: destinationAPI)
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
            photoPin = nil
            stopGroup = nil
            singleStop = nil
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
        .onAppear { homeVisible = true; appearance += 1 }
        .onDisappear { homeVisible = false }
        .onChange(of: scenePhase, initial: true) { _, phase in
            refreshLifecycle.update(phase)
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
                                   openPlace: { navigate(.place($0)) }, grouped: selected.parentID != nil,
                                   stops: singleStop, showStops: showRouteStops,
                                   pinChanged: { photoPin = $0 })
                .padding(.bottom, 8)
        }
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
                let count = visible.reduce(0) { $0 + $1.routes.count }
                let placeCount = visible.compactMap(\.place).count
                let prefix = nextCursor == nil ? "" : L10n.ui("已加载 ")
                let summary = count == 0 && placeCount > 0 ? L10n.ui("{1} 个地点", "\(placeCount)")
                    : (placeCount > 0 ? L10n.ui("{1} 个地点 · ", "\(placeCount)") : "") + L10n.ui("{1} 条线路", "\(count)")
                Text(prefix + summary).monospacedDigit()
                Spacer()
                Picker(L10n.ui("排序"), selection: $order) {
                    ForEach(HomeRouteOrder.allCases, id: \.self) { Text(L10n.ui($0.rawValue)).tag($0) }
                }.pickerStyle(.menu)
            }.font(.subheadline.weight(.semibold))
            if area != nil || layer != .places {
                HStack {
                    if area != nil { Button(L10n.ui("清除地图范围"), systemImage: "map") { restartMap() } }
                    if layer != .places { Button(L10n.ui(layer.rawValue), systemImage: "xmark.circle") { layer = .places } }
                }.font(.subheadline)
            }
            if visible.isEmpty && nextCursor == nil && !recommendationFailed {
                ContentUnavailableView {
                    Label(L10n.ui("当前范围暂无结果"), systemImage: "map")
                } description: {
                    Text(L10n.ui("试试放大搜索范围或调整筛选"))
                } actions: {
                    Button(L10n.ui("清除筛选")) { distance = .all; restartMap(); region = ""; layer = .places }
                }
            }
            let lastID = visible.last?.id
            ForEach(visible) { group in
                Group {
                    if let place = group.place, group.showsPlaceCard(in: layer) {
                        HikingHomePlaceCard(api: destinationAPI, place: place, routes: group.routes,
                                            region: regionName(place.regionCode), preview: false, navigate: navigate,
                                            focus: { _ in requestedPlace = group },
                                            coverTransition: (detailTransition, { openDetail($0, true) }))
                    } else if let route = group.routes.first {
                        HikingHomeRouteCard(api: destinationAPI, detailTransition: detailTransition,
                                            navigate: navigate, showMap: { selection = route.id },
                                            route: route, place: group.place,
                                            region: group.place.map { regionName($0.regionCode) })
                    }
                }
                .background {
                    if group.id == lastID { pageTrigger }
                }
            }
            if let nextCursor {
                if moreFailed {
                    Button(L10n.ui("加载失败，点此重试")) { Task { await loadRoutes(region, cursor: nextCursor) } }
                } else {
                    Color.clear.frame(height: 24)
                        .background { if visible.isEmpty { pageTrigger } }
                        .overlay {
                            if requestID != nil {
                                ProgressView().accessibilityLabel(L10n.ui("正在加载地点与线路"))
                            }
                        }
                }
            }
        }
    }

    @ViewBuilder private var pageTrigger: some View {
        // Only prefetch one page while scrolling keeps the displayed rows frozen.
        if let nextCursor, !moreFailed {
            HomeResultsPageTrigger(
                enabled: detent != .map && !searching && liveGroup == nil && refreshLifecycle.active
                    && requestID == nil && (browsingSnapshot == nil || browsingCursor == nextCursor)
            ) {
                Task { await loadRoutes(region, cursor: nextCursor) }
            }
            .id(nextCursor)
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
                      let cached = snapshot as? HomeWindowPage, cached.clusters == nil else { return }
                mapSnapshot = HomeMapSnapshot(window: window, region: current, area: area,
                                              items: cached.items, places: cached.destinations, markers: cached.markers ?? [])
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
            nextCursor = page.nextCursor == cursor ? nil : page.nextCursor
            moreFailed = false
            recommendationFailed = false
            mapSnapshot = HomeMapSnapshot(window: window, region: current, area: area,
                                          items: items, places: destinations,
                                          markers: cursor == nil ? (page.markers ?? []) : (mapSnapshot?.markers ?? []))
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
    let markers: [HikingDestination]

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
