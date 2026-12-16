import SwiftUI

struct HikingHomePlaceCard: View {
    let api: DestinationAPI
    let group: HikingHomeGroup
    let detailTransition: Namespace.ID
    let navigate: (HikingHomeDestination) -> Void
    let showMap: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let place = group.place {
                Button { navigate(.place(place)) } label: {
                    HStack {
                        Text(place.name).font(.title2.bold())
                        Spacer()
                        Text("详情").font(.subheadline)
                        Image(systemName: "chevron.right").font(.caption.bold())
                    }.frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .matchedTransitionSource(id: HikingHomeDestination.place(place).id, in: detailTransition)
                .accessibilityIdentifier("hiking.home.destination.\(place.id)")
            } else if let name = group.routes.first?.destinationName {
                Text(name).font(.title2.bold())
            }
            // Keep card height and paging state stable across the preview/list boundary.
            HikingHomePhotoCarousel(api: api, group: group, open: showMap, showMap: showMap)
            ForEach(Array(group.routes.enumerated()), id: \.element.id) { index, route in
                if index > 0 { Divider() }
                HStack {
                    Button { navigate(.route(route)) } label: {
                        HikingHomeRouteRow(route: route, index: index)
                    }
                    .buttonStyle(.plain)
                    .matchedTransitionSource(id: HikingHomeDestination.route(route).id, in: detailTransition)
                    .accessibilityIdentifier("hiking.home.route.\(route.id)")
                    HikingRouteFavoriteButton(api: api, routeID: route.id)
                        .id("\(api.accountID ?? 0)-\(route.id)")
                        .buttonStyle(.bordered).buttonBorderShape(.circle).controlSize(.large)
                }
            }
        }
    }

}
