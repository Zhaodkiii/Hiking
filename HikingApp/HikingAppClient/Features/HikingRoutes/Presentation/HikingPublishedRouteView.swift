import SwiftUI

struct HikingPublishedRouteView: View {
    let api: DestinationAPI
    let initial: HikingPublishedRoute
    var selectRoute: ((HikingPublishedRoute) -> Void)?
    var fromLiveMap = false

    @Environment(\.dismiss) private var dismiss

    @Environment(\.hikingPlanningActions) private var planning
    @State private var compact = false
    @State private var showOffline = false
    @State private var showOuting = false
    @State private var plazaDay: Date?
    @ObservedObject private var offline = HikingOfflineRouteStore.shared
    @State private var weather = HikingRouteWeather()
    @Environment(\.scenePhase) private var scenePhase
    @State private var lifecycle = AppRefreshLifecycle()
    @State private var version: HikingPublishedRoute?
    @State private var cachedVersion: Date?
    @State private var unavailable = false
    @State private var isLoading = false
    @State private var networkRetry = 0
    @State private var hasLocalBaseMap = false
    @State private var error: String?
    private let inset: CGFloat = 20
    private let readableWidth: CGFloat = 660
    private let pageBackground = Color(uiColor: .systemBackground)

    @State private var localGeometry: HikingGeometry?
    private var route: HikingPublishedRoute {
        let current = version ?? initial
        if let localGeometry, current.geometryObject == initial.geometryObject, current.geometryObject != nil {
            return current.replacingGeometry(localGeometry)
        }
        return current
    }
    private var blocked: Bool {
        guard let id = UUID(uuidString: initial.id), let versionID = UUID(uuidString: initial.versionId) else { return false }
        return HikingRouteAccess.isBlocked(routeID: id, server: api.baseURL) ||
               HikingRouteAccess.isBlocked(versionID: versionID, server: api.baseURL)
    }

    private var downloaded: HikingDownloadedRoute? { offline.downloaded(route, server: api.baseURL) }

    private var selectableRoute: HikingPublishedRoute? {
        guard cachedVersion == nil, error == nil, let version, version.geometryObject == nil, version.demo != true,
              version.geometry?.lines.contains(where: { $0.count >= 2 }) == true else { return nil }
        return version
    }

    private var canNavigateToStart: Bool {
        version != nil && route.demo != true && HikingRouteDetailContent.trailhead(for: route) != nil
    }

    var body: some View {
        Group {
            if unavailable || blocked {
                unavailablePage
            } else {
                detailPage
            }
        }
        .navigationTitle(unavailable || blocked ? L10n.ui("线路详情") : (compact ? route.heading.title : ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackgroundVisibility(unavailable || compact ? .visible : .hidden, for: .navigationBar)
        .toolbar {
            if !unavailable && !blocked {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    HikingRouteFavoriteButton(api: api, routeID: route.id)
                        .id(RouteFavoriteScope(server: api.baseURL, account: api.accountID, route: route.id))
                    ShareLink(item: shareText) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel(L10n.ui("分享线路"))
                }
            }
        }
        .background(pageBackground.ignoresSafeArea())
        .tint(HikingDiscoveryStyle.forest)
        .toolbarVisibility(.visible, for: .navigationBar)
        .task(id: "\(initial.versionId)-\(networkRetry)") { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .hikingPreviewNetworkRestored)) { _ in
            if !unavailable && !isLoading && (cachedVersion != nil || error != nil) { networkRetry += 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: .hikingRouteAccessRevoked)) { note in
            guard let id = note.object as? UUID,
                  id == UUID(uuidString: initial.id) || id == UUID(uuidString: initial.versionId) else { return }
            version = nil
            unavailable = true
        }
        .onChange(of: scenePhase, initial: true) { _, phase in lifecycle.update(phase) }
        .onAppear(perform: refreshBaseMapStatus)
        .onChange(of: downloaded?.directory) { refreshBaseMapStatus() }
    }

    private var weatherRequestID: String {
        let point = HikingRouteDetailContent.trailhead(for: route)
        return "\(route.versionId)-\(point?.latitude ?? 999)-\(point?.longitude ?? 999)-\(weather.retry)-\(lifecycle.active)"
    }

    private var place: OutingPlace? {
        guard route.coverage == "complete", route.demo != true, let id = route.destinationId else { return nil }
        return OutingPlace(id: id, name: route.destinationName ?? route.detailTitle)
    }

    private var detailPage: some View {
        let content = HikingRouteDetailContent(route: route, api: api)
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let place {
                    PlazaWindow(api: api, place: place, routes: [route], selectRoute: selectRoute,
                                routeVersion: route.versionId,
                                onCreate: { showOuting = true }, overview: { content.overview(hasHeader: true) })
                        .id("\(route.versionId)-\(api.accountID ?? 0)")
                } else {
                    content.overview(hasHeader: false)
                }
                versionStatus
                content.track
                if HikingRouteDetailContent.trailhead(for: route) != nil {
                    VStack(spacing: 18) {
                        Divider()
                        HStack {
                            Text(L10n.ui("天气预报")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                            Spacer()
                            Text(L10n.ui("线路起点")).font(.subheadline).foregroundStyle(.secondary)
                        }
                        HikingRouteWeatherCard(weather: weather, inlineWeek: true)
                    }.padding(inset)
                }
            }
            .frame(maxWidth: readableWidth)
            .frame(maxWidth: .infinity)
        }
        // Scope refresh to the route scroll view, outside the presented forms.
        .refreshable {
            await HikingDiscoveryReader.$intent.withValue(.refresh) { await load() }
            PlazaCalendar.shared.invalidate()
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.visibleRect.minY > (place == nil ? 60 : min(geometry.containerSize.width, readableWidth) / 1.50)
        } action: { _, value in compact = value }
        .task(id: weatherRequestID) {
            guard lifecycle.active else { return }
            await weather.load(HikingRouteDetailContent.trailhead(for: route))
        }
        .sheet(isPresented: Binding(get: { weather.selected != nil }, set: { if !$0 { weather.selected = nil } })) {
            HikingRouteWeatherCard(weather: weather, expanded: true)
        }
        .modifier(OutingComposerPresentation(api: api, place: place, route: route,
                                             showOuting: $showOuting, plazaDay: $plazaDay))
        .navigationDestination(isPresented: $showOffline) {
            ScrollView { offlineSection }.navigationTitle(L10n.ui("离线使用")).navigationBarTitleDisplayMode(.inline)
        }
        .ignoresSafeArea(.container, edges: place == nil ? [] : .top)
        .safeAreaInset(edge: .bottom, spacing: 0) { actionBar }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    ScrollView {
                        content.traffic
                        content.preparation
                        if route.demo != true {
                            PublishedRouteRelatedSection(api: api, route: route, selectRoute: selectRoute, fromLiveMap: fromLiveMap)
                                .padding(inset)
                        }
                    }.navigationTitle(L10n.ui("行前准备")).navigationBarTitleDisplayMode(.inline)
                } label: { Image(systemName: "info.circle") }.accessibilityLabel(L10n.ui("行前准备与线路信息"))
            }
        }
    }

    private var unavailablePage: some View {
        VStack {
            Spacer()
            ContentUnavailableView(L10n.ui("该线路版本已不可访问"), systemImage: "map")
            if let downloaded {
                NavigationLink {
                    HikingOfflineRouteView(api: api, package: downloaded, selectRoute: selectRoute)
                } label: {
                    Label(L10n.ui("打开此版本的本机副本"), systemImage: "arrow.down.circle")
                }
                .buttonStyle(.bordered)
                .padding(.bottom, 24)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var versionStatus: some View {
        if route.demo == true || route.coverage != "complete" || cachedVersion != nil || error != nil {
            VStack(alignment: .leading, spacing: 8) {
                if route.demo == true {
                    Label(L10n.ui("示意线路 · 不可用于实地参考"), systemImage: "info.circle")
                }
                if route.coverage != "complete" {
                    Label(L10n.ui("部分线路"), systemImage: "point.3.connected.trianglepath.dotted").foregroundStyle(.orange)
                }
                if let cachedVersion {
                    HikingBrowseCacheNotice(date: cachedVersion)
                }
                if let error {
                    Text(error)
                    Button(L10n.ui("重新加载")) { Task { await load() } }
                        .disabled(isLoading)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, inset)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var offlineSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.ui("离线使用"))
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            HikingRouteSaveActions(route: route, api: api, selectRoute: selectRoute, inline: true)
            Divider()
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.ui("离线地图"))
                    Text(baseMapStatus)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "map").frame(width: 24)
            }
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, inset)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var baseMapStatus: String {
        guard downloaded != nil else { return L10n.ui("下载线路数据后可导入") }
        return hasLocalBaseMap ? L10n.ui("本机已保存底图文件") : L10n.ui("尚未导入底图")
    }

    private func refreshBaseMapStatus() {
        let file = downloaded?.directory.appendingPathComponent("basemap.mbtiles")
        hasLocalBaseMap = file.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    private var shareText: String {
        [route.title, route.destinationName, L10n.ui("第 {1} 版", "\(route.versionNo)"),
         route.demo == true ? L10n.ui("示意线路 · 不可用于实地参考") : nil]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    @Environment(\.dynamicTypeSize) private var typeSize

    @ViewBuilder private var actionBar: some View {
        let lines = route.geometry?.lines.filter { $0.count > 1 } ?? []
        if route.demo != true || !lines.isEmpty || fromLiveMap {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 9))
            layout {
                if route.demo != true {
                    Button { showOffline = true } label: {
                        Image(systemName: downloaded == nil ? "arrow.down.to.line" : "checkmark.circle")
                            .frame(width: 46, height: 46).background(.regularMaterial, in: Circle())
                    }.accessibilityLabel(L10n.ui("离线使用")).accessibilityIdentifier("hikingRoute.offline")
                }
                if canNavigateToStart {
                    Button(action: openStart) {
                        actionLabel(route.waypoints?.first(where: { $0.category == "start" }).map { L10n.ui("去") + $0.name } ?? L10n.ui("去起点"), icon: "location.fill", primary: false)
                    }.accessibilityIdentifier("hikingRoute.directions")
                }
                if let selectRoute {
                    Button {
                        if let selectableRoute { selectRoute(selectableRoute) }
                    } label: {
                        actionLabel(L10n.ui("设为参考线"), icon: "map", primary: true)
                    }
                    .disabled(selectableRoute == nil)
                    .opacity(selectableRoute == nil ? 0.5 : 1)
                    .accessibilityHint(selectableRoute != nil ? L10n.ui("将这条线路带入地图，可在地图中开始记录") :
                        (version == nil && error == nil ? L10n.ui("正在校验线路") : L10n.ui("当前线路暂不可用作参考")))
                    .accessibilityIdentifier("hikingRoute.useAsReference")
                } else if !lines.isEmpty {
                    NavigationLink {
                        HikingRouteDetailMap(route: route, api: api, lines: lines, waypoints: route.waypoints ?? [],
                                             isPartial: route.coverage != "complete", isInteractive: true)
                            .navigationTitle(route.detailTitle).navigationBarTitleDisplayMode(.inline)
                    } label: {
                        actionLabel(L10n.ui("打开线路地图"), icon: "map", primary: true)
                    }
                } else if fromLiveMap {
                    Button { dismiss() } label: { actionLabel(L10n.ui("返回现场地图"), icon: "map", primary: true) }
                }
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 520)
            .padding(.horizontal, 16).padding(.vertical, 9)
            .frame(maxWidth: .infinity).background(.bar)
        }
    }

    private func actionLabel(_ title: String, icon: String, primary: Bool) -> some View {
        Label(title, systemImage: icon)
            .font(.subheadline.weight(.semibold))
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.78)
            .frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(primary ? Color.white : HikingDiscoveryStyle.forest)
            .background(primary ? HikingDiscoveryStyle.action : HikingDiscoveryStyle.muted, in: .capsule)
            .contentShape(.capsule)
    }

    private func openStart() {
        guard canNavigateToStart else { return }
        HikingRouteDetailContent.openTrailhead(for: route)
    }

    private func load() async {
        guard !blocked else { unavailable = true; return }
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            // Draw locally available detail immediately. Only the verified version enables selection.
            if version == nil, initial.geometryObject != nil, localGeometry == nil {
                let local = try? await HikingDiscoveryReader.$intent.withValue(.localOnly) {
                    try await api.routeGeometry(initial)
                }
                try Task.checkCancellation()
                localGeometry = local?.geometry
            }
            var cacheDate: Date?
            let loaded = try await HikingDiscoveryReader.$preview.withValue({ snapshot, date in
                guard !blocked, let cached = snapshot as? HikingPublishedRoute, cached.versionId == initial.versionId else { return }
                version = cached
                cachedVersion = date
            }) { try await api.routeVersion(initial.versionId) { cacheDate = $0 } }
            guard !blocked else { unavailable = true; return }
            try Task.checkCancellation()
            version = loaded
            cachedVersion = cacheDate
            error = nil
            unavailable = false
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
            if case DestinationAPIError.http(let code, _) = error, [401,403,404,410].contains(code) { version = nil; unavailable = true }
        }
    }
}

struct PublishedRouteRelatedSection: View {
    let api: DestinationAPI
    let route: HikingPublishedRoute
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    let fromLiveMap: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RoutePlanningSection(api: api, route: route)
            if !fromLiveMap, let id = route.destinationId {
                HikingChatEntry(destinationID: id, map: DestinationMapContext(
                    destination: nil, routes: [route], selectRoute: selectRoute))
            }
            Divider().padding(.vertical, 10)
            RouteInformationSection(api: api, route: route, selectRoute: selectRoute)
        }
        .buttonStyle(.plain)
    }
}

private struct RoutePlanningSection: View {
    let api: DestinationAPI
    let route: HikingPublishedRoute
    @Environment(\.hikingPlanningActions) private var planning

    var body: some View {
        if let planningAPI = planning.api, route.coverage == "complete" {
            Text(L10n.ui("一起出发")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                .padding(.bottom, 12)
            NavigationLink {
                HikingPlanDiscoveryView(api: planningAPI, initialRoute: route)
            } label: {
                RouteRelatedRow(title: L10n.ui("寻找同行"), symbol: "person.2")
            }
            if planningAPI.accountID != nil {
                NavigationLink {
                    HikingPlanEditorView(api: planningAPI, initialRoute: route)
                } label: {
                    RouteRelatedRow(title: L10n.ui("发起徒步计划"), symbol: "calendar.badge.plus")
                }
            }
        }
    }
}

private struct RouteInformationSection: View {
    let api: DestinationAPI
    let route: HikingPublishedRoute
    let selectRoute: ((HikingPublishedRoute) -> Void)?

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.ui("{1} · 第 {2} 版", "\(route.title)", "\(route.versionNo)")).font(.subheadline).foregroundStyle(.secondary)
                HikingPublisherRow(api: api, versionID: route.versionId, selectRoute: selectRoute)
                    .id(route.versionId)
                if route.versionNo > 1 {
                    NavigationLink {
                        HikingRouteVersionComparisonView(api: api, route: route)
                    } label: {
                        RouteRelatedRow(title: L10n.ui("版本对比"), symbol: "arrow.left.arrow.right")
                    }.accessibilityIdentifier("hikingRoute.compareVersions")
                }
                CommunityReportButton(api: api, target: route.id, photos: route.publicAlbum.map(\.fileId))
                    .font(.footnote)
            }.padding(.vertical, 10)
        } label: {
            Label(L10n.ui("线路信息"), systemImage: "info.circle").frame(minHeight: 44)
        }
    }
}

private struct RouteRelatedRow: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack {
            Label(title, systemImage: symbol)
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

private struct RouteFavoriteScope: Hashable {
    let server: URL
    let account: Int64?
    let route: String
}

struct HikingRouteFavoriteButton: View {
    let api: DestinationAPI
    let routeID: String
    var heart = false
    @State private var isFavorite: Bool?
    @State private var isUpdating = false
    @Environment(\.appFeedback) private var feedback

    private var label: String {
        if api.accountID == nil { return L10n.ui("登录后可收藏线路") }
        return isFavorite == true ? L10n.ui("取消收藏") : L10n.ui("收藏线路")
    }

    var body: some View {
        Button {
            if api.accountID == nil {
                feedback.info(L10n.ui("登录后可收藏线路。"), source: "routes.favorite")
            } else {
                Task { await toggleFavorite() }
            }
        } label: {
            Image(systemName: (heart ? "heart" : "bookmark") + (isFavorite == true ? ".fill" : ""))
        }
        .disabled(isUpdating)
        .accessibilityLabel(label)
        .accessibilityIdentifier("hikingRoute.favorite")
        .task(id: RouteFavoriteScope(server: api.baseURL, account: api.accountID, route: routeID)) {
            await readFavorite()
        }
        .onReceive(NotificationCenter.default.publisher(for: .routeFavoriteChanged)) { event in
            guard let key = event.object as? FavoriteReads.Key, key.server == api.baseURL,
                  key.account == api.accountID, key.route == routeID.lowercased() else { return }
            Task { await readFavorite() }
        }
    }

    private func readFavorite() async {
        guard api.accountID != nil else { isFavorite = nil; return }
        if let result = try? await api.isFavorite(routeID), !Task.isCancelled, !isUpdating {
            isFavorite = result
        }
    }

    private func toggleFavorite() async {
        guard !isUpdating else { return }
        isUpdating = true
        defer { isUpdating = false }
        do {
            let current = if let isFavorite { isFavorite } else { try await api.isFavorite(routeID) }
            try await api.setFavorite(!current, routeID: routeID)
            isFavorite = !current
        } catch {
            feedback.error(error.localizedDescription, title: L10n.ui("线路收藏"), source: "routes.favorite")
        }
    }
}
