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
    let cachedRoutes: Date?
    let routeError: String?
    let loading: Bool
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    let showAll: (HikingDiscoveryRouteFilters, Bool) -> Void
    let retryDetail: () -> Void
    let retryRoutes: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position = ScrollPosition(edge: .top)
    @State private var active: Chapter = .plans
    @State private var tabOffset: CGFloat?
    @State private var compact = false
    @State private var pinned = false
    @State private var showsFilters = false
    @State private var appliedFilters: HikingDiscoveryRouteFilters?
    @ScaledMetric(relativeTo: .body) private var tabHeight: CGFloat = 48

    private enum Chapter: String, CaseIterable {
        case plans = "同行", routes = "线路", sights = "景观"
    }

    var body: some View {
        GeometryReader { container in
            let top = container.safeAreaInsets.top
            let photoHeight = max(top + 115, min(340, container.size.width * 0.67))
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HikingDestinationDetailCover(destination: destination, region: region, height: photoHeight)
                    HikingDestinationDetailOverview(destination: destination)
                    HikingChatEntry(destinationID: destination.id,
                                    map: DestinationMapContext(destination: destination, routes: routes,
                                                               selectRoute: selectRoute,
                                                               relation: relation))
                        .padding(.horizontal, 16).padding(.bottom, 8)
                    if let cachedAt { HikingBrowseCacheNotice(date: cachedAt).padding([.horizontal, .bottom], 20) }
                    if let detailError { failure(detailError, retry: retryDetail) }
                    chapterBar(top: top)
                        .opacity(pinned ? 0 : 1).accessibilityHidden(pinned)
                        .onGeometryChange(for: CGFloat.self) {
                            $0.frame(in: .named("destinationContent")).minY
                        } action: { tabOffset = $0 }
                    VStack(alignment: .leading, spacing: 0) {
                        // Keep the selected day and month alive while browsing other tabs.
                        OutingCalendar(api: api, place: .init(id: destination.id, name: destination.name))
                            .id("\(destination.id)-\(api.accountID ?? 0)")
                            .frame(height: active == .plans ? nil : 0, alignment: .top)
                            .clipped()
                            .allowsHitTesting(active == .plans)
                            .accessibilityHidden(active != .plans)
                        if active == .routes { routeSection }
                        if active == .sights {
                            HikingDestinationSights(destination: destination, api: api, selectRoute: selectRoute)
                            if destination.guide?.updates.isEmpty == false { HikingDestinationUpdates(destination: destination) }
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: max(0, container.size.height - tabHeight + 2),
                           alignment: .topLeading)
                }
                .coordinateSpace(name: "destinationContent")
            }
            .scrollPosition($position)
            .onScrollGeometryChange(for: ReadingState.self) { geometry in
                let y = geometry.visibleRect.minY + top
                return ReadingState(compact: y >= photoHeight, pinned: y >= (tabOffset ?? .infinity) - 0.5)
            } action: { _, state in
                compact = state.compact
                pinned = state.pinned
            }
            .ignoresSafeArea(.container, edges: .top)
            .overlay(alignment: .top) {
                if pinned { chapterBar(top: top) }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle(compact ? destination.name : "")
        .toolbarBackground(compact ? .visible : .hidden, for: .navigationBar)
        .toolbarVisibility(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ShareLink(item: shareText) { Label("分享地点", systemImage: "square.and.arrow.up") }
                HikingDestinationDetailBookmark(api: api, destination: destination)
                    .id("\(api.baseURL)-\(String(describing: api.accountID))-\(destination.id)")
            }
        }
        .tint(HikingDiscoveryStyle.forest)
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
    private var routeSection: some View {
        HStack(spacing: 12) {
            Menu {
                Picker("与地点的关系", selection: $relation) {
                    ForEach(PlaceRelation.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } label: {
                HStack {
                    Text(relation == .all ? "全部线路" : relation.title)
                    Image(systemName: "chevron.down").font(.caption.bold())
                }
            }
            Button { showsFilters = true } label: { Label("筛选", systemImage: "slider.horizontal.3") }
                .accessibilityIdentifier("hikingDiscovery.filters")
        }
        .font(.subheadline.weight(.medium))
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .padding(.horizontal, 18).padding(.top, 16)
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
        if let owner = api.accountID {
            Divider()
            HikingPlaceActivities(api: api, destination: destination.id, relation: relation)
                .id("\(owner)-\(destination.id)-\(relation.rawValue)-\(refreshID)")
        }
    }

    private func failure(_ message: String, retry: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(message).font(.subheadline).foregroundStyle(.secondary)
            Button("重试", action: retry).frame(minHeight: 44)
        }.padding(20)
    }

    private func chapterBar(top: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(Chapter.allCases, id: \.self) { chapter in
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) {
                        active = chapter
                        if let tabOffset { position.scrollTo(y: max(0, tabOffset - top + 1)) }
                    }
                } label: {
                    Text(chapter.rawValue)
                        .font(.body.weight(active == chapter ? .bold : .medium))
                        .foregroundStyle(active == chapter ? HikingDiscoveryStyle.forest : Color.primary)
                        .frame(maxWidth: .infinity, minHeight: tabHeight)
                        .contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            if active == chapter {
                                Capsule().fill(HikingDiscoveryStyle.forest).frame(height: 3)
                                    .padding(.horizontal, 14)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("destination.tab.\(chapter.rawValue)")
                .accessibilityAddTraits(active == chapter ? .isSelected : [])
            }
        }
        .padding(.horizontal, 8)
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .bottom) { Divider() }
    }
}
