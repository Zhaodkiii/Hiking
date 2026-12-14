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

    @State private var compact = false
    @State private var showsFilters = false
    @State private var appliedFilters: HikingDiscoveryRouteFilters?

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
                    OutingCalendar(api: api, place: .init(id: destination.id, name: destination.name))
                        .id("\(destination.id)-\(api.accountID ?? 0)")
                    Divider().padding(.horizontal, 18)
                    routeSection
                    Divider().padding(.horizontal, 18)
                    HikingDestinationSights(destination: destination, api: api, selectRoute: selectRoute)
                    if destination.guide?.updates.isEmpty == false {
                        HikingDestinationUpdates(destination: destination)
                    }
                }
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.visibleRect.minY + top >= photoHeight
            } action: { _, isCompact in
                compact = isCompact
            }
            .ignoresSafeArea(.container, edges: .top)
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
        PlaceRelationPicker(selection:$relation).padding(.horizontal,18).padding(.top,16)
        if let owner = api.accountID {
            HikingPlaceActivities(api:api,destination:destination.id,relation:relation)
                .id("\(owner)-\(destination.id)-\(relation.rawValue)-\(refreshID)")
            Divider()
        }
        HStack{
            Spacer()
            Button("筛选公开线路",systemImage:"line.3.horizontal.decrease"){showsFilters=true}
                .font(.subheadline).buttonStyle(.glass)
                .accessibilityIdentifier("hikingDiscovery.filters")
        }.padding(.horizontal,18).padding(.top,8)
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
    }

    private func failure(_ message: String, retry: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(message).font(.subheadline).foregroundStyle(.secondary)
            Button("重试", action: retry).frame(minHeight: 44)
        }.padding(20)
    }
}
