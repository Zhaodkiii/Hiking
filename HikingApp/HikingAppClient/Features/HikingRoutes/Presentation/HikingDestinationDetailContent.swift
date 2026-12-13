import SwiftUI

struct HikingDestinationDetailContent: View {
    let api: DestinationAPI
    let destination: HikingDestination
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
    @ScaledMetric(relativeTo: .subheadline) private var tabHeight: CGFloat = 45

    private enum Chapter: String, Hashable {
        case routes = "线路", sights = "景观", map = "地图", travel = "出行"
        case transport = "交通", plans = "同行", updates = "动态"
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
        if guide?.season != nil || guide?.bestMonths.isEmpty == false || destination.forecastAvailable == true {
            result.append(.travel)
        }
        if guide?.transport != nil || guide?.services.isEmpty == false { result.append(.transport) }
        if planning.api != nil { result.append(.plans) }
        if guide?.updates.isEmpty == false { result.append(.updates) }
        return result
    }

    private var tabs: [Chapter] { chapters.filter { $0 != .updates } }
    private var barHeight: CGFloat { tabs.count > 1 ? max(45, tabHeight) : 0 }

    var body: some View {
        GeometryReader { container in
            let tabs = self.tabs, barHeight = self.barHeight
            let top = container.safeAreaInsets.top
            let photoHeight = max(330, top + 160)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HikingDestinationDetailCover(destination: destination, region: region, height: photoHeight)
                    HikingDestinationDetailOverview(destination: destination)
                    HikingChatEntry(destinationID: destination.id)
                        .padding(.horizontal, 20).padding(.bottom, 14)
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
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle(compact ? destination.name : "")
        .toolbarBackground(compact ? .visible : .hidden, for: .navigationBar)
        .toolbarVisibility(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                HikingDestinationDetailBookmark(api: api, destination: destination)
                    .id("\(api.baseURL)-\(String(describing: api.accountID))-\(destination.id)")
                ShareLink(item: shareText) { Label("分享地点", systemImage: "square.and.arrow.up") }
            }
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
            if let cachedRoutes { HikingBrowseCacheNotice(date: cachedRoutes).padding(.horizontal, 20) }
            if loading {
                ProgressView("正在加载线路").padding(24).frame(maxWidth: .infinity)
            } else if let routeError {
                failure(routeError, retry: retryRoutes)
            } else if routes.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("徒步线路").font(.title2.bold())
                    Text("这里暂时没有公开线路。").foregroundStyle(.secondary)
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
                                            selectRoute: selectRoute, routeCursor: routeCursor)
        case .travel:
            HikingDestinationTravel(destination: destination, api: api)
        case .transport:
            HikingDestinationTransport(destination: destination)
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
        .overlay(alignment: .top) { Divider() }
        .overlay(alignment: .bottom) { Divider() }
    }

    private func chapterButtons(top: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(tabs, id: \.self) { chapter in
                Button {
                    guard let start = offsets[chapter] else { return }
                    requestedChapter = chapter
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.28)) {
                        position.scrollTo(y: max(0, start - top - barHeight + 1))
                    }
                } label: {
                    Text(chapter.rawValue)
                        .font(.subheadline.weight(active == chapter ? .semibold : .medium))
                        .foregroundStyle(active == chapter ? Color(uiColor: .systemBlue) : Color.secondary)
                        .fixedSize()
                        .frame(minWidth: max(48, tabHeight * 1.1), maxWidth: .infinity, minHeight: barHeight)
                        .contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            if active == chapter {
                                Capsule().fill(.tint).frame(width: 27, height: 2)
                            }
                        }
                }
                .id(chapter)
                .buttonStyle(.plain)
                .accessibilityAddTraits(active == chapter ? .isSelected : [])
            }
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                if hasMap {
                    NavigationLink {
                        HikingRouteBrowseMap(api: api, routes: routes, title: "地图选线",
                                             selectRoute: selectRoute, destination: destination, routeCursor: routeCursor)
                    } label: { shortcut("map", routes.isEmpty ? "地点地图" : "地图选线") }
                    .accessibilityIdentifier("hikingDiscovery.routeMap")
                }
                if let planningAPI = planning.api {
                    NavigationLink {
                        HikingPlanDiscoveryView(api: planningAPI, initialDestination: destination)
                    } label: { shortcut("person.2", "找同行") }
                }
                let nearby = routes.isEmpty && !loading && routeError == nil && destination.center != nil
                Button { showAll(.init(), nearby) } label: {
                    Text(nearby ? "附近线路" : "选择线路").font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(!loading && routes.isEmpty && !nearby && routeError == nil)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
        }
        .background(.bar)
    }

    private func shortcut(_ symbol: String, _ title: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 20, weight: .medium))
            Text(title).font(.caption)
        }.frame(width: 68).frame(minHeight: 51)
    }
}
