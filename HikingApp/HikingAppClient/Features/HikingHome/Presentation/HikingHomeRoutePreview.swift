import SwiftUI

/// Photos and routes have separate horizontal paging areas.
struct HikingHomeRoutePreview: View {
    let api: DestinationAPI
    let routes: [HikingPublishedRoute]
    @Binding var selection: String?
    let open: (HikingPublishedRoute) -> Void
    let place: HikingDestination?
    let openPlace: (HikingDestination) -> Void
    var grouped = false
    @ScaledMetric private var cardHeight: CGFloat = 96

    var body: some View {
        VStack(spacing: 6) {
            if let route = routes.first(where: { $0.id == selection }) {
                if route.photos?.isEmpty == false || route.waypoints?.contains(where: { !$0.photos.isEmpty }) == true {
                    HikingHomePhotoCarousel(api: api, route: route, open: { open(route) }, showMap: { selection = nil }, preview: true)
                        .id(route.id).padding(.horizontal, 16)
                }
                HStack {
                    if let place {
                        Button { openPlace(place) } label: {
                            HStack { Text(place.name); Image(systemName: "chevron.right") }
                        }.lineLimit(1)
                    }
                    Spacer()
                    if let index = routes.firstIndex(where: { $0.id == route.id }), routes.count > 1 {
                        Text("\(index + 1) / \(routes.count)").monospacedDigit()
                    }
                }.font(.subheadline).padding(.horizontal, 20)
            }
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(Array(routes.enumerated()), id: \.element.id) { index, route in
                        card(route, colorIndex: grouped ? index : 0)
                            .padding(.horizontal, 16)
                            .containerRelativeFrame(.horizontal)
                            .id(route.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            .scrollPosition(id: Binding(get: { selection }, set: { id in
                if let id, routes.contains(where: { $0.id == selection }) { selection = id }
            }), anchor: .center)
            .frame(height: max(96, cardHeight))
        }
    }

    private func card(_ route: HikingPublishedRoute, colorIndex: Int) -> some View {
        HStack(spacing: 0) {
            Button { open(route) } label: {
                HStack(spacing: 12) {
                    if route.photos?.isEmpty != false && route.waypoints?.contains(where: { !$0.photos.isEmpty }) != true {
                        DestinationTrailPreview(destination: nil, routes: [route], previewHeight: 80, showAll: true, paletteOffset: colorIndex)
                            .frame(width: 80, height: 80)
                            .clipShape(.rect(cornerRadius: 13))
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            if grouped {
                                Circle().fill(HikingTrailPalette.color(at: colorIndex))
                                    .frame(width: 9, height: 9).accessibilityHidden(true)
                            }
                            Text(route.title).font(.headline).lineLimit(2)
                        }
                        Text(route.homeMetrics).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                    .multilineTextAlignment(.leading)
                }
                .padding(.leading, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            VStack(spacing: 0) {
                Button { selection = nil } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(.rect)
                }
                .accessibilityLabel("关闭预览")
                Spacer(minLength: 0)
                HikingRouteFavoriteButton(api: api, routeID: route.id)
                    .controlSize(.large)
                    .frame(width: 44, height: 44)
            }
        }
        .buttonStyle(.plain)
        .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 22))
    }
}
