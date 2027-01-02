import SwiftUI
import MapKit

struct HomePlaceGallery {
    let source: HikingDestination
    let photos: [HomePlacePhoto]
    let page: Int
}

struct HikingHomePlaceCard: View {
    let api: DestinationAPI
    let place: HikingDestination
    let routes: [HikingPublishedRoute]
    let region: String
    let preview: Bool
    let navigate: (HikingHomeDestination) -> Void
    let focus: (String) -> Void
    var coverTransition: (namespace: Namespace.ID, open: (HikingHomeDestination) -> Void)? = nil
    @State private var photoPage: Int? = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var routePage: Int? = 0
    @State private var supplement = HomePlaceRoutes()
    @State private var retry = 0
    @State private var failed = false
    @State private var stats: HomeCardStats?
    private var card: HomeCardID { .init(kind: "destination", id: place.id.lowercased()) }
    private let routesPerPage = 3
    private var allRoutes: [HikingPublishedRoute] {
        supplement.merged(routes, place: place)
    }
    private var total: Int { max(place.publishedRouteCount, allRoutes.count) }
    private var currentPage: Int {
        min(max(0, routePage ?? 0), max(0, allRoutes.count - 1) / routesPerPage)
    }
    private var mapRoutes: [HikingPublishedRoute] {
        Array(allRoutes.dropFirst(currentPage * routesPerPage).prefix(routesPerPage))
    }

    private var loadKey: String? {
        guard expanded, !preview, allRoutes.count < total else { return nil }
        return "\(place.id):\(place.revision):\(total):\(retry)"
    }

    private var coverRoutes: [HikingPublishedRoute] {
        var ids = Set<String>()
        return (routes + (place.previewRoutes ?? [])).filter { ids.insert($0.id).inserted }
    }

    var body: some View {
        let photos = HomePlacePhoto.gallery(place: place, routes: coverRoutes)
        VStack(alignment: .leading, spacing: 9) {
            if preview { title }
            if !preview || !photos.isEmpty || routes.isEmpty {
                if let coverTransition {
                    cover(photos)
                        .matchedTransitionSource(id: HikingHomeDestination.place(place).id, in: coverTransition.namespace)
                } else {
                    cover(photos)
                }
            }
            if !preview {
                title
                if !expanded {
                    HomeCardInfo(api: api, card: card, stats: $stats)
                }
            }
            if total == 0 || (preview && routes.isEmpty) {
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
                if loadKey != nil {
                    if failed {
                        Button(L10n.ui("加载失败，点此重试")) { retry += 1 }
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
                if preview || allRoutes.count <= routesPerPage {
                    routeRows(start: 0)
                } else {
                    pagedRoutes
                }
                if preview && routes.count > routesPerPage {
                    Button(L10n.ui("查看全部 {1} 条线路", "\(routes.count)")) { navigate(detail) }
                }
            }
        }
        .modifier(HomeStatsVisibility(api: api, card: card, enabled: !preview && !expanded, stats: $stats))
        .task(id: loadKey) {
            guard loadKey != nil else { return }
            failed = false
            do {
                var result = supplement
                try await result.complete(place: place, existing: routes) { cursor in
                    try await api.routes(destination: place.id, cursor: cursor)
                }
                try Task.checkCancellation()
                supplement = result
                failed = result.merged(routes, place: place).count < place.publishedRouteCount
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private var pagedRoutes: some View {
        let pages = (allRoutes.count + routesPerPage - 1) / routesPerPage
        return VStack(spacing: 9) {
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(0..<pages, id: \.self) { page in
                        VStack(spacing: 9) {
                            routeRows(start: page * routesPerPage)
                        }
                        // Leave 16 pt between pages and reveal 13 pt of the next route thumbnail.
                        .containerRelativeFrame(.horizontal) { width, _ in max(1, width - 29) }
                        .id(page)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $routePage, anchor: .leading)

            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(0..<pages, id: \.self) { page in
                        Button {
                            withAnimation(reduceMotion ? nil : .snappy) { routePage = page }
                        } label: {
                            Capsule()
                                .fill(page == currentPage ? Color.outingGreen : .gray.opacity(0.4))
                                .frame(width: page == currentPage ? 18 : 7, height: 7)
                                .frame(width: 36, height: 44).contentShape(.rect)
                        }.buttonStyle(.plain)
                        .accessibilityLabel("第 \(page + 1) 页，共 \(pages) 页")
                        .accessibilityAddTraits(page == currentPage ? .isSelected : [])
                        .id(page)
                    }
                }.scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollPosition(id: .init(get: { currentPage }, set: { _ in }), anchor: .center)
        }
    }

    private func routeRows(start: Int) -> some View {
        let items = allRoutes.dropFirst(start).prefix(routesPerPage)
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

    private var detail: HikingHomeDestination {
        let photos = HomePlacePhoto.gallery(place: place, routes: coverRoutes)
        guard !photos.isEmpty else { return .place(place) }
        let index = min(max(0, photoPage ?? 0), photos.count - 1)
        return .place(place, HomePlaceGallery(source: place, photos: photos, page: index))
    }

    private func openPlace() {
        navigate(detail)
    }

    private func openCover() {
        if let coverTransition { coverTransition.open(detail) }
        else { openPlace() }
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
                if !region.isEmpty && !region.hasPrefix("CN-") {
                    Text(region).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if !preview && total > 0 {
                Button { withAnimation(reduceMotion ? nil : .snappy) { expanded.toggle() } } label: {
                    HStack(spacing: 4) {
                        Text(L10n.ui("{1} 条线路", "\(total)"))
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    }.font(.subheadline.bold()).frame(minHeight: 44)
                }
            }
            if preview {
                HikingDestinationDetailBookmark(api: api, destination: place)
                    .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
            }
        }
    }

    private func cover(_ photos: [HomePlacePhoto]) -> some View {
        Group {
            if preview {
                Color.clear.frame(height: routes.isEmpty ? 145 : 82)
            } else {
                Color.clear.aspectRatio(HomePhotoCarouselLayout.aspectRatio, contentMode: .fit)
            }
        }
            .overlay {
                GeometryReader { frame in
                    if photos.isEmpty {
                        Button {
                            if preview { focus("place-" + place.id) } else { openCover() }
                        } label: {
                            fallback(frame.size.height).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(preview ? L10n.ui("地图查看") + place.name : place.name)
                    } else {
                        HomePhotoPages(count: photos.count, page: $photoPage) { index in
                            Button(action: openCover) {
                                photo(photos[index], size: frame.size)
                                    .frame(width: frame.size.width, height: frame.size.height)
                                    .clipped().contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.ui("{1}，照片 {2}，共 {3} 张", place.name, "\(index + 1)", "\(photos.count)"))
                        }
                        // Keep the pager mounted so collapse reveals the same photo.
                        .allowsHitTesting(!expanded)
                        .accessibilityHidden(expanded)
                        if !preview && (place.center != nil || !coverRoutes.isEmpty || place.geometry != nil || place.boundaryObject != nil) {
                            HomeMapInset(api: api, place: place, routes: expanded ? mapRoutes : [], title: place.name,
                                         paletteOffset: currentPage * routesPerPage,
                                         expandedSize: expanded ? frame.size : nil) {
                                if expanded { openCover() } else { focus("place-" + place.id) }
                            }
                        }
                    }
                }
            }
            .clipShape(.rect(cornerRadius: 16))
            .overlay(alignment: .topTrailing) {
                if !preview {
                    HikingDestinationDetailBookmark(api: api, destination: place)
                        .labelStyle(.iconOnly).buttonStyle(HomeCoverControl()).padding(10)
                }
            }
            .overlay(alignment: .topLeading) {
                if !preview {
                    Button(action: openCover) {
                        Label(L10n.ui("地点"), systemImage: "mountain.2.fill").font(.caption.bold())
                            .padding(8).foregroundStyle(.white).background(.black.opacity(0.7), in: Capsule())
                    }.padding(10)
                }
            }
    }

    @ViewBuilder private func photo(_ photo: HomePlacePhoto, size: CGSize) -> some View {
        switch photo {
        case .place(let url):
            DestinationPhotoImage(url: url, pixels: HikingRoutePublicThumbnail.displayPixels) { phase in
                if let image = phase.image { image.resizable().scaledToFill() }
                else if phase.error != nil { fallback(size.height) }
                else { Color.secondary.opacity(0.1).overlay { ProgressView() } }
            }
        case .route(let route, let file):
            HikingRoutePublicThumbnail.homeDisplay(api: api, route: route, photo: file, size: size)
        }
    }

    @ViewBuilder private func fallback(_ height: CGFloat) -> some View {
        if place.center != nil || !routes.isEmpty || place.geometry != nil || place.boundaryObject != nil {
            if expanded || (!preview && total > 0) {
                HomeTrailSnapshot(routes: mapRoutes, place: place, paletteOffset: currentPage * routesPerPage, areaAPI: api)
                    .frame(height: height)
            } else {
                DestinationTrailPreview(destination: place, routes: routes, previewHeight: height, showAll: true, boundaryAPI: api)
            }
        } else {
            HikingHomeColor.moss.overlay { Image(systemName: "mountain.2").font(.largeTitle) }
        }
    }
}

enum HomePlacePhoto {
    case place(URL)
    case route(HikingPublishedRoute, HikingRoutePhotoStrip.Photo)

    static func gallery(place: HikingDestination, routes: [HikingPublishedRoute]) -> [Self] {
        var result = place.galleryPhotos.prefix(9).map(Self.place)
        guard result.count < 9 else { return result }
        var originals = Set<UUID>(), thumbnails = Set<UUID>()
        // Interleave routes so a single large album doesn't dominate the place.
        let albums = routes.map { $0.homePhotos }
        for index in 0..<(albums.map(\.count).max() ?? 0) {
            for (route, album) in zip(routes, albums) where index < album.count {
                let file = album[index]
                guard !originals.contains(file.fileId), !thumbnails.contains(file.thumbnailFileId) else { continue }
                originals.insert(file.fileId)
                thumbnails.insert(file.thumbnailFileId)
                result.append(.route(route, file))
                if result.count == 9 { return result }
            }
        }
        return result
    }
}

struct HomePlaceRoutes {
    private var key: String?
    private var extra: [HikingPublishedRoute] = []

    private func identity(_ place: HikingDestination) -> String {
        "\(place.id):\(place.revision):\(place.publishedRouteCount)"
    }

    func merged(_ existing: [HikingPublishedRoute], place: HikingDestination) -> [HikingPublishedRoute] {
        guard key == identity(place) else { return existing }
        var seen = Set(existing.map(\.id))
        return existing + extra.filter { seen.insert($0.id).inserted }
    }

    mutating func complete(place: HikingDestination, existing: [HikingPublishedRoute],
                           fetch: (String?) async throws -> HikingPage<HikingPublishedRoute>) async throws {
        guard merged(existing, place: place).count < place.publishedRouteCount else { return }
        var seen = Set(existing.map(\.id))
        var cursors = Set<String>()
        var cursor: String?
        var missing: [HikingPublishedRoute] = []
        repeat {
            let page = try await fetch(cursor)
            try Task.checkCancellation()
            missing += page.items.filter { $0.destinationId == place.id && seen.insert($0.id).inserted }
            guard seen.count < place.publishedRouteCount, let next = page.nextCursor,
                  cursors.insert(next).inserted else { break }
            cursor = next
        } while true
        key = identity(place)
        extra = missing
    }
}
