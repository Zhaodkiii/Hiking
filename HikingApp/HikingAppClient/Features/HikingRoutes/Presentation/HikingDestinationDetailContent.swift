import SwiftUI
import MapKit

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

    var sampleVisits: [PlazaVisit]? = nil
    var openSample = false
    @State private var weather = HikingRouteWeather()
    @State private var more = false
    @State private var compact = false

    var body: some View {
        GeometryReader { container in
            let top = container.safeAreaInsets.top
            let photoHeight = max(top + 115, min(340, container.size.width * 0.67))
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    DestinationPlazaHeader(destination:destination,region:region,routes:sampleVisits == nil ? routes : Array(routes.prefix(3)),relation:relation,
                                           height:photoHeight,selectRoute:selectRoute,showInfo:{ more = true })
                    if let cachedAt { HikingBrowseCacheNotice(date: cachedAt).padding([.horizontal, .bottom], 20) }
                    if let detailError { failure(detailError, retry: retryDetail) }
                    PlazaWindow(api:api,place:.init(id:destination.id,name:destination.name),routes:routes,
                                selectRoute:selectRoute,sample:sampleVisits,startExpanded:openSample)
                        .id("\(destination.id)-\(api.accountID ?? 0)")
                    routeSection
                    if let center = destination.center {
                        Divider()
                        HikingRouteWeatherCard(weather:weather,atPlace:true,samplePlace:sampleVisits != nil)
                            .padding(18).task(id:"\(destination.id)-\(weather.retry)") {
                                if sampleVisits == nil { await weather.load(center) }
                            }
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
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ShareLink(item: shareText) { Label(L10n.ui("分享地点"), systemImage: "square.and.arrow.up") }
                HikingDestinationDetailBookmark(api: api, destination: destination)
                    .id("\(api.baseURL)-\(String(describing: api.accountID))-\(destination.id)")
            }
        }
        .tint(HikingDiscoveryStyle.forest)
        .sheet(isPresented:Binding(get:{weather.selected != nil},set:{if !$0 {weather.selected = nil}})) {
            HikingRouteWeatherCard(weather:weather,expanded:true,atPlace:true)
        }
        .navigationDestination(isPresented:$more) {
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    if let region { Text(region).foregroundStyle(.secondary).padding(.horizontal,18) }
                    HikingDestinationDetailOverview(destination:destination)
                    if api.accountID != nil {
                        HikingPlaceActivities(api:api,destination:destination.id,relation:relation).id(refreshID)
                    }
                    HikingDestinationSights(destination:destination,api:api,selectRoute:selectRoute)
                    if destination.guide?.updates.isEmpty == false {
                        HikingDestinationUpdates(destination:destination)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,16)
            }.navigationTitle(destination.name).navigationBarTitleDisplayMode(.inline)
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

        if let cachedRoutes { HikingBrowseCacheNotice(date: cachedRoutes).padding(.horizontal, 20) }
        if loading {
            ProgressView(L10n.ui("正在加载线路")).padding(24).frame(maxWidth: .infinity)
        } else if let routeError {
            failure(routeError, retry: retryRoutes)
        } else if routes.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.ui("徒步线路")).font(.title.bold())
                Text(relation == .all ? L10n.ui("这里暂时没有公开线路。") : L10n.ui("没有符合此条件的公开线路。")).foregroundStyle(.secondary)
                if destination.center != nil {
                    Button(L10n.ui("查看附近起点")) { showAll(.init(), true) }
                }
            }.padding(20)
        } else {
            HikingDestinationRoutesSection(api: api, destination: destination, routes: routes,
                                           selectRoute: selectRoute, showAll: { showAll($0, false) }, sample:sampleVisits != nil)
        }
    }

    private func failure(_ message: String, retry: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(message).font(.subheadline).foregroundStyle(.secondary)
            Button(L10n.ui("重试"), action: retry).frame(minHeight: 44)
        }.padding(20)
    }
}

private struct DestinationPlazaHeader: View {
    let destination: HikingDestination
    let region: String?
    let routes: [HikingPublishedRoute]
    let relation: PlaceRelation
    let height: CGFloat
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    let showInfo: () -> Void
    @State private var gallery = false
    @State private var photo = 0
    @Namespace private var transition

    var body: some View {
        VStack(spacing:0) {
            ZStack(alignment:.bottomTrailing) {
                HikingChatEntry(destinationID:destination.id,
                    map:DestinationMapContext(destination:destination,routes:routes,
                                              selectRoute:selectRoute,relation:relation,heroHeight:height))
                if let url = destination.galleryPhotos.first {
                    Button { gallery = true } label: {
                        DestinationPhoto(url:url).frame(width:85,height:70)
                            .clipShape(.rect(cornerRadius:15))
                            .overlay(RoundedRectangle(cornerRadius:15).strokeBorder(.white,lineWidth:2))
                    }.buttonStyle(.plain).accessibilityLabel(L10n.ui("地点相册"))
                        .matchedTransitionSource(id:0,in:transition)
                        .padding(.trailing,14).padding(.bottom,32)
                }
            }
            HStack {
                VStack(alignment:.leading,spacing:4) {
                    Button(action:showInfo) {
                        Text(destination.name).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    }.buttonStyle(.plain).accessibilityHint(L10n.ui("地点介绍与周边"))
                        .accessibilityIdentifier("place.info")
                    Text([region,destination.guide?.highestElevationM.map { L10n.ui("最高海拔 {1} m", "\($0)") }]
                            .compactMap { $0 }.joined(separator:" · ")).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if let center = destination.center {
                    Button {
                        let item = MKMapItem(location:CLLocation(latitude:center.latitude,longitude:center.longitude),address:nil)
                        item.name = destination.name
                        item.openInMaps(launchOptions:[MKLaunchOptionsDirectionsModeKey:MKLaunchOptionsDirectionsModeWalking])
                    } label: {
                        Label(L10n.ui("到这去"),systemImage:"location.fill").font(.subheadline.bold())
                    }.buttonStyle(.bordered).buttonBorderShape(.capsule)
                }
            }
            .padding(.horizontal,18).padding(.top,14).padding(.bottom,4)
            .background(.background,in:UnevenRoundedRectangle(topLeadingRadius:24,topTrailingRadius:24))
            .padding(.top,-20)
        }
        .imagePreviewPresentation(isPresented:$gallery,in:transition) {
            DestinationGallery(destination:destination,selection:$photo)
        }
    }
}
