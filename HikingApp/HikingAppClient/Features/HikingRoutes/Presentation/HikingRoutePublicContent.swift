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
            .imagePreviewPresentation(item: $selection) { selected in
                let start = photos.firstIndex { $0.id == selected.id } ?? 0
                UnifiedFilePreview(count: photos.count, startIndex: start, thumbnail: { index in
                    let id = photos[index].thumbnailFileId
                    if let url = package?.file(id), let local = await HikingWaypointThumbnail.mapImage(at: url) {
                        return local
                    }
                    guard let data = try? await RouteImageDownload.data(api: api, route: route, fileID: id, limit: 4_000_000)
                    else { return nil }
                    return await UIImage(data: data)?.byPreparingThumbnail(ofSize: CGSize(width: 144, height: 144))
                }) { index, files in
                    let photo = photos[index]
                    do {
                        let data = try await RouteImageDownload.data(api: api, route: route, fileID: photo.fileId, limit: 16_000_000)
                        return try await files.image(data: data, title: title)
                    } catch {
                        try Task.checkCancellation()
                        guard let package else { throw error }
                        return try await files.image(at: package.file(photo.thumbnailFileId), title: "\(title) · 离线缩略图")
                    }
                }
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

private enum RouteImageDownload {
    private static let transfers = HikingOSSFiles.makeTransferSession()

    static func data(api: DestinationAPI, route: HikingPublishedRoute, fileID: UUID, limit: Int) async throws -> Data {
        for attempt in 0...1 {
            do {
                let links = try await api.offlineFileLinks(versionID: route.versionId, fileIDs: [fileID])
                guard links.count == 1, let link = links.first, link.fileId == fileID,
                      (1...limit).contains(link.size) else { throw HikingOfflineRouteError.response }
                var request = try HikingOSSFiles.signedRequest(link.url, method: "GET")
                request.timeoutInterval = 20
                let (temporary, response) = try await Self.transfers.download(for: request)
                defer { try? FileManager.default.removeItem(at: temporary) }
                try HikingOSSFiles.check(response)
                let size = link.size
                let sha256 = link.sha256
                return try await Task.detached(priority: .utility) {
                    try HikingOSSFiles.verify(temporary, size: size, sha256: sha256)
                    return try Data(contentsOf: temporary)
                }.value
            } catch HikingOSSFileError.ossStatus(let status) where [401, 403].contains(status) && attempt == 0 {
                continue
            }
        }
        throw HikingOfflineRouteError.response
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

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
                    .accessibilityLabel("线路照片缩略图")
            }
            if failed && showsLoadingStatus {
                Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary)
            } else if image == nil && showsLoadingStatus {
                ProgressView().accessibilityLabel("正在加载线路照片")
            }
        }
        .frame(width: width, height: height)
        .background {
            if showsLoadingStatus { Rectangle().fill(.quaternary) }
        }
        .clipShape(.rect(cornerRadius: showsLoadingStatus ? 8 : 0))
        .task(id: TaskIdentity(version: route.versionId, file: fileID)) { await load() }
    }

    private struct TaskIdentity: Equatable {
        let version: String
        let file: UUID
    }

    @State private var loadedThumbnail: TaskIdentity?

    private func load() async {
        let identity = TaskIdentity(version: route.versionId, file: fileID)
        if localURL == nil, loadedThumbnail == identity, image != nil { return }
        loadedThumbnail = nil
        image = nil
        failed = false
        if let localURL, let thumbnail = UIImage(contentsOfFile: localURL.path) {
            image = thumbnail
            return
        }
        do {
            let data = try await RouteImageDownload.data(api: api, route: route, fileID: fileID, limit: 4_000_000)
            try Task.checkCancellation()
            guard let thumbnail = UIImage(data: data) else { throw HikingOfflineRouteError.response }
            image = thumbnail
            loadedThumbnail = identity
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
