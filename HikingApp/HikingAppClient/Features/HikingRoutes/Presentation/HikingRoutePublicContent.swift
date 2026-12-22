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
    @Namespace private var photoTransition
    @State private var selection: Photo?

    var body: some View {
        if !photos.isEmpty && !route.blockedForImageRead(api) {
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
            .imagePreviewPresentation(item: $selection, sourceID: \.id, in: photoTransition) { selected in
                let start = photos.firstIndex { $0.id == selected.id } ?? 0
                UnifiedFilePreview(count: photos.count, startIndex: start, thumbnail: { index in
                    guard !route.blockedForImageRead(api) else { return nil }
                    let id = photos[index].thumbnailFileId
                    if let url = package?.file(id), let local = await HikingWaypointThumbnail.mapImage(at: url) {
                        return local
                    }
                    let resource = route.resource(api, id: id)
                    if let visible = HikingImagePipeline.shared.memoryImage(resource, pixels: 640) { return visible }
                    return try? await HikingImagePipeline.shared.image(resource, pixels: 144)
                }, placeholder: { index in
                    guard !route.blockedForImageRead(api) else { return nil }
                    let id = photos[index].thumbnailFileId
                    if let url = package?.file(id), let image = await HikingImageDecoder.shared.image(at: url, pixels: 640) {
                        return image
                    }
                    return await HikingImagePipeline.shared.localImage(route.resource(api, id: id), pixels: 640)
                }) { index, files in
                    let photo = photos[index]
                    guard !route.blockedForImageRead(api) else { throw CancellationError() }
                    do {
                        let data = try await HikingImagePipeline.shared.bytes(route.resource(api, id: photo.fileId, large: true, deferMiss: index != start))
                        try Task.checkCancellation()
                        guard !route.blockedForImageRead(api) else { throw CancellationError() }
                        if photos.indices.contains(index + 1), package == nil {
                            let next = photos[index + 1].thumbnailFileId
                            HikingImagePipeline.shared.prefetchThumbnail(route.resource(api, id: next, prefetch: true))
                        }
                        return try await files.image(data: data, title: title)
                    } catch let failure as URLError where [.notConnectedToInternet, .timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost].contains(failure.code) {
                        try Task.checkCancellation()
                        guard !route.blockedForImageRead(api) else { throw CancellationError() }
                        if let package {
                            return try await files.image(at: package.file(photo.thumbnailFileId), title: title, isThumbnail: true)
                        }
                        let thumbnail = try await HikingImagePipeline.shared.cachedBytes(route.resource(api, id: photo.thumbnailFileId))
                        return try await files.image(data: thumbnail, title: title, isThumbnail: true)
                    }
                }
                .onDisappear { HikingImagePipeline.shared.stopPrefetch() }
                .onReceive(NotificationCenter.default.publisher(for: .hikingRouteAccessRevoked)) { event in
                    if let id = event.object as? UUID, id == UUID(uuidString: route.id) || id == UUID(uuidString: route.versionId) { selection = nil }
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
            .matchedTransitionSource(id: photo.id, in: photoTransition)
            .accessibilityLabel("\(title)，第 \(index + 1) 张照片，共 \(photos.count) 张")
        }
    }

    private func thumbnail(_ photo: Photo, width: CGFloat, height: CGFloat) -> some View {
        HikingRoutePublicThumbnail(api: api, route: route, fileID: photo.thumbnailFileId,
                                   width: width, height: height, localURL: package?.file(photo.thumbnailFileId))
    }
}

private extension HikingPublishedRoute {
    func blockedForImageRead(_ api: DestinationAPI) -> Bool {
        guard let routeID = UUID(uuidString: id) else { return true }
        guard let version = UUID(uuidString: versionId) else { return true }
        return HikingRouteAccess.isBlocked(routeID: routeID, server: api.baseURL)
            || HikingRouteAccess.isBlocked(versionID: version, server: api.baseURL)
    }

    func resource(_ api: DestinationAPI, id fileID: UUID, large: Bool = false,
                  prefetch: Bool = false, deferMiss: Bool = false) -> HikingImagePipeline.Resource {
        let key = HikingCacheKey(.image, scope: "public", parts: [
            api.baseURL.absoluteString, "route", id.lowercased(), versionId, fileID.uuidString, large ? "display" : "thumb"
        ])
        let limit = large ? 16_000_000 : 4_000_000
        return HikingImagePipeline.Resource(key: key, limit: limit, lifetime: 7 * 86_400, persist: true) { _ in
            // Skip fleeting intermediate selections without delaying memory/disk hits or the opening page.
            if deferMiss { try await Task.sleep(for: .milliseconds(120)) }
            for attempt in 0...1 {
                guard !blockedForImageRead(api) else { throw CancellationError() }
                let links = try await api.offlineFileLinks(versionID: versionId, fileIDs: [fileID])
                try Task.checkCancellation()
                guard links.count == 1, let link = links.first, link.fileId == fileID,
                      (1...limit).contains(link.size) else { throw HikingOfflineRouteError.response }
                var request = try HikingOSSFiles.signedRequest(link.url, method: "GET")
                request.timeoutInterval = 20
                if prefetch {
                    request.allowsCellularAccess = false
                    request.allowsExpensiveNetworkAccess = false
                    request.allowsConstrainedNetworkAccess = false
                }
                let response = try await HikingImageTransfer.get(request, limit: link.size)
                if attempt == 0 && [401,403].contains(response.http.statusCode) { continue }
                try HikingOSSFiles.check(response.http)
                guard response.http.statusCode == 200, response.bytes.count == link.size,
                      !blockedForImageRead(api) else { throw HikingOfflineRouteError.response }
                return (response, link.sha256)
            }
            throw HikingOfflineRouteError.response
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

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image, loadedThumbnail == identity, !route.blockedForImageRead(api) {
                Image(uiImage: image).resizable().scaledToFill()
                    .accessibilityLabel("线路照片缩略图")
            }
            if failed && showsLoadingStatus {
                Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary)
            } else if image == nil && showsLoadingStatus {
                Image(systemName: "photo").foregroundStyle(.tertiary)
                    .accessibilityLabel("正在加载线路照片")
            }
        }
        .frame(width: width, height: height)
        .background {
            if showsLoadingStatus { Rectangle().fill(.quaternary) }
        }
        .clipShape(.rect(cornerRadius: showsLoadingStatus ? 8 : 0))
        .task(id: identity) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .hikingRouteAccessRevoked)) { event in
            guard let id = event.object as? UUID, id == UUID(uuidString: route.id) || id == UUID(uuidString: route.versionId) else { return }
            image = nil
            loadedThumbnail = nil
            failed = true
        }
    }

    private var identity: TaskIdentity {
        TaskIdentity(server: api.baseURL, version: route.versionId, file: fileID)
    }

    private struct TaskIdentity: Equatable {
        let server: URL
        let version: String
        let file: UUID
    }

    @State private var loadedThumbnail: TaskIdentity?

    private func load() async {
        guard !route.blockedForImageRead(api) else { failed = true; return }
        if loadedThumbnail == identity, image != nil { return }
        failed = false
        do {
            let pixels = max(width, height) > 180 ? 1280 : 640
            let thumbnail: UIImage
            if let localURL, let local = await HikingImageDecoder.shared.image(at: localURL, pixels: pixels) {
                thumbnail = local
            } else {
                thumbnail = try await HikingImagePipeline.shared.image(route.resource(api, id: fileID), pixels: pixels)
            }
            try Task.checkCancellation()
            guard !route.blockedForImageRead(api) else { return }
            image = thumbnail
            loadedThumbnail = identity
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
