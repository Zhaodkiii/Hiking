import SwiftUI

/// Lives above the map, outside the drawer's vertical gesture recognizer.
struct HikingHomeRoutePreview: View {
    let api: DestinationAPI
    let routes: [HikingPublishedRoute]
    @Binding var selection: String?
    let open: (HikingPublishedRoute) -> Void
    @ScaledMetric private var cardHeight: CGFloat = 96

    var body: some View {
        VStack(spacing: 32) {
            if let index = routes.firstIndex(where: { $0.id == selection }) {
                Text("\(index + 1) / \(routes.count)")
                    .font(.caption.bold().monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 5)
                    .background(.black.opacity(0.8), in: Capsule())
                    .accessibilityLabel("第 \(index + 1) 条，共 \(routes.count) 条")
            }
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(routes) { route in
                        card(route)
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
                if let id, selection != nil { selection = id }
            }), anchor: .center)
            .frame(height: max(96, cardHeight))
        }
    }

    private func card(_ route: HikingPublishedRoute) -> some View {
        HStack(spacing: 0) {
            Button { open(route) } label: {
                HStack(spacing: 12) {
                    thumbnail(route)
                        .frame(width: 80, height: 80)
                        .clipShape(.rect(cornerRadius: 13))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(route.title).font(.headline).lineLimit(2)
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

    @ViewBuilder private func thumbnail(_ route: HikingPublishedRoute) -> some View {
        if let photo = route.photos?.first ?? route.waypoints?.lazy.compactMap({ $0.photos.first }).first {
            HikingRoutePublicThumbnail(api: api, route: route, fileID: photo.thumbnailFileId,
                                       width: 80, height: 80, showsLoadingStatus: false)
        } else {
            DestinationTrailPreview(destination: nil, routes: [route], previewHeight: 80, showAll: true)
        }
    }
}
