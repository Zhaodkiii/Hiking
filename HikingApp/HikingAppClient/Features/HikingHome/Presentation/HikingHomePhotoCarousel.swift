import SwiftUI
import MapKit

extension HikingPublishedRoute {
    var homePhotos: [HikingRoutePhotoStrip.Photo] {
        var seen = Set<UUID>()
        let points = (waypoints ?? []).flatMap(\.photos)
        return ((photos ?? []) + points).filter { seen.insert($0.thumbnailFileId).inserted }
    }

    func homePhotoCoordinate(_ photo: HikingRoutePhotoStrip.Photo) -> CLLocationCoordinate2D? {
        waypoints?.first { point in
            point.photos.contains { $0.fileId == photo.fileId || $0.thumbnailFileId == photo.thumbnailFileId }
        }?.location.map(HikingCoordinates.mapPoint)
    }
}

enum HomePhotoCarouselLayout {
    static let aspectRatio: CGFloat = 3.0 / 2.0
}

struct HikingHomePhotoCarousel: View {
    let api: DestinationAPI
    let route: HikingPublishedRoute
    let open: () -> Void
    let showMap: () -> Void
    var preview = false
    var scopedPhotos: [HikingRoutePhotoStrip.Photo]?
    @State var page: Int? = 0

    var pinChanged: (HomePhotoPin?) -> Void = { _ in }
    @State private var presented: HikingRoutePhotoStrip.Photo?
    @Namespace private var transition

    var body: some View {
        let gallery = preview ? (scopedPhotos ?? route.homePhotos) : Array(route.homePhotos.prefix(9))
        let hasTrack = route.geometry?.lines.contains { $0.count > 1 } == true
        if !gallery.isEmpty || hasTrack {
            Color.clear.aspectRatio(preview ? 2.2 : HomePhotoCarouselLayout.aspectRatio, contentMode: .fit)
                .overlay {
                    GeometryReader { frame in
                        ZStack {
                            if gallery.isEmpty && hasTrack && !preview {
                                DestinationTrailPreview(destination: nil, routes: [route],
                                                        previewHeight: frame.size.height, showAll: true)
                            }
                            if gallery.isEmpty {
                                Button(action: showMap) { Color.clear.contentShape(.rect) }
                                    .accessibilityLabel(L10n.ui("在地图查看") + route.title)
                            } else {
                                carousel(gallery, size: frame.size)
                                if hasTrack && !preview {
                                    HomeMapInset(api: api, place: nil, routes: [route],
                                                 title: route.title, action: showMap)
                                }
                            }
                        }
                    }
                }
                .clipShape(.rect(cornerRadius: 16))
        }
    }

    private struct PhotoLocation: Equatable {
        let id: UUID
        let latitude: Double?
        let longitude: Double?
    }

    @ViewBuilder private func carousel(_ photos: [HikingRoutePhotoStrip.Photo], size: CGSize) -> some View {
        if preview {
            let photo = photos[min(page ?? 0, photos.count - 1)]
            let point = route.homePhotoCoordinate(photo)
            let location = PhotoLocation(id: photo.id, latitude: point?.latitude, longitude: point?.longitude)
            pages(photos, size: size)
                .onChange(of: location, initial: true) {
                    let binding = $presented
                    pinChanged(HomePhotoPin(route: route, photo: photo) { binding.wrappedValue = photo })
                }
                .modifier(RoutePhotoPreview(api: api, route: route, photos: photos, title: route.title,
                                            photoTransition: transition, selection: $presented,
                                            onPage: { page = $0 }))
        } else {
            pages(photos, size: size)
        }
    }

    private struct WarmupKey: Equatable {
        let server: URL
        let version: String
        let page: Int?
        let files: [UUID]
    }

    private func pages(_ photos: [HikingRoutePhotoStrip.Photo], size: CGSize) -> some View {
        HomePhotoPages(count: photos.count, page: $page, syncPreview: preview) { index in
            Button {
                if preview { presented = photos[index] } else { open() }
            } label: {
                HikingRoutePublicThumbnail.homeDisplay(api: api, route: route, photo: photos[index], size: size)
                .frame(width: size.width, height: size.height)
                .clipped().contentShape(.rect)
            }
            .buttonStyle(.plain)
            .matchedTransitionSource(id: photos[index].id, in: transition)
            .accessibilityLabel(L10n.ui("{1}，照片 {2}，共 {3} 张", "\(route.title)", "\(index + 1)", "\(photos.count)"))
        }
        .task(id: WarmupKey(server: api.baseURL, version: route.versionId, page: page,
                             files: photos.map(\.fileId)), priority: .utility) {
            guard let page, photos.indices.contains(page), photos.count > 1 else { return }
            // Skip transient pages during rapid swipes and cards scrolling offscreen.
            try? await Task.sleep(for: .milliseconds(120))
            for offset in [1, -1] {
                let index = page + offset
                guard photos.indices.contains(index) else { continue }
                guard !Task.isCancelled, !route.blockedForImageRead(api) else { return }
                await route.warmHomeDisplay(api, fileID: photos[index].fileId)
            }
        }
    }
}

struct HomeMapInset: View {
    let api: DestinationAPI
    let place: HikingDestination?
    let routes: [HikingPublishedRoute]
    let title: String
    var paletteOffset = 0
    var expandedSize: CGSize? = nil
    let action: () -> Void

    var body: some View {
        let size = expandedSize ?? CGSize(width: 62, height: 62)
        let expanded = expandedSize != nil
        Button(action: action) {
            HomeTrailSnapshot(routes: routes, place: place, paletteOffset: paletteOffset, areaAPI: api)
                .frame(width: size.width, height: size.height)
                .background(Color(uiColor: .secondarySystemBackground))
                .clipShape(.rect(cornerRadius: 13))
                .overlay {
                    RoundedRectangle(cornerRadius: 13).strokeBorder(.white, lineWidth: 2)
                        .opacity(expanded ? 0 : 1)
                }
                .shadow(color: .black.opacity(expanded ? 0 : 0.2), radius: 3, y: 1)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.ui("在地图查看") + title)
        .padding(expanded ? 0 : 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    }
}

struct HomePhotoPages<Content: View>: View {
    let count: Int
    @Binding var page: Int?
    var syncPreview = false
    @ViewBuilder let content: (Int) -> Content

    @ViewBuilder var body: some View {
        if syncPreview {
            pager.scrollPosition(id: $page, anchor: .center)
        } else {
            // Observe list cards without driving the scroll offset as images load.
            pager.onScrollGeometryChange(for: Int.self) { geometry in
                let x = geometry.contentOffset.x + geometry.contentInsets.leading
                return Int((x / max(1, geometry.containerSize.width)).rounded())
            } action: { _, index in
                page = max(0, min(index, count - 1))
            }
        }
    }

    private var pager: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(0..<count, id: \.self) { index in
                    content(index).containerRelativeFrame(.horizontal).id(index)
                }
            }.scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollIndicators(.hidden)
        .background(Color(uiColor: .secondarySystemBackground))
        .overlay(alignment: .bottom) {
            if count > 1 {
                let current = min(page ?? 0, count - 1)
                let first = max(0, min(current - 2, count - 5))
                HStack(spacing: 5) {
                    ForEach(first..<min(first + 5, count), id: \.self) { index in
                        Capsule().fill(.white.opacity(index == current ? 1 : 0.6))
                            .frame(width: index == current ? 18 : 6, height: 6)
                    }
                }
                .shadow(radius: 2).padding(.bottom, 14)
                .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}

nonisolated final class HomePhotoPin: MKPointAnnotation {
    let route: HikingPublishedRoute
    let photo: HikingOfflineWaypoints.Waypoint.Photo
    let open: @MainActor () -> Void

    @MainActor init?(route: HikingPublishedRoute, photo: HikingOfflineWaypoints.Waypoint.Photo,
                     open: @escaping @MainActor () -> Void) {
        guard let location = route.homePhotoCoordinate(photo) else { return nil }
        self.route = route
        self.photo = photo
        self.open = open
        super.init()
        coordinate = location
    }

    @MainActor func view(api: DestinationAPI) -> MKAnnotationView {
        let pin = MKAnnotationView(annotation: self, reuseIdentifier: nil)
        pin.bounds.size = CGSize(width: 54, height: 62)
        pin.centerOffset = CGPoint(x: 0, y: -31)
        pin.displayPriority = .required
        pin.zPriority = .max
        let content = UIHostingConfiguration { [route, photo] in
            ZStack(alignment: .bottom) {
                Rectangle().fill(.white).frame(width: 14, height: 14)
                    .rotationEffect(.degrees(45)).padding(.bottom, 3)
                HikingRoutePublicThumbnail(api: api, route: route, fileID: photo.thumbnailFileId, width: 48, height: 48)
                    .padding(3).background(.white, in: .rect(cornerRadius: 11)).padding(.bottom, 8)
            }
        }.margins(.all, 0).makeContentView()
        content.frame = pin.bounds
        content.isUserInteractionEnabled = false
        pin.addSubview(content)
        pin.layer.shadowOpacity = 0.24
        pin.layer.shadowRadius = 4
        pin.layer.shadowOffset = CGSize(width: 0, height: 2)
        pin.isAccessibilityElement = true
        pin.accessibilityLabel = L10n.ui("预览线路照片")
        pin.accessibilityTraits = .button
        return pin
    }
}
