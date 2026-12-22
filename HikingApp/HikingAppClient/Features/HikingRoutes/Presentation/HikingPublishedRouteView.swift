import SwiftUI

struct HikingPublishedRouteView: View {
    let api: DestinationAPI
    let initial: HikingPublishedRoute
    var selectRoute: ((HikingPublishedRoute) -> Void)?
    var fromLiveMap = false

    @Environment(\.dismiss) private var dismiss

    @Environment(\.hikingPlanningActions) private var planning
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var offline = HikingOfflineRouteStore.shared
    @State private var version: HikingPublishedRoute?
    @State private var cachedVersion: Date?
    @State private var unavailable = false
    @State private var isLoading = false
    @State private var hasLocalBaseMap = false
    @State private var error: String?
    @State private var position = ScrollPosition(edge: .top)
    @State private var scroll = RoutePageScroll()
    @State private var offsets: [RoutePageSection: CGFloat] = [:]

    private let anchorHeight: CGFloat = 45
    private let inset: CGFloat = 20
    private let readableWidth: CGFloat = 660
    private let pageBackground = Color(uiColor: .systemBackground)

    private var route: HikingPublishedRoute { version ?? initial }
    private var blocked: Bool {
        guard let id = UUID(uuidString: initial.id), let versionID = UUID(uuidString: initial.versionId) else { return false }
        return HikingRouteAccess.isBlocked(routeID: id, server: api.baseURL) ||
               HikingRouteAccess.isBlocked(versionID: versionID, server: api.baseURL)
    }

    private var downloaded: HikingDownloadedRoute? { offline.downloaded(route, server: api.baseURL) }

    private var selectableRoute: HikingPublishedRoute? {
        guard cachedVersion == nil, error == nil, let version, version.demo != true,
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
            .navigationTitle(unavailable || blocked ? "线路详情" : (compact ? route.title : ""))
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
        .task(id: initial.versionId) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .hikingRouteAccessRevoked)) { note in
            guard let id = note.object as? UUID,
                  id == UUID(uuidString: initial.id) || id == UUID(uuidString: initial.versionId) else { return }
            version = nil
            unavailable = true
        }
        .onAppear(perform: refreshBaseMapStatus)
        .onChange(of: downloaded?.directory) { refreshBaseMapStatus() }
    }

    private func detailPage(navigationBottom: CGFloat) -> some View {
        let content = HikingRouteDetailContent(
            route: route,
            api: api,
            isLoading: version == nil && error == nil,
            canNavigateToStart: canNavigateToStart,
            openStart: openStart
        )
        let pinned = offsets[.anchors].map { scroll.top >= $0 - navigationBottom } ?? false
        let selected = selectedChapter(navigationBottom: navigationBottom)

        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                content.cover
                VStack(alignment: .leading, spacing: 0) {
                    content.overview(selectRoute: selectRoute)
                        .routePageOffset(.overview)
                    versionStatus
                    if selectRoute != nil {
                        liveMapAction.padding(.horizontal, inset).padding(.bottom, 12)
                    }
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
                        CommunityReportButton(api: api, target: route.id, photos: route.publicAlbum.map(\.fileId))
                            .font(.footnote).padding()
                    }
                    if hasRelatedActions {
                        sectionDivider
                        relatedSection
                    }
                }
                .frame(maxWidth: readableWidth)
                .frame(maxWidth: .infinity)
            }
            .coordinateSpace(name: RoutePageOffsetKey.space)
            .onPreferenceChange(RoutePageOffsetKey.self) { offsets = $0 }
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
            actionBar(navigationBottom: navigationBottom)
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
        HStack(spacing: 28) {
            ForEach(RoutePageSection.chapters, id: \.self) { chapter in
                Button { jump(to: chapter, navigationBottom: navigationBottom) } label: {
                    Text(chapter.title)
                        .font(.subheadline.weight(selected == chapter ? .semibold : .medium))
                        .foregroundStyle(selected == chapter ? HikingDiscoveryStyle.forest : Color.secondary)
                        .frame(minWidth: 44, minHeight: anchorHeight)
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
            Spacer(minLength: 0)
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
                    Text("离线底图")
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
        guard downloaded != nil else { return "下载线路包后可单独导入" }
        return hasLocalBaseMap ? "本机已保存底图文件" : "尚未导入底图"
    }

    private func refreshBaseMapStatus() {
        let file = downloaded?.directory.appendingPathComponent("basemap.mbtiles")
        hasLocalBaseMap = file.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    private var hasRelatedActions: Bool {
        route.demo != true && (route.versionNo > 1 || (route.coverage == "complete" && planning.api != nil))
    }

    private var relatedSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("版本与同行")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 8)
            if route.versionNo > 1 {
                NavigationLink {
                    HikingRouteVersionComparisonView(api: api, route: route)
                } label: {
                    relatedRow("版本对比", symbol: "arrow.left.arrow.right")
                }
                .accessibilityIdentifier("hikingRoute.compareVersions")
            }
            if let planningAPI = planning.api, route.coverage == "complete" {
                NavigationLink {
                    HikingPlanDiscoveryView(api: planningAPI, initialRoute: route)
                } label: {
                    relatedRow("查找走这条线路的同行", symbol: "person.2")
                }
                if planningAPI.accountID != nil {
                    NavigationLink {
                        HikingPlanEditorView(api: planningAPI, initialRoute: route)
                    } label: {
                        relatedRow("用这条线路发起计划", symbol: "calendar.badge.plus")
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, inset)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func relatedRow(_ title: String, symbol: String) -> some View {
        HStack {
            Label(title, systemImage: symbol)
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private var shareText: String {
        [route.title, route.destinationName, "第 \(route.versionNo) 版",
         route.demo == true ? "示意线路 · 不可用于实地参考" : nil]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private func roundButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 45, height: 45)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private var liveMapAction: some View {
        if fromLiveMap {
            Button { dismiss() } label: {
                Label("返回现场地图", systemImage: "map")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
        } else if let id = route.destinationId {
            HikingChatEntry(destinationID: id, map: DestinationMapContext(
                destination: nil, routes: [route], selectRoute: selectRoute))
        }
    }

    private func actionBar(navigationBottom: CGFloat) -> some View {
        VStack(spacing: 0) {
            Divider()
            GlassEffectContainer(spacing: 9) {
                HStack(spacing: 9) {
                    roundButton("arrow.down.to.line", label: "查看离线下载") {
                        jump(to: .offline, navigationBottom: navigationBottom)
                    }
                    .foregroundStyle(HikingDiscoveryStyle.forest)
                    .accessibilityIdentifier("hikingRoute.offlineShortcut")
                    if canNavigateToStart || (selectRoute != nil && version == nil && error == nil) {
                        Button(action: openStart) {
                            Text("前往起点")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(minWidth: 72, minHeight: 42)
                        }
                        .buttonStyle(.glass)
                        .disabled(!canNavigateToStart)
                        .accessibilityIdentifier("hikingRoute.directions")
                    }
                    if let selectRoute {
                        Button {
                            guard let selectableRoute else { return }
                            selectRoute(selectableRoute)
                        } label: {
                            Label("进入记录地图", systemImage: "figure.hiking")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.72)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 42)
                        }
                        .buttonStyle(.glassProminent)
                        .disabled(selectableRoute == nil)
                        .accessibilityHint(selectableRoute != nil ? "将这条线路带入地图，可在地图中开始记录" :
                            (version == nil && error == nil ? "正在校验线路" : "当前线路暂不可用作参考"))
                        .accessibilityIdentifier("hikingRoute.useAsReference")
                    } else if fromLiveMap || route.destinationId != nil {
                        liveMapAction
                    } else {
                        Spacer(minLength: 0)
                    }
                }
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .frame(maxWidth: 500)
            }
            .padding(.horizontal, 15)
            .padding(.top, 7)
            .padding(.bottom, 3)
        }
        .background(.bar)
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
