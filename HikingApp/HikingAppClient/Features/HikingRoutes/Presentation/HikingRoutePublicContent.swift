import SwiftUI

struct HikingRoutePublicContent: View {
    let route: HikingPublishedRoute
    let api: DestinationAPI
    var showsEmptyWaypoints = false

    var body: some View {
        let waypoints = route.waypoints ?? []
        let album = route.publicAlbum
        if showsEmptyWaypoints || !waypoints.isEmpty {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text("沿途点位")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 7)
                if waypoints.isEmpty {
                    Text("暂无公开点位")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                ForEach(waypoints) { point in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top, spacing: 11) {
                            Image(systemName: "mappin")
                                .font(.body)
                                .frame(width: 24)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(point.name).font(.body)
                                if let mileage = point.mileage { Text(mileage).font(.subheadline).foregroundStyle(.secondary) }
                                if let note = point.description, !note.isEmpty {
                                    Text(note).font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                        HikingRoutePhotoStrip(api: api, route: route, photos: point.photos, title: point.name)
                            .padding(.leading, 35)
                    }
                    .padding(.vertical, 8)
                    .frame(minHeight: 44, alignment: .leading)
                    if point.id != waypoints.last?.id {
                        Divider().padding(.leading, 35)
                    }
                }
            }
        }
        if !album.isEmpty {
            Divider()
            Text("线路照片 · \(album.count)").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            HikingRoutePhotoStrip(api: api, route: route, photos: album, title: route.title)
        }
    }
}

struct HikingRoutePhotoStrip: View {
    typealias Photo = HikingOfflineWaypoints.Waypoint.Photo
    let api: DestinationAPI
    let route: HikingPublishedRoute
    let photos: [Photo]
    let title: String
    var package: HikingDownloadedRoute?
    var showsGrid = false
    @State private var selection: Photo?

    var body: some View {
        if !photos.isEmpty {
            Group {
                if showsGrid {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                        photoButtons
                    }
                } else {
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 8) { photoButtons }
                    }
                    .scrollIndicators(.hidden)
                }
            }
            .fullScreenCover(item: $selection) { photo in
                HikingPublicPhotoViewer(api: api, route: route, photos: photos, title: title, package: package,
                                        selectedID: photo.id)
            }
        }
    }

    private var photoButtons: some View {
        ForEach(Array(photos.enumerated()), id: \.element.id) { index, photo in
            Button { selection = photo } label: {
                if showsGrid {
                    Color.clear.aspectRatio(1, contentMode: .fit)
                        .overlay {
                            GeometryReader { geometry in
                                thumbnail(photo, width: geometry.size.width, height: geometry.size.height)
                            }
                        }
                        .clipped()
                } else {
                    thumbnail(photo, width: 116, height: 88)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title)，第 \(index + 1) 张照片，共 \(photos.count) 张")
        }
    }

    private func thumbnail(_ photo: Photo, width: CGFloat, height: CGFloat) -> some View {
        HikingRoutePublicThumbnail(api: api, route: route, fileID: photo.thumbnailFileId,
                                   width: width, height: height, localURL: package?.file(photo.thumbnailFileId))
    }
}

private struct HikingPublicPhotoViewer: View {
    @Environment(\.dismiss) private var dismiss
    let api: DestinationAPI
    let route: HikingPublishedRoute
    let photos: [HikingRoutePhotoStrip.Photo]
    let title: String
    let package: HikingDownloadedRoute?
    @State var selectedID: UUID?

    var body: some View {
        NavigationStack {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(photos) { photo in
                        GeometryReader { bounds in
                            HikingRoutePublicThumbnail(
                                api: api, route: route, fileID: photo.fileId, width: bounds.size.width,
                                height: bounds.size.height, localURL: package?.file(photo.thumbnailFileId),
                                fullSize: true
                            )
                        }
                        .containerRelativeFrame(.horizontal)
                        .id(photo.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $selectedID)
            .scrollIndicators(.hidden)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                if let index = photos.firstIndex(where: { $0.id == selectedID }) {
                    Text("\(index + 1) / \(photos.count)").font(.subheadline.monospacedDigit())
                        .accessibilityLabel("第 \(index + 1) 张，共 \(photos.count) 张")
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

private struct ZoomableRouteImage: View {
    let image: UIImage
    @State private var zoom: CGFloat = 1
    @GestureState private var magnification: CGFloat = 1

    var body: some View {
        GeometryReader { proxy in
            let factor = min(5, max(1, zoom * magnification))
            ScrollView([.horizontal, .vertical]) {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(width: proxy.size.width * factor, height: proxy.size.height * factor)
            }
            .scrollDisabled(factor <= 1)
            .scrollIndicators(.hidden)
            .simultaneousGesture(MagnifyGesture()
                .updating($magnification) { value, state, _ in state = value.magnification }
                .onEnded { zoom = min(5, max(1, zoom * $0.magnification)) })
            .onTapGesture(count: 2) { zoom = zoom > 1 ? 1 : 2 }
            .accessibilityAction(named: zoom > 1 ? "缩小" : "放大") { zoom = zoom > 1 ? 1 : 2 }
        }
    }
}

struct HikingRoutePublicThumbnail: View {
    let api: DestinationAPI
    let route: HikingPublishedRoute
    let fileID: UUID
    var width: CGFloat = 116
    var height: CGFloat = 88
    var showsLoadingStatus = true
    var localURL: URL?
    var fullSize = false

    @State private var image: UIImage?
    @State private var failed = false
    @State private var retry = 0

    private static let transfers = HikingOSSFiles.makeTransferSession()

    var body: some View {
        ZStack {
            if let image, fullSize {
                ZoomableRouteImage(image: image)
            } else if let image {
                Image(uiImage: image).resizable().scaledToFill()
                    .accessibilityLabel("线路照片缩略图")
            }
            if failed && showsLoadingStatus {
                if fullSize {
                    VStack {
                        Spacer()
                        Button {
                            retry += 1
                        } label: {
                            Label(image == nil ? "重新加载照片" : "联网后查看大图", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.borderedProminent)
                        .padding()
                    }
                } else {
                    Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary)
                }
            } else if image == nil && showsLoadingStatus {
                ProgressView().accessibilityLabel("正在加载线路照片")
            }
        }
        .frame(width: width, height: height)
        .background {
            if showsLoadingStatus && !fullSize { Rectangle().fill(.quaternary) }
        }
        .clipShape(.rect(cornerRadius: showsLoadingStatus && !fullSize ? 8 : 0))
        .task(id: TaskIdentity(version: route.versionId, file: fileID, retry: retry)) { await load() }
    }

    private struct TaskIdentity: Equatable {
        let version: String
        let file: UUID
        let retry: Int
    }

    @State private var loadedThumbnail: TaskIdentity?

    private func load() async {
        let identity = TaskIdentity(version: route.versionId, file: fileID, retry: retry)
        if !fullSize, localURL == nil, loadedThumbnail == identity, image != nil { return }
        loadedThumbnail = nil
        image = nil
        failed = false
        if let localURL, let thumbnail = UIImage(contentsOfFile: localURL.path) {
            image = thumbnail
            if !fullSize { return }
        }
        for attempt in 0...1 {
            do {
                let links = try await api.offlineFileLinks(versionID: route.versionId, fileIDs: [fileID])
                guard links.count == 1, let link = links.first, link.fileId == fileID,
                      (1...(fullSize ? 16_000_000 : 4_000_000)).contains(link.size) else { throw HikingOfflineRouteError.response }
                var request = try HikingOSSFiles.signedRequest(link.url, method: "GET")
                request.timeoutInterval = 20
                let (temporary, response) = try await Self.transfers.download(for: request)
                defer { try? FileManager.default.removeItem(at: temporary) }
                try HikingOSSFiles.check(response)
                let size = link.size
                let sha256 = link.sha256
                try await Task.detached(priority: .utility) {
                    try HikingOSSFiles.verify(temporary, size: size, sha256: sha256)
                }.value
                try Task.checkCancellation()
                guard let thumbnail = UIImage(contentsOfFile: temporary.path) else { throw HikingOfflineRouteError.response }
                image = thumbnail
                if !fullSize, localURL == nil { loadedThumbnail = identity }
                return
            } catch HikingOSSFileError.ossStatus(let status) where [401, 403].contains(status) && attempt == 0 {
                continue
            } catch {
                if !Task.isCancelled { failed = true }
                return
            }
        }
    }
}
