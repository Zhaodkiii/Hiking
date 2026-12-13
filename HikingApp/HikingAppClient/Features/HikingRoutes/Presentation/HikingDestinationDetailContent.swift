import SwiftUI

struct HikingDestinationDetailContent: View {
    let api: DestinationAPI
    let destination: HikingDestination
    @Binding var relation: PlaceRelation
    let refreshID: UUID
    let region: String?
    let cachedAt: Date?
    let detailError: String?
    let routes: [HikingPublishedRoute]
    let routeCursor: String?
    let cachedRoutes: Date?
    let routeError: String?
    let loading: Bool
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    let showAll: (HikingDiscoveryRouteFilters, Bool) -> Void
    let retryDetail: () -> Void
    let retryRoutes: () -> Void

    @Environment(\.hikingPlanningActions) private var planning
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position = ScrollPosition(y: 0)
    @State private var offsets: [Chapter: CGFloat] = [:]
    @State private var reading: Chapter = .routes
    @State private var requestedChapter: Chapter?
    private var active: Chapter { requestedChapter ?? reading }
    @State private var compact = false
    @State private var pinned = false
    @State private var shortcut: Shortcut?
    @State private var showsFilters = false
    @State private var appliedFilters: HikingDiscoveryRouteFilters?
    private enum Shortcut: Hashable { case map, plans }
    @ScaledMetric(relativeTo: .subheadline) private var tabHeight: CGFloat = 45

    private enum Chapter: String, Hashable {
        case routes = "线路", sights = "景观", map = "地图", travel = "出行"
        case plans = "同行", updates = "动态"
    }

    private struct Anchors: PreferenceKey {
        static var defaultValue: [Chapter: CGFloat] { [:] }
        static func reduce(value: inout [Chapter: CGFloat], nextValue: () -> [Chapter: CGFloat]) {
            value.merge(nextValue(), uniquingKeysWith: { _, new in new })
        }
    }

    private var hasMap: Bool {
        destination.center != nil || destination.geometry != nil ||
            destination.guide?.sights.contains { $0.coordinate != nil } == true ||
            destination.guide?.services.contains { $0.coordinate != nil } == true ||
            routes.contains { $0.geometry?.lines.contains { $0.count >= 2 } == true }
    }

    private var chapters: [Chapter] {
        let guide = destination.guide
        var result: [Chapter] = [.routes]
        if guide?.sights.isEmpty == false { result.append(.sights) }
        if hasMap { result.append(.map) }
        if hasTravel || hasTransport { result.append(.travel) }
        if planning.api != nil { result.append(.plans) }
        if guide?.updates.isEmpty == false { result.append(.updates) }
        return result
    }

    private var hasTravel: Bool {
        destination.guide?.season != nil || destination.guide?.bestMonths.isEmpty == false ||
            destination.forecastAvailable == true
    }

    private var hasTransport: Bool {
        destination.guide?.transport != nil || destination.guide?.services.isEmpty == false
    }

    private var tabs: [Chapter] { chapters.filter { $0 != .updates } }
    private var barHeight: CGFloat { tabs.count > 1 ? max(45, tabHeight) : 0 }

    var body: some View {
        GeometryReader { container in
            let tabs = self.tabs, barHeight = self.barHeight
            let top = container.safeAreaInsets.top
            let photoHeight = max(top + 155, min(340, container.size.width * 279 / 355))
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HikingDestinationDetailCover(destination: destination, region: region, height: photoHeight)
                    HikingDestinationDetailOverview(destination: destination)
                    HikingChatEntry(destinationID: destination.id)
                        .padding(.horizontal, 18).padding(.bottom, 19)
                    if let cachedAt { HikingBrowseCacheNotice(date: cachedAt).padding([.horizontal, .bottom], 20) }
                    if let detailError { failure(detailError, retry: retryDetail) }
                    if barHeight > 0 {
                        chapterBar(top: top).opacity(pinned ? 0 : 1).accessibilityHidden(pinned)
                    }
                    ForEach(chapters, id: \.self) { chapter in
                        if chapter != .routes {
                            Color(uiColor: .systemGroupedBackground).frame(height: 8)
                        }
                        VStack(spacing: 0) {
                            section(chapter)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background {
                            GeometryReader { proxy in
                                Color.clear.preference(key: Anchors.self, value: [
                                    chapter: proxy.frame(in: .named("destinationContent")).minY
                                ])
                            }
                        }
                    }
                }
                .coordinateSpace(name: "destinationContent")
                .onPreferenceChange(Anchors.self) { offsets = $0 }
            }
            .scrollPosition($position)
            .onScrollGeometryChange(for: ReadingState.self) { geometry in
                let y = geometry.visibleRect.minY + top
                let readingLine = y + barHeight + 32
                let atEnd = geometry.visibleRect.maxY >= geometry.contentSize.height - 1
                let selected = tabs.last { (offsets[$0] ?? .infinity) <= readingLine } ?? .routes
                return ReadingState(
                    compact: y >= photoHeight,
                    pinned: y + barHeight >= (offsets[.routes] ?? .infinity),
                    active: atEnd ? (tabs.last ?? .routes) : selected
                )
            } action: { _, state in
                compact = state.compact
                pinned = state.pinned
                reading = state.active
            }
            .onScrollPhaseChange { _, phase in
                // Short final sections share the same maximum scroll offset.
                if phase == .interacting { requestedChapter = nil }
            }
            .onChange(of: tabs) { _, tabs in
                if let requestedChapter, !tabs.contains(requestedChapter) { self.requestedChapter = nil }
            }
            .ignoresSafeArea(.container, edges: .top)
            .overlay(alignment: .top) {
                if pinned && barHeight > 0 { chapterBar(top: top) }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle(compact ? destination.name : "")
        .toolbarBackground(compact ? .visible : .hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                moreMenu
            }
        }
        .tint(HikingDiscoveryStyle.forest)
        .navigationDestination(item: $shortcut) { item in
            switch item {
            case .map:
                HikingRouteBrowseMap(api: api, routes: routes, title: "地图选线", selectRoute: selectRoute,
                                     destination: destination, routeCursor: routeCursor, filters: .init(relation: relation))
            case .plans:
                if let planningAPI = planning.api {
                    ScrollView {
                        OutingCalendar(api: planningAPI, place: .init(id: destination.id, name: destination.name))
                    }.navigationTitle(destination.name + "同行")
                }
            }
        }
        .sheet(isPresented: $showsFilters, onDismiss: {
            guard let appliedFilters else { return }
            self.appliedFilters = nil
            showAll(appliedFilters, false)
        }) {
            HikingDiscoveryFilterSheet(draft: .init()) { appliedFilters = $0 }
        }
    }

    private struct ReadingState: Equatable {
        let compact: Bool
        let pinned: Bool
        let active: Chapter
    }

    private var shareText: String {
        var lines = [destination.name]
        if let region { lines.append(region) }
        if let summary = destination.summary { lines.append(summary) }
        if let center = destination.center {
            lines.append("https://maps.apple.com/?ll=\(center.latitude),\(center.longitude)")
        }
        return lines.joined(separator: "\n")
    }

    @ViewBuilder
    private func section(_ chapter: Chapter) -> some View {
        switch chapter {
        case .routes:
            PlaceRelationPicker(selection: $relation).padding(.horizontal, 18).padding(.top, 14)
            if let owner = api.accountID {
                HikingPlaceActivities(api: api, destination: destination.id, relation: relation)
                    .id("\(owner)-\(destination.id)-\(relation.rawValue)-\(refreshID)")
            }
            if let cachedRoutes { HikingBrowseCacheNotice(date: cachedRoutes).padding(.horizontal, 20) }
            if loading {
                ProgressView("正在加载线路").padding(24).frame(maxWidth: .infinity)
            } else if let routeError {
                failure(routeError, retry: retryRoutes)
            } else if routes.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("公开线路").font(.headline)
                    Text(relation == .all ? "这里暂时没有公开线路。" : "没有符合此条件的公开线路。").foregroundStyle(.secondary)
                    if destination.center != nil {
                        Button("查看附近起点") { showAll(.init(), true) }
                    }
                }.padding(20)
            } else {
                HikingDestinationRoutesSection(api: api, destination: destination, routes: routes,
                                               selectRoute: selectRoute, showAll: { showAll($0, false) },
                                               showNearby: { showAll(.init(), true) })
            }
        case .sights:
            HikingDestinationSights(destination: destination, api: api, selectRoute: selectRoute)
        case .map:
            HikingDestinationMapSection(api: api, destination: destination, routes: routes,
                                            selectRoute: selectRoute, routeCursor: routeCursor, relation: relation)
        case .travel:
            if hasTravel { HikingDestinationTravel(destination: destination, api: api) }
            if hasTransport { HikingDestinationTransport(destination: destination) }
        case .plans:
            HikingDestinationPlans(destination: destination)
        case .updates:
            HikingDestinationUpdates(destination: destination)
        }
    }

    private func failure(_ message: String, retry: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(message).font(.subheadline).foregroundStyle(.secondary)
            Button("重试", action: retry).frame(minHeight: 44)
        }.padding(20)
    }

    private func chapterBar(top: CGFloat) -> some View {
        ViewThatFits(in: .horizontal) {
            chapterButtons(top: top)
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    chapterButtons(top: top)
                }
                .scrollIndicators(.hidden)
                .onChange(of: active) { reader.scrollTo(active, anchor: .center) }
            }
        }
        .frame(height: barHeight)
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .bottom) { Divider() }
    }

    private func chapterButtons(top: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(tabs, id: \.self) { chapter in
                if chapter != tabs.first { Spacer(minLength: 12) }
                Button {
                    guard let start = offsets[chapter] else { return }
                    requestedChapter = chapter
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.28)) {
                        position.scrollTo(y: max(0, start - top - barHeight + 1))
                    }
                } label: {
                    Text(chapter.rawValue)
                        .font(.subheadline.weight(active == chapter ? .bold : .medium))
                        .foregroundStyle(active == chapter ? HikingDiscoveryStyle.forest : Color.secondary)
                        .fixedSize()
                        .frame(minWidth: 44, minHeight: barHeight)
                        .contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            if active == chapter {
                                Rectangle().fill(Color(red: 0.08, green: 0.5, blue: 0.33)).frame(width: 28, height: 3)
                            }
                        }
                }
                .id(chapter)
                .buttonStyle(.plain)
                .accessibilityAddTraits(active == chapter ? .isSelected : [])
            }
        }
        .padding(.horizontal, 10)
    }

    private var moreMenu: some View {
        Menu {
            HikingDestinationDetailBookmark(api: api, destination: destination)
                .id("\(api.baseURL)-\(String(describing: api.accountID))-\(destination.id)")
            ShareLink(item: shareText) { Label("分享地点", systemImage: "square.and.arrow.up") }
            Divider()
            let nearby = routes.isEmpty && !loading && routeError == nil && destination.center != nil
            Button { showAll(.init(), nearby) } label: {
                Label(nearby ? "附近线路" : "选择线路", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
            }
            .disabled(!loading && routes.isEmpty && !nearby && routeError == nil)
            if !routes.isEmpty {
                Button { showsFilters = true } label: {
                    Label("筛选线路", systemImage: "slider.horizontal.3")
                }
                .accessibilityIdentifier("hikingDiscovery.filters")
            }
            if hasMap {
                Button { shortcut = .map } label: {
                    Label(routes.isEmpty ? "地点地图" : "地图选线", systemImage: "map")
                }
                .accessibilityIdentifier("hikingDiscovery.routeMap")
            }
            if planning.api != nil {
                Button { shortcut = .plans } label: {
                    Label("找同行", systemImage: "person.2")
                }
            }
            Section("地点概览") {
                if let elevation = destination.guide?.highestElevationM {
                    Text("最高海拔 \(elevation) 米")
                }
                Text("徒步线路 \(max(routes.count, destination.publishedRouteCount)) 条")
                if let count = destination.guide?.sights.count, count > 0 {
                    Text("特色景观 \(count) 处")
                }
            }
        } label: {
            Label("更多", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
                .font(.headline.weight(.semibold))
        }
        .accessibilityIdentifier("hikingDiscovery.more")
    }
}
