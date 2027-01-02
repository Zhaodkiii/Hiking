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
    var stops: PublicRouteStops?
    var showStops: (PublicRouteStops?) -> Void = { _ in }
    var pinChanged: (HomePhotoPin?) -> Void = { _ in }
    @State private var metadata: HikingPublishedRoute?
    @ScaledMetric private var cardHeight: CGFloat = 96

    var body: some View {
        VStack(spacing: 6) {
            if let selected = routes.first(where: { $0.id == selection }) {
                let route = metadata.flatMap { $0.versionId == selected.versionId ? $0 : nil } ?? selected
                if let stops, stops.route.versionId == route.versionId {
                    RouteStopPreview(api: api, stops: stops, pinChanged: pinChanged) { showStops(nil) }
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
            if stops == nil { RoutePreviewClose { selection = nil }.padding(.leading, 6) }
        }
        .buttonStyle(.plain)
        .foregroundStyle(HikingDiscoveryStyle.forest)
        .background(HikingDiscoveryStyle.muted, in: .rect(cornerRadius: 22))
    }
}

private struct RoutePreviewClose: View {
    let close: () -> Void
    var body: some View {
        Button(action: close) {
            Image(systemName: "xmark")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 32, height: 32)
                .glassEffect(.regular.interactive(), in: .circle)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.ui("关闭"))
        .accessibilityIdentifier("home.routePreview.close")
    }

}

struct RouteStopPreview: View {
    let api: DestinationAPI
    let stops: PublicRouteStops
    let pinChanged: (HomePhotoPin?) -> Void
    let close: () -> Void

    var body: some View {
        if let gallery = stops.previewGallery {
            HikingHomePhotoCarousel(api: api, route: stops.route, open: {},
                showMap: {}, preview: true, scopedPhotos: gallery.photos,
                page: gallery.start, pinChanged: pinChanged)
                .id(stops.id)
                .overlay(alignment: .topLeading) { RoutePreviewClose(close: close).padding(6) }
                .padding(.horizontal, 16)
        } else if let marker = stops.points.first {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Label(marker.name, systemImage: "flag.fill").font(.headline)
                    if let mileage = marker.mileage { Text(mileage).font(.subheadline) }
                    if let note = marker.description, !note.isEmpty { Text(note).lineLimit(3) }
                }
                Spacer()
                RoutePreviewClose(close: close)
            }.padding(12).background(.regularMaterial, in: .rect(cornerRadius: 16)).padding(.horizontal, 16)
        }
    }
}

extension PublicRouteStops {
    var previewGallery: (photos: [HikingRoutePhotoStrip.Photo], start: Int)? {
        guard points.count == 1, let selected = points.first?.photos.first else { return nil }
        let photos = route.homePhotos
        if let index = photos.firstIndex(where: { $0.id == selected.id }) {
            return (photos, index)
        }
        // A tapped pin can outlive a partial route metadata refresh.
        return (points[0].photos, 0)
    }

    var isCluster: Bool { points.count > 1 }

    var detailPoints: [HikingOfflineWaypoints.Waypoint] {
        HikingRoutePublicContent.ordered(points)
    }
}

extension HikingOfflineWaypoints.Waypoint {
    var homeMarkerTitle: String {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !photos.isEmpty && (title.isEmpty || title == "标注点" || title == "标记点") {
            return L10n.ui("地点照片")
        }
        return title.isEmpty ? L10n.ui("沿途标记") : title
    }
}

struct HomeRouteStopDetail: View {
    let stops: PublicRouteStops
    let api: DestinationAPI
    @State private var selected: UUID?
    @State private var height: CGFloat = 420
    @Environment(\.dismiss) private var dismiss

    @State private var path: HikingReferencePath?

    @ViewBuilder private func metrics(_ point: HikingOfflineWaypoints.Waypoint) -> some View {
        let recorded = point.mileage == nil ? nil : point.distanceFromStartM
        let distance = recorded ?? point.location.flatMap { path?.waypointMileage(at: $0) }
        let altitude = stops.route.altitude(atMileage: distance)
            ?? distance.flatMap { stops.route.geometry?.trackAltitude(at: $0) }
        Label {
            Text(point.mileage ?? L10n.ui("距起点 {1}", distance.map { "≈" + RecordingRouteDistance.text($0) } ?? "—"))
        } icon: {
            Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").foregroundStyle(Color.outingGreen)
        }
        Label {
            if let altitude, altitude.isFinite {
                Text(L10n.ui("海拔 {1} 米", "≈" + String(format: "%.0f", altitude)))
            } else {
                Text(L10n.ui("海拔") + " —")
            }
        } icon: {
            Image(systemName: "mountain.2").foregroundStyle(Color.outingGreen)
        }
    }

    var body: some View {
        let nearby = stops.detailPoints
        ScrollView {
            if let point = nearby.first(where: { $0.id == selected }) ?? nearby.first {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text(verbatim: point.photos.isEmpty ? "📍" : "📷").font(.title2)
                            .frame(width: 40, height: 40).background(.quaternary, in: Circle())
                        Text(point.homeMarkerTitle)
                            .font(.headline)
                        Spacer()
                        Button { dismiss() } label: {
                            Image(systemName: "xmark").frame(width: 32, height: 32).background(.quaternary, in: Circle())
                        }.accessibilityLabel(L10n.ui("关闭"))
                    }
                    if !point.photos.isEmpty {
                        HikingHomePhotoCarousel(api: api, route: stops.route, open: {}, showMap: {},
                                               preview: true, scopedPhotos: point.photos).id(point.id)
                    }
                    if let note = point.description, !note.isEmpty { Text(note) }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 18) { metrics(point) }
                        VStack(alignment: .leading, spacing: 8) { metrics(point) }
                    }.font(.subheadline.weight(.medium))
                    let coordinates = String(format: "%.6f°, %.6f°", point.lat, point.lon)
                    HStack {
                        Text(coordinates).textSelection(.enabled)
                        Spacer()
                        Button { UIPasteboard.general.string = coordinates } label: {
                            Image(systemName: "doc.on.doc").frame(width: 36, height: 36)
                        }.accessibilityLabel(L10n.ui("复制坐标"))
                    }.font(.caption).foregroundStyle(.secondary)
                    if nearby.count > 1, let index = nearby.firstIndex(where: { $0.id == point.id }) {
                        Divider()
                        HStack {
                            Text(L10n.ui("附近标记")).bold()
                            Spacer()
                            Text("\(index + 1) / \(nearby.count)").foregroundStyle(.secondary)
                        }.font(.subheadline)
                        ScrollViewReader { reader in
                            ScrollView(.horizontal) {
                                HStack {
                                    ForEach(nearby) { item in
                                        Button { selected = item.id } label: {
                                            HStack {
                                                if let photo = item.photos.first {
                                                    HikingRoutePublicThumbnail(api: api, route: stops.route,
                                                        fileID: photo.thumbnailFileId, width: 34, height: 34)
                                                        .clipShape(.rect(cornerRadius: 7))
                                                } else { Image(systemName: "flag.fill") }
                                                Text(item.homeMarkerTitle).lineLimit(1).font(.subheadline)
                                            }.padding(.horizontal, 10).frame(minHeight: 50)
                                                .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 12))
                                                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(item.id == point.id ? Color.outingGreen : .clear, lineWidth: 2))
                                        }.id(item.id)
                                    }
                                }
                            }.scrollIndicators(.hidden)
                            .onChange(of: point.id, initial: true) { reader.scrollTo(point.id, anchor: .center) }
                        }
                    }
                }.padding(18).padding(.top, 6)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height = min(620, $0) }
            }
        }.buttonStyle(.plain).scrollBounceBehavior(.basedOnSize)
        .task(id: stops.id) {
            if stops.points.contains(where: { $0.mileage == nil }), let geometry = stops.route.geometry {
                path = HikingReferencePath(lines: geometry.lines)
            }
        }
        .presentationBackground(Color(.systemBackground))
        .presentationDetents([.height(height), .large]).presentationDragIndicator(.visible)
    }
}
