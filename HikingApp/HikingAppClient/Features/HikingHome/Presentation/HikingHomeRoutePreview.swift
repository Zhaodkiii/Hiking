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
    var pinChanged: (HomePhotoPin?) -> Void = { _ in }
    @State private var metadata: HikingPublishedRoute?
    @ScaledMetric private var cardHeight: CGFloat = 96

    private func hasPhotos(_ route: HikingPublishedRoute) -> Bool {
        route.photos?.isEmpty == false || route.waypoints?.contains { !$0.photos.isEmpty } == true
    }

    private var closeButton: some View {
        Button { selection = nil } label: {
            Image(systemName: "xmark")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 32, height: 32)
                .glassEffect(.regular.interactive(), in: .circle)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.ui("关闭线路预览"))
        .accessibilityIdentifier("home.routePreview.close")
    }

    var body: some View {
        VStack(spacing: 6) {
            if let selected = routes.first(where: { $0.id == selection }) {
                let route = metadata.flatMap { $0.versionId == selected.versionId ? $0 : nil } ?? selected
                if hasPhotos(route) {
                    HikingHomePhotoCarousel(api: api, route: route, open: { open(route) }, showMap: { selection = nil }, preview: true, pinChanged: pinChanged)
                        .id(route.versionId)
                        .overlay(alignment: .topLeading) {
                            // The 44 pt touch target adds 6 pt around the 32 pt glass circle.
                            closeButton.padding(6)
                        }
                        .padding(.horizontal, 16)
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
                }.font(.subheadline).foregroundStyle(HikingDiscoveryStyle.forest).padding(.horizontal, 20)
                .task(id: selected.versionId) {
                    guard selected.waypoints == nil, metadata?.versionId != selected.versionId else { return }
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled,
                          let full = try? await api.routeMetadata(versionID: selected.versionId),
                          !Task.isCancelled, full.id == selected.id else { return }
                    metadata = full
                }
            }
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(Array(routes.enumerated()), id: \.element.id) { index, route in
                        let displayed = metadata.flatMap { $0.versionId == route.versionId ? $0 : nil } ?? route
                        card(displayed, colorIndex: grouped ? index : 0)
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
                    DestinationTrailPreview(destination: nil, routes: [route], previewHeight: 80, showAll: true, paletteOffset: colorIndex)
                        .frame(width: 80, height: 80)
                        .clipShape(.rect(cornerRadius: 13))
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
            VStack(alignment: .trailing, spacing: 0) {
                HikingRouteFavoriteButton(api: api, routeID: route.id)
                    .controlSize(.large)
                    .frame(width: 44, height: 44)
                Spacer(minLength: 0)
                Button { open(route) } label: {
                    HStack(spacing: 4) {
                        Text(L10n.ui("查看详情"))
                        Image(systemName: "chevron.right").imageScale(.small)
                    }
                    .font(.caption.bold())
                    .lineLimit(1)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 32)
                    .background(HikingDiscoveryStyle.action, in: .capsule)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .padding(.trailing, 10)
                .padding(.bottom, 4)
            }
        }
        .overlay(alignment: .topLeading) {
            if !hasPhotos(route) { closeButton.padding(.leading, 6) }
        }
        .buttonStyle(.plain)
        .foregroundStyle(HikingDiscoveryStyle.forest)
        .background(HikingDiscoveryStyle.muted, in: .rect(cornerRadius: 22))
    }
}
