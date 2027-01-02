import SwiftUI

struct HikingHomeRouteCard: View {
    let api: DestinationAPI
    let detailTransition: Namespace.ID
    let navigate: (HikingHomeDestination) -> Void
    let showMap: () -> Void
    let route: HikingPublishedRoute
    var place: HikingDestination?
    var region: String?
    @State private var stats: HomeCardStats?
    @State private var showOffline = false

    private var card: HomeCardID { .init(kind: "route", id: route.id.lowercased()) }

    private var controls: some View {
        HStack(spacing: 8) {
            Button { showOffline = true } label: {
                Image(systemName: "arrow.down.circle")
            }.accessibilityLabel(L10n.ui("下载线路"))
            HikingRouteFavoriteButton(api: api, routeID: route.id, heart: true)
        }.buttonStyle(HomeCoverControl())
    }

    var body: some View {
        let hasCover = !route.homePhotos.isEmpty || route.geometry?.lines.contains { $0.count > 1 } == true
        let subtitle = [place?.name ?? route.destinationName, region].compactMap { $0 }
            .filter { !$0.isEmpty && !$0.hasPrefix("CN-") }.joined(separator: " · ")
        VStack(alignment: .leading, spacing: 8) {
            if hasCover {
                HikingHomePhotoCarousel(api: api, route: route, open: { navigate(.route(route)) }, showMap: showMap)
                    .overlay(alignment: .topTrailing) { controls.padding(10) }
                    .overlay(alignment: .topLeading) {
                        if let type = route.routeType,
                           let name = ["loop": L10n.ui("环线"), "out_and_back": L10n.ui("往返"),
                                       "point_to_point": L10n.ui("单程")][type] {
                            Label(name, systemImage: "figure.hiking").font(.caption.bold())
                                .padding(8).foregroundStyle(.white).background(.black.opacity(0.7), in: Capsule())
                                .padding(10).allowsHitTesting(false)
                        }
                    }
            }
            HStack {
                Button { navigate(.route(route)) } label: {
                    Text(route.title).font(.title3.bold()).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("hiking.home.route.\(route.id)")
                if !hasCover { controls }
            }
            if let place {
                Button { navigate(.place(place)) } label: {
                    HStack { Text(subtitle); Image(systemName: "chevron.right").font(.caption2) }
                }.font(.subheadline)
            } else if !subtitle.isEmpty {
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
            HomeCardInfo(api: api, card: card, stats: $stats, route: route)
        }
        .modifier(HomeStatsVisibility(api: api, card: card, enabled: !showOffline, stats: $stats))
        .matchedTransitionSource(id: HikingHomeDestination.route(route).id, in: detailTransition)
        .sheet(isPresented: $showOffline) {
            NavigationStack {
                ScrollView { HikingRouteSaveActions(route: route, api: api).padding() }
                    .navigationTitle(route.title).navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(role: .close) { showOffline = false }
                        }
                    }
            }.presentationDetents([.medium, .large])
        }
    }
}
