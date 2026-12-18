import SwiftUI

struct HikingHomePhotoCarousel: View {
    let api: DestinationAPI
    let route: HikingPublishedRoute
    let open: () -> Void
    let showMap: () -> Void
    var preview = false
    @State private var page: Int? = 0

    private var photos: [UUID] {
        var used = Set<UUID>()
        let points = (route.waypoints ?? []).flatMap(\.photos)
        return ((route.photos ?? []) + points).map(\.thumbnailFileId).filter { used.insert($0).inserted }
    }

    var body: some View {
        let gallery = photos
        let hasTrack = route.geometry?.lines.contains { $0.count > 1 } == true
        if !gallery.isEmpty || hasTrack {
            Color.clear.aspectRatio(preview ? 2.2 : 1.5, contentMode: .fit)
                .overlay {
                    GeometryReader { frame in
                        ZStack {
                            if hasTrack && !preview {
                                DestinationTrailPreview(destination: nil, routes: [route],
                                                        previewHeight: frame.size.height, showAll: true)
                            }
                            if gallery.isEmpty {
                                Button(action: showMap) { Color.clear.contentShape(.rect) }
                                    .accessibilityLabel("在地图查看" + route.title)
                            } else {
                                carousel(gallery, size: frame.size)
                                if hasTrack && !preview {
                                    Button(action: showMap) {
                                        DestinationTrailPreview(destination: nil, routes: [route],
                                                                previewHeight: 62, showAll: true)
                                            .frame(width: 62, height: 62)
                                            .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.white, lineWidth: 2) }
                                            .contentShape(.rect)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("在地图查看" + route.title)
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

    private func carousel(_ photos: [UUID], size: CGSize) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(photos.indices, id: \.self) { index in
                    Button(action: open) {
                        HikingRoutePublicThumbnail(api: api, route: route, fileID: photos[index],
                                                   width: size.width, height: size.height, showsLoadingStatus: false)
                        .frame(width: size.width, height: size.height)
                        .clipped().contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(route.title)，照片 \(index + 1)，共 \(photos.count) 张")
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
