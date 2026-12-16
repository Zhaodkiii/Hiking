import SwiftUI

struct HikingHomePhotoCarousel: View {
    let api: DestinationAPI
    let group: HikingHomeGroup
    let open: () -> Void
    let showMap: () -> Void
    @State private var page: Int? = 0

    private enum Photo {
        case place(URL)
        case trail(HikingPublishedRoute, UUID)
    }

    private var photos: [Photo] {
        let places = (group.place?.galleryPhotos ?? []).map(Photo.place)
        var trails: [Photo] = []
        var used = Set<UUID>()
        for route in group.routes {
            let points = (route.waypoints ?? []).flatMap(\.photos)
            for photo in (route.photos ?? []) + points where used.insert(photo.thumbnailFileId).inserted {
                trails.append(.trail(route, photo.thumbnailFileId))
            }
        }
        return group.routes.count == 1 ? trails + places : places + trails
    }

    var body: some View {
        let gallery = photos
        let hasTrack = group.routes.contains { $0.geometry?.lines.contains { $0.count > 1 } == true }
        if !gallery.isEmpty || hasTrack {
            Color.clear.aspectRatio(1.5, contentMode: .fit)
                .overlay {
                    GeometryReader { frame in
                        ZStack {
                            if hasTrack {
                                DestinationTrailPreview(destination: group.place, routes: group.routes,
                                                        previewHeight: frame.size.height, showAll: true)
                            }
                            if gallery.isEmpty {
                                Button(action: showMap) { Color.clear.contentShape(.rect) }
                                    .accessibilityLabel("在地图查看" + group.title)
                            } else {
                                carousel(gallery, size: frame.size)
                                if hasTrack {
                                    Button(action: showMap) {
                                        DestinationTrailPreview(destination: group.place, routes: group.routes,
                                                                previewHeight: 62, showAll: true)
                                            .frame(width: 62, height: 62)
                                            .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.white, lineWidth: 2) }
                                            .contentShape(.rect)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("在地图查看" + group.title)
                                    .padding(14)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                                }
                            }
                        }
                    }
                }
                .clipShape(.rect(cornerRadius: 16))
        }
    }

    private func carousel(_ photos: [Photo], size: CGSize) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(photos.indices, id: \.self) { index in
                    Button(action: open) {
                        Group {
                            switch photos[index] {
                            case .place(let url):
                                AsyncImage(url: url) { phase in
                                    if let image = phase.image { image.resizable().scaledToFill() }
                                    else { Color.clear }
                                }
                            case .trail(let route, let file):
                                HikingRoutePublicThumbnail(api: api, route: route, fileID: file,
                                    width: size.width, height: size.height, showsLoadingStatus: false)
                            }
                        }
                        .frame(width: size.width, height: size.height)
                        .clipped().contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(group.title)，照片 \(index + 1)，共 \(photos.count) 张")
                }
            }.scrollTargetLayout()
        }
        .scrollPosition(id: $page)
        .scrollTargetBehavior(.paging)
        .scrollIndicators(.hidden)
        .overlay(alignment: .bottom) {
            if photos.count > 1 {
                let current = min(page ?? 0, photos.count - 1)
                let first = max(0, min(current - 2, photos.count - 5))
                HStack(spacing: 5) {
                    ForEach(first..<min(first + 5, photos.count), id: \.self) { index in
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
