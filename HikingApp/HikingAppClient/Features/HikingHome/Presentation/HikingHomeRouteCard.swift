import SwiftUI

struct HikingHomeRouteCard: View {
    let api: DestinationAPI
    let detailTransition: Namespace.ID
    let navigate: (HikingHomeDestination) -> Void
    let showMap: () -> Void
    let route: HikingPublishedRoute

    var place: HikingDestination? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HikingHomePhotoCarousel(api: api, route: route, open: { navigate(.route(route)) },
                            showMap: showMap)
            HStack {
                Button { navigate(.route(route)) } label: {
                    Text(route.title).font(.title3.bold()).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("hiking.home.route.\(route.id)")
                HikingRouteFavoriteButton(api: api, routeID: route.id)
                    .buttonStyle(.bordered).buttonBorderShape(.circle).controlSize(.large)
            }
            if let place {
                Button { navigate(.place(place)) } label: {
                    HStack { Text(place.name); Image(systemName: "chevron.right").font(.caption2) }
                }.font(.subheadline)
            }
            Text(route.homeMetrics).font(.subheadline).foregroundStyle(.secondary)
        }
        .matchedTransitionSource(id: HikingHomeDestination.route(route).id, in: detailTransition)
    }
}
