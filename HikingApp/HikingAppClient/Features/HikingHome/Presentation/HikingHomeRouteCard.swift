import SwiftUI

struct HikingHomeRouteCard: View {
    let api: DestinationAPI
    let group: HikingHomeGroup
    let detailTransition: Namespace.ID
    let navigate: (HikingHomeDestination) -> Void
    let showMap: () -> Void
    let route: HikingPublishedRoute

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HikingHomePhotoCarousel(api: api, group: group, open: { navigate(.route(route)) },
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
            if let place = group.place {
                Button { navigate(.place(place)) } label: {
                    Label(place.name, systemImage: "mappin.and.ellipse").font(.subheadline)
                }
                .matchedTransitionSource(id: HikingHomeDestination.place(place).id, in: detailTransition)
            } else if let name = route.destinationName {
                Text(name).font(.subheadline).foregroundStyle(.secondary)
            }
            Text(route.homeMetrics).font(.subheadline).foregroundStyle(.secondary)
        }
        .matchedTransitionSource(id: HikingHomeDestination.route(route).id, in: detailTransition)
    }
}
