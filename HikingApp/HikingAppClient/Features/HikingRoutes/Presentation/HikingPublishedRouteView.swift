import SwiftUI

struct HikingPublishedRouteView: View {
    let api: DestinationAPI
    let initial: HikingPublishedRoute
    var selectRoute: ((HikingPublishedRoute) -> Void)?
    var fromLiveMap = false

    @Environment(\.dismiss) private var dismiss

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var offline = HikingOfflineRouteStore.shared
    @State private var weather = HikingRouteWeather()
    @Environment(\.scenePhase) private var scenePhase
    @State private var version: HikingPublishedRoute?
    @State private var cachedVersion: Date?
    @State private var unavailable = false
    @State private var isLoading = false
    @State private var networkRetry = 0
    @State private var hasLocalBaseMap = false
    @State private var error: String?
    @State private var position = ScrollPosition(edge: .top)
    @State private var scroll = RoutePageScroll()
    @State private var offsets: [RoutePageSection: CGFloat] = [:]

    private let anchorHeight: CGFloat = 45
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
        GeometryReader { viewport in
            let navigationBottom = viewport.frame(in: .global).minY + viewport.safeAreaInsets.top
            let compact = offsets[.overview].map { scroll.top >= $0 - navigationBottom } ?? false

            Group {
                if unavailable || blocked {
                    unavailablePage
                } else {
                    detailPage(navigationBottom: navigationBottom)
                }
            }
            .navigationTitle(unavailable || blocked ? "线路详情" : (compact ? route.detailTitle : ""))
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
                        .accessibilityLabel("分享线路")
                    }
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
        .onAppear(perform: refreshBaseMapStatus)
        .onChange(of: downloaded?.directory) { refreshBaseMapStatus() }
    }

    private var weatherRequestID: String {
        let point = HikingRouteDetailContent.trailhead(for: route)
        return "\(route.versionId)-\(point?.latitude ?? 999)-\(point?.longitude ?? 999)-\(weather.retry)-\(scenePhase)"
    }

    private func detailPage(navigationBottom: CGFloat) -> some View {
        let content = HikingRouteDetailContent(
            route: route,
            api: api,
            isLoading: version == nil && error == nil,
            weather: weather
        )
        let pinned = offsets[.anchors].map { scroll.top >= $0 - navigationBottom } ?? false
        let selected = selectedChapter(navigationBottom: navigationBottom)

        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                content.cover
                VStack(alignment: .leading, spacing: 0) {
                    content.overview
                        .routePageOffset(.overview)
                    versionStatus
                    chapterBar(selected: selected, navigationBottom: navigationBottom)
                        .accessibilityHidden(pinned)
                        .routePageOffset(.anchors)
                    content.track
                        .routePageOffset(.track)
                    sectionDivider
                    content.traffic
                        .routePageOffset(.traffic)
                    sectionDivider
                    content.preparation
                        .routePageOffset(.preparation)
                    sectionDivider
                    offlineSection
                        .routePageOffset(.offline)
                    if route.demo != true {
                        sectionDivider
                        PublishedRouteRelatedSection(api: api, route: route, selectRoute: selectRoute, fromLiveMap: fromLiveMap)
                            .padding(.horizontal, inset)
                            .padding(.vertical, 18)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: readableWidth)
                .frame(maxWidth: .infinity)
            }
            .coordinateSpace(name: RoutePageOffsetKey.space)
            .onPreferenceChange(RoutePageOffsetKey.self) { offsets = $0 }
        }
        .task(id: weatherRequestID) {
            guard scenePhase == .active else { return }
            await weather.load(HikingRouteDetailContent.trailhead(for: route))
        }
        .sheet(isPresented: Binding(get: { weather.selected != nil }, set: { if !$0 { weather.selected = nil } })) {
            HikingRouteWeatherCard(weather: weather, expanded: true)
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: RoutePageScroll.self) { geometry in
            RoutePageScroll(
                top: geometry.visibleRect.minY,
                end: max(0, geometry.contentSize.height + geometry.contentInsets.bottom - geometry.containerSize.height)
            )
        } action: { _, newValue in
            scroll = newValue
        }
        .refreshable { await load() }
        .ignoresSafeArea(.container, edges: .top)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            actionBar
        }
        .overlay(alignment: .top) {
            if pinned {
                chapterBar(selected: selected, navigationBottom: navigationBottom)
            }
        }
    }

    private var unavailablePage: some View {
        VStack {
            Spacer()
            ContentUnavailableView("该线路版本已不可访问", systemImage: "map")
            if let downloaded {
                NavigationLink {
                    HikingOfflineRouteView(api: api, package: downloaded, selectRoute: selectRoute)
                } label: {
                    Label("打开此版本的本机副本", systemImage: "arrow.down.circle")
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
                    Label("示意线路 · 不可用于实地参考", systemImage: "info.circle")
                }
                if route.coverage != "complete" {
                    Label("部分线路", systemImage: "point.3.connected.trianglepath.dotted")
                }
                if let cachedVersion {
                    HikingBrowseCacheNotice(date: cachedVersion)
                }
                if let error {
                    Text(error)
                    Button("重新加载") { Task { await load() } }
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

    private func chapterBar(selected: RoutePageSection, navigationBottom: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(RoutePageSection.chapters, id: \.self) { chapter in
                Button { jump(to: chapter, navigationBottom: navigationBottom) } label: {
                    Text(chapter.title)
                        .font(.subheadline.weight(selected == chapter ? .semibold : .medium))
                        .foregroundStyle(selected == chapter ? HikingDiscoveryStyle.forest : Color.secondary)
                        .frame(minWidth: 44, maxWidth: .infinity, minHeight: anchorHeight)
                        .contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            if selected == chapter {
                                Capsule()
                                    .fill(HikingDiscoveryStyle.forest)
                                    .frame(width: 27, height: 2)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected == chapter ? .isSelected : [])
                .accessibilityIdentifier("hikingRoute.chapter.\(chapter.rawValue)")
            }
        }
        .padding(.horizontal, inset)
        .frame(maxWidth: readableWidth)
        .frame(maxWidth: .infinity)
        .background(pageBackground)
        .overlay(alignment: .top) { Divider().allowsHitTesting(false) }
        .overlay(alignment: .bottom) { Divider().allowsHitTesting(false) }
    }

    private func selectedChapter(navigationBottom: CGFloat) -> RoutePageSection {
        if scroll.end > 0, scroll.top >= scroll.end - 2 { return .preparation }
        let readingLine = scroll.top + navigationBottom + anchorHeight + 24
        return RoutePageSection.chapters.last(where: { offsets[$0].map { $0 <= readingLine } ?? false }) ?? .track
    }

    private func jump(to section: RoutePageSection, navigationBottom: CGFloat) {
        guard let offset = offsets[section] else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.28)) {
            position.scrollTo(y: max(0, offset - navigationBottom - anchorHeight))
        }
    }

    private var sectionDivider: some View {
        Rectangle()
            .fill(Color(uiColor: .systemGroupedBackground))
            .frame(height: 8)
            .accessibilityHidden(true)
    }

    private var offlineSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("离线使用")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            HikingRouteSaveActions(route: route, api: api, selectRoute: selectRoute, inline: true)
            Divider()
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text("离线地图")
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
        guard downloaded != nil else { return "下载线路数据后可导入" }
        return hasLocalBaseMap ? "本机已保存底图文件" : "尚未导入底图"
    }

    private func refreshBaseMapStatus() {
        let file = downloaded?.directory.appendingPathComponent("basemap.mbtiles")
        hasLocalBaseMap = file.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    private var shareText: String {
        [route.title, route.destinationName, "第 \(route.versionNo) 版",
         route.demo == true ? "示意线路 · 不可用于实地参考" : nil]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    @Environment(\.dynamicTypeSize) private var typeSize

    @ViewBuilder private var actionBar: some View {
        let lines = route.geometry?.lines.filter { $0.count > 1 } ?? []
        if canNavigateToStart || selectRoute != nil || !lines.isEmpty || fromLiveMap {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 9))
            layout {
                if canNavigateToStart {
                    Button(action: openStart) {
                        actionLabel("导航到起点", icon: "location.fill", primary: false)
                    }.accessibilityIdentifier("hikingRoute.directions")
                }
                if let selectRoute {
                    Button {
                        if let selectableRoute { selectRoute(selectableRoute) }
                    } label: {
                        actionLabel("打开线路地图", icon: "map", primary: true)
                    }
                    .disabled(selectableRoute == nil)
                    .opacity(selectableRoute == nil ? 0.5 : 1)
                    .accessibilityHint(selectableRoute != nil ? "将这条线路带入地图，可在地图中开始记录" :
                        (version == nil && error == nil ? "正在校验线路" : "当前线路暂不可用作参考"))
                    .accessibilityIdentifier("hikingRoute.useAsReference")
                } else if !lines.isEmpty {
                    NavigationLink {
                        HikingRouteDetailMap(route: route, api: api, lines: lines, waypoints: route.waypoints ?? [],
                                             isPartial: route.coverage != "complete", isInteractive: true)
                            .navigationTitle(route.detailTitle).navigationBarTitleDisplayMode(.inline)
                    } label: {
                        actionLabel("打开线路地图", icon: "map", primary: true)
                    }
                } else if fromLiveMap {
                    Button { dismiss() } label: { actionLabel("返回现场地图", icon: "map", primary: true) }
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
            Text("一起出发").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                .padding(.bottom, 12)
            if let banner = route.publicAlbum.last {
                GeometryReader { proxy in
                    HikingRoutePublicThumbnail(api: api, route: route, fileID: banner.thumbnailFileId,
                                               width: proxy.size.width, height: proxy.size.height, showsLoadingStatus: false)
                }.frame(height: 150).clipShape(.rect(cornerRadius: 16)).padding(.bottom, 8)
            }
            NavigationLink {
                HikingPlanDiscoveryView(api: planningAPI, initialRoute: route)
            } label: {
                RouteRelatedRow(title: "寻找同行", symbol: "person.2")
            }
            if planningAPI.accountID != nil {
                NavigationLink {
                    HikingPlanEditorView(api: planningAPI, initialRoute: route)
                } label: {
                    RouteRelatedRow(title: "发起徒步计划", symbol: "calendar.badge.plus")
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
                Text("\(route.title) · 第 \(route.versionNo) 版").font(.subheadline).foregroundStyle(.secondary)
                HikingPublisherRow(api: api, versionID: route.versionId, selectRoute: selectRoute)
                    .id(route.versionId)
                if route.versionNo > 1 {
                    NavigationLink {
                        HikingRouteVersionComparisonView(api: api, route: route)
                    } label: {
                        RouteRelatedRow(title: "版本对比", symbol: "arrow.left.arrow.right")
                    }.accessibilityIdentifier("hikingRoute.compareVersions")
                }
                CommunityReportButton(api: api, target: route.id, photos: route.publicAlbum.map(\.fileId))
                    .font(.footnote)
            }.padding(.vertical, 10)
        } label: {
            Label("线路信息", systemImage: "info.circle").frame(minHeight: 44)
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

private enum RoutePageSection: String {
    case overview, anchors, track, traffic, preparation, offline

    static let chapters: [Self] = [.track, .traffic, .preparation]

    var title: String {
        switch self {
        case .track: "轨迹"
        case .traffic: "交通"
        case .preparation: "行前"
        case .offline: "离线使用"
        case .overview, .anchors: "线路详情"
        }
    }
}

private struct RoutePageScroll: Equatable {
    var top: CGFloat = 0
    var end: CGFloat = 0
}

private struct RoutePageOffsetKey: PreferenceKey {
    static let space = "hikingRouteDetailContent"
    static let defaultValue: [RoutePageSection: CGFloat] = [:]

    static func reduce(value: inout [RoutePageSection: CGFloat], nextValue: () -> [RoutePageSection: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private extension View {
    func routePageOffset(_ section: RoutePageSection) -> some View {
        background {
            GeometryReader { geometry in
                Color.clear.preference(
                    key: RoutePageOffsetKey.self,
                    value: [section: geometry.frame(in: .named(RoutePageOffsetKey.space)).minY]
                )
            }
        }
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
    @State private var isFavorite: Bool?
    @State private var isUpdating = false
    @State private var message: String?

    private var label: String {
        if api.accountID == nil { return "登录后可收藏线路" }
        return isFavorite == true ? "取消收藏" : "收藏线路"
    }

    var body: some View {
        Button {
            if api.accountID == nil {
                message = "登录后可收藏线路。"
            } else {
                Task { await toggleFavorite() }
            }
        } label: {
            Image(systemName: isFavorite == true ? "bookmark.fill" : "bookmark")
        }
        .disabled(isUpdating)
        .accessibilityLabel(label)
        .accessibilityIdentifier("hikingRoute.favorite")
        .task {
            guard api.accountID != nil else { return }
            let result = try? await api.isFavorite(routeID)
            if !Task.isCancelled, !isUpdating, isFavorite == nil { isFavorite = result }
        }
        .alert("线路收藏", isPresented: Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } }
        )) {
            Button("好", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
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
            message = error.localizedDescription
        }
    }
}
