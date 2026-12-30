import SwiftUI
import MapKit

struct HikingHomePlaceCard: View {
    let api: DestinationAPI
    let place: HikingDestination
    let routes: [HikingPublishedRoute]
    let region: String
    let preview: Bool
    let navigate: (HikingHomeDestination) -> Void
    let focus: (String) -> Void
    @State private var expanded = false
    @State private var routePage: Int? = 0
    private let routesPerPage = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if preview { title }
            if !preview || !place.galleryPhotos.isEmpty || routes.isEmpty {
                cover
            }
            if !preview { title }
            if routes.isEmpty {
                if let summary = place.summary, !summary.isEmpty {
                    Text(summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                if place.publishedRouteCount == 0, let center = place.center {
                    HStack {
                        Button {
                            let item = MKMapItem(location: CLLocation(latitude: center.latitude, longitude: center.longitude),
                                                 address: nil)
                            item.name = place.name
                            item.openInMaps()
                        } label: {
                            Label(L10n.ui("导航前往"), systemImage: "location.fill").frame(maxWidth: .infinity)
                        }.buttonStyle(.borderedProminent)
                        Button { navigate(.nearby(place)) } label: {
                            Label(L10n.ui("附近线路"), systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                                .frame(maxWidth: .infinity)
                        }.buttonStyle(.bordered)
                    }.buttonBorderShape(.capsule).controlSize(.large)
                }
            } else if preview || expanded {
                if expanded && !preview && !place.galleryPhotos.isEmpty {
                    Button { focus("place-" + place.id) } label: {
                        DestinationTrailPreview(destination: place, routes: routes, showAll: true)
                    }.buttonStyle(.plain)
                }
                if preview || routes.count <= routesPerPage {
                    routeRows(start: 0)
                } else {
                    pagedRoutes
                }
                if preview && routes.count > routesPerPage {
                    Button(L10n.ui("查看全部 {1} 条线路", "\(routes.count)")) { navigate(.place(place)) }
                }
            }
        }
    }

    private var pagedRoutes: some View {
        let pages = (routes.count + routesPerPage - 1) / routesPerPage
        return VStack(spacing: 9) {
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(0..<pages, id: \.self) { page in
                        VStack(spacing: 9) {
                            routeRows(start: page * routesPerPage)
                        }
                        .containerRelativeFrame(.horizontal) { width, _ in max(1, width - 29) }
                        .id(page)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $routePage, anchor: .center)

            HStack(spacing: 7) {
                ForEach(0..<pages, id: \.self) { page in
                    Circle()
                        .fill(page == (routePage ?? 0) ? Color.outingGreen : .gray.opacity(0.4))
                        .frame(width: 7, height: 7)
                }
            }
            .accessibilityHidden(true)
        }
    }

    private func routeRows(start: Int) -> some View {
        let items = routes.dropFirst(start).prefix(routesPerPage)
        return ForEach(Array(items.enumerated()), id: \.element.id) { offset, route in
            if offset > 0 { Divider() }
            HStack {
                Button {
                    if preview { focus(route.id) } else { navigate(.route(route)) }
                } label: {
                    HikingHomeRouteRow(route: route, index: start + offset).lineLimit(1)
                }.buttonStyle(.plain)
                HikingRouteFavoriteButton(api: api, routeID: route.id).controlSize(.large)
            }
        }
    }

    private func openPlace() {
        if preview { navigate(.place(place)) }
        else { focus("place-" + place.id) }
    }

    private var title: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Button(action: openPlace) {
                    HStack {
                        Text(place.name).font(.title3.bold()).lineLimit(2)
                        Image(systemName: "chevron.right").font(.caption)
                    }
                }.buttonStyle(.plain)
                Text(region).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if !preview && place.publishedRouteCount > routes.count {
                Button(L10n.ui("{1} 条线路", "\(place.publishedRouteCount)")) { focus("place-" + place.id) }
                    .font(.subheadline.bold()).frame(minHeight: 44)
            } else if !preview && !routes.isEmpty {
                Button { withAnimation(.snappy) { expanded.toggle() } } label: {
                    HStack(spacing: 4) {
                        Text(L10n.ui("{1} 条线路", "\(routes.count)"))
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    }.font(.subheadline.bold()).frame(minHeight: 44)
                }
            }
            HikingDestinationDetailBookmark(api: api, destination: place)
                .labelStyle(.iconOnly).frame(minWidth: 40, minHeight: 44)
        }
    }

    private var cover: some View {
        Color.clear.frame(height: preview ? (routes.isEmpty ? 145 : 82) : 205)
            .overlay {
                GeometryReader { frame in
                    let photos = place.galleryPhotos
                    if photos.isEmpty {
                        Button { focus("place-" + place.id) } label: {
                            fallback(frame.size.height).contentShape(.rect)
                        }.buttonStyle(.plain).accessibilityLabel(L10n.ui("地图查看") + place.name)
                    } else {
                        TabView {
                            ForEach(photos, id: \.self) { url in
                                Button(action: openPlace) {
                                    DestinationPhotoImage(url: url, pixels: 1280) { phase in
                                        if let image = phase.image { image.resizable().scaledToFill() }
                                        else if phase.error != nil { fallback(frame.size.height) }
                                        else { Color.secondary.opacity(0.1).overlay { ProgressView() } }
                                    }.frame(width: frame.size.width, height: frame.size.height).clipped()
                                }.buttonStyle(.plain)
                            }
                        }.tabViewStyle(.page(indexDisplayMode: photos.count > 1 ? .automatic : .never))
                    }
                }
            }
            .clipShape(.rect(cornerRadius: 16))
            .overlay(alignment: .topLeading) {
                if !preview {
                    Button { focus("place-" + place.id) } label: {
                        Label(L10n.ui("地点"), systemImage: "mountain.2.fill").font(.caption.bold())
                            .padding(8).foregroundStyle(.white).background(.black.opacity(0.7), in: Capsule())
                    }.padding(10)
                }
            }
    }

    @ViewBuilder private func fallback(_ height: CGFloat) -> some View {
        if place.center != nil || !routes.isEmpty || place.geometry != nil || place.boundaryObject != nil {
            DestinationTrailPreview(destination: place, routes: routes, previewHeight: height, showAll: true, boundaryAPI: api)
        } else {
            HikingHomeColor.moss.overlay { Image(systemName: "mountain.2").font(.largeTitle) }
        }
    }
}
