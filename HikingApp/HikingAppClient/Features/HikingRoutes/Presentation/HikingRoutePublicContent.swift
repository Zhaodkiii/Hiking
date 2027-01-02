import MapKit
import SwiftUI

struct HikingRoutePublicContent: View {
    let route: HikingPublishedRoute
    let api: DestinationAPI
    var cursor: RouteDetailCursor? = nil
    var body: some View {
        let album = route.blockedForImageRead(api) ? [] : TrailPhotoStop.album(route)
        let highlights = TrailHighlight.make(route, album: album)
        if !highlights.isEmpty {
            TrailPhotoSection(api: api, route: route, album: album, highlights: highlights, cursor: cursor)
                .id(TrailLinkScope(server: api.baseURL, account: api.accountID, version: route.versionId))
        }
    }

    static func ordered(_ points: [HikingOfflineWaypoints.Waypoint]) -> [HikingOfflineWaypoints.Waypoint] {
        func rank(_ point: HikingOfflineWaypoints.Waypoint) -> Double {
            if point.name == "起点" || point.category == "start" { return -1 }
            if point.name == "终点" || point.category == "end" { return .infinity }
            return point.mileage == nil ? .greatestFiniteMagnitude : point.distanceFromStartM ?? 0
        }
        return points.sorted { rank($0) < rank($1) }
    }
}

struct TrailPointSheet: ViewModifier {
    let route: HikingPublishedRoute
    let api: DestinationAPI
    @Binding var selected: HikingOfflineWaypoints.Waypoint?

    func body(content: Content) -> some View {
        content
            .sheet(item: $selected) { point in
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            Text(TrailHighlight.title(point)).font(.title2.bold())
                            HStack {
                                if let mileage = point.mileage { Text(mileage) }
                                if let height = route.altitude(atMileage: point.distanceFromStartM) {
                                    Label(String(format: "%.0f m", height), systemImage: "mountain.2")
                                }
                            }.font(.subheadline).foregroundStyle(HikingDiscoveryStyle.forest)
                            if let note = point.description, !note.isEmpty { Text(note) }
                            if let location = point.location {
                                let center = HikingCoordinates.mapPoint(location)
                                Map(initialPosition: .region(MKCoordinateRegion(center: center, latitudinalMeters: 800, longitudinalMeters: 800)),
                                    interactionModes: [.zoom, .pan]) {
                                    Marker(TrailHighlight.title(point), coordinate: center).tint(HikingDiscoveryStyle.forest)
                                }.frame(height: 200).clipShape(.rect(cornerRadius: 16))
                                Text(String(format: "%.6f°, %.6f°", point.lat, point.lon))
                                    .font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            HikingRoutePhotoStrip(api: api, route: route, photos: point.photos, title: TrailHighlight.title(point))
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
                    }
                    .navigationTitle(L10n.ui("沿途看点")).navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(L10n.ui("关闭")) { selected = nil }
                        }
                    }
                }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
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
    var panoramic = false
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
                        LazyHStack(spacing: 8) { photoButtons }.scrollTargetLayout()
                    }
                    .scrollIndicators(.hidden)
                    .scrollTargetBehavior(.viewAligned)
                }
            }
            .modifier(RoutePhotoPreview(api: api, route: route, photos: photos, title: title,
                                        package: package, photoTransition: photoTransition, selection: $selection))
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
                } else if panoramic {
                    GeometryReader { proxy in
                        thumbnail(photo, width: proxy.size.width, height: proxy.size.height)
                    }
                    .frame(height: 148).containerRelativeFrame(.horizontal)
                    .clipShape(.rect(cornerRadius: 14))
                } else {
                    thumbnail(photo, width: 116, height: 88)
                }
            }
            .buttonStyle(.plain)
            .matchedTransitionSource(id: photo.id, in: photoTransition)
            .accessibilityLabel(L10n.ui("{1}，第 {2} 张照片，共 {3} 张", "\(title)", "\(index + 1)", "\(photos.count)"))
        }
    }

    private func thumbnail(_ photo: Photo, width: CGFloat, height: CGFloat) -> some View {
        HikingRoutePublicThumbnail(api: api, route: route, fileID: photo.thumbnailFileId,
                                   width: width, height: height, localURL: package?.file(photo.thumbnailFileId))
    }
}

private struct TrailLinkScope: Hashable {
    let server: URL
    let account: Int64?
    let version: String
}

/// One visible album owns the signatures. Only the image pipeline's network miss path asks for them.
@MainActor
final class TrailPhotoLinks {
    static let batchSize = 20
    private var cache: [UUID: (link: HikingOfflineFileLink, expires: Date)] = [:]
    private var pending: [[UUID]: Task<[UUID: HikingOfflineFileLink], Error>] = [:]

    static func batch(_ album: [TrailPhotoStop], at index: Int) -> [UUID] {
        let start = index / batchSize * batchSize
        var seen = Set<UUID>()
        return album.dropFirst(start).prefix(batchSize).map(\.photo.thumbnailFileId).filter { seen.insert($0).inserted }
    }

    func link(for id: UUID, batch: [UUID], rejecting: URL? = nil,
              fetch: @escaping @MainActor ([UUID]) async throws -> [HikingOfflineFileLink]) async throws -> HikingOfflineFileLink {
        try Task.checkCancellation()
        if let hit = cache[id], hit.expires.timeIntervalSinceNow > 15, hit.link.url != rejecting {
            return hit.link
        }
        let task: Task<[UUID: HikingOfflineFileLink], Error>
        if let active = pending[batch] {
            task = active
        } else {
            task = Task { @MainActor in
                defer { pending[batch] = nil }
                let links = try await fetch(batch)
                guard links.count == batch.count, Set(links.map(\.fileId)) == Set(batch) else {
                    throw HikingOfflineRouteError.response
                }
                for link in links {
                    let expiry = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(link.expiresAt))
                        ?? (try? Date.ISO8601FormatStyle().parse(link.expiresAt))
                    if let expiry { cache[link.fileId] = (link, expiry) }
                }
                return Dictionary(uniqueKeysWithValues: links.map { ($0.fileId, $0) })
            }
            pending[batch] = task
        }
        let links = try await task.value
        try Task.checkCancellation()
        guard let link = links[id] else { throw HikingOfflineRouteError.response }
        return link
    }
}

struct TrailPhotoRequest {
    let links: TrailPhotoLinks
    let batch: [UUID]
    let inWindow: Bool
    let deferMiss: Bool
    let selected: Bool
    let display: (UIImage) -> Void
}

extension HikingPublishedRoute {
    func blockedForImageRead(_ api: DestinationAPI) -> Bool {
        guard let routeID = UUID(uuidString: id) else { return true }
        guard let version = UUID(uuidString: versionId) else { return true }
        return HikingRouteAccess.isBlocked(routeID: routeID, server: api.baseURL)
            || HikingRouteAccess.isBlocked(versionID: version, server: api.baseURL)
    }

    func warmHomeDisplay(_ api: DestinationAPI, fileID: UUID) async {
        await HikingImagePipeline.shared.warmCachedThumbnail(resource(api, id: fileID, large: true),
                                                             pixels: HikingRoutePublicThumbnail.displayPixels)
    }

    fileprivate func resource(_ api: DestinationAPI, id fileID: UUID, large: Bool = false,
                  prefetch: Bool = false, deferMiss: Bool = false,
                  links: TrailPhotoLinks? = nil, batch: [UUID] = []) -> HikingImagePipeline.Resource {
        let key = publicImageKey(server: api.baseURL, file: fileID, large: large)
        let limit = large ? 16_000_000 : 4_000_000
        var resource = HikingImagePipeline.Resource(key: key, limit: limit, lifetime: 7 * 86_400, persist: true) { _ in
            // Skip fleeting intermediate selections without delaying memory/disk hits or the opening page.
            if deferMiss { try await Task.sleep(for: .milliseconds(120)) }
            var rejected: URL?
            for attempt in 0...1 {
                guard !blockedForImageRead(api) else { throw CancellationError() }
                let link: HikingOfflineFileLink
                if let links {
                    link = try await links.link(for: fileID, batch: batch, rejecting: rejected) { ids in
                        try await api.offlineFileLinks(versionID: versionId, fileIDs: ids)
                    }
                } else {
                    let result = try await api.offlineFileLinks(versionID: versionId, fileIDs: [fileID])
                    guard result.count == 1, let first = result.first else { throw HikingOfflineRouteError.response }
                    link = first
                }
                try Task.checkCancellation()
                guard link.fileId == fileID, (1...limit).contains(link.size),
                      !blockedForImageRead(api) else { throw HikingOfflineRouteError.response }
                var request = try HikingOSSFiles.signedRequest(link.url, method: "GET")
                request.timeoutInterval = 20
                if prefetch {
                    request.allowsCellularAccess = false
                    request.allowsExpensiveNetworkAccess = false
                    request.allowsConstrainedNetworkAccess = false
                }
                let response = try await HikingImageTransfer.get(request, limit: link.size)
                if attempt == 0 && [401,403].contains(response.http.statusCode) {
                    rejected = link.url
                    continue
                }
                try HikingOSSFiles.check(response.http)
                guard response.http.statusCode == 200, response.bytes.count == link.size,
                      !blockedForImageRead(api) else { throw HikingOfflineRouteError.response }
                return (response, link.sha256)
            }
            throw HikingOfflineRouteError.response
        }
        resource.immutable = true // UUID and published version identify immutable bytes.
        resource.localBytes = {
            guard !blockedForImageRead(api) else { throw CancellationError() }
            let item = publicAlbum.first { (large ? $0.fileId : $0.thumbnailFileId) == fileID }
            guard let item, let digest = large ? item.displaySha256 : item.thumbnailSha256,
                  let size = large ? item.displaySize : item.thumbnailSize,
                  HikingOfflineManifest.isDigest(digest), (1...limit).contains(size) else { return nil }
            if !large, let owner = api.accountID,
               let data = HikingPreviewThumbnails.candidate(server: api.baseURL, account: owner, digest: digest),
               HikingUploadReuse.matches(data, sha256: digest, byteCount: size) { return data }
            let bytes = try await HikingOfflineRouteStore.shared.publicBytes(
                route: self, server: api.baseURL, id: fileID, size: size, digest: digest)
            guard !blockedForImageRead(api) else { throw CancellationError() }
            return bytes
        }
        return resource
    }
}

struct HikingRoutePublicThumbnail: View {
    let api: DestinationAPI
    let route: HikingPublishedRoute
    let fileID: UUID
    var width: CGFloat = 116
    var height: CGFloat = 88
    static let displayPixels = 1920
    var usesDisplay = false

    static func homeDisplay(api: DestinationAPI, route: HikingPublishedRoute,
                            photo: HikingRoutePhotoStrip.Photo, size: CGSize) -> Self {
        Self(api: api, route: route, fileID: photo.fileId, width: size.width, height: size.height,
             usesDisplay: true, showsLoadingStatus: false)
    }

    private var pixels: Int {
        usesDisplay ? Self.displayPixels : (max(width, height) > 180 ? 1280 : 640)
    }

    var showsLoadingStatus = true
    var localURL: URL?
    var trail: TrailPhotoRequest? = nil

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if !route.blockedForImageRead(api), let image = visibleThumbnail {
                Image(uiImage: image).resizable().scaledToFill()
                    .accessibilityLabel(L10n.ui("线路照片缩略图"))
            }
            if failed && showsLoadingStatus {
                Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary)
            } else if image == nil && showsLoadingStatus {
                Image(systemName: "photo").foregroundStyle(.tertiary)
                    .accessibilityLabel(L10n.ui("正在加载线路照片"))
            }
        }
        .frame(width: width, height: height)
        .background {
            if showsLoadingStatus { Rectangle().fill(.quaternary) }
        }
        .clipShape(.rect(cornerRadius: showsLoadingStatus ? 8 : 0))
        .task(id: trail?.inWindow == false ? nil : identity) {
            if trail?.inWindow != false { await load() }
        }
        .onChange(of: trail?.selected == true && loadedThumbnail == identity, initial: true) {
            if let trail, trail.selected, loadedThumbnail == identity, let image, !route.blockedForImageRead(api) {
                trail.display(image)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .hikingRouteAccessRevoked)) { event in
            guard let id = event.object as? UUID, id == UUID(uuidString: route.id) || id == UUID(uuidString: route.versionId) else { return }
            image = nil
            loadedThumbnail = nil
            failed = true
        }
    }

    private var visibleThumbnail: UIImage? {
        if loadedThumbnail == identity, let image { return image }
        guard !showsLoadingStatus, localURL == nil else { return nil }
        return HikingImagePipeline.shared.memoryImage(route.resource(api, id: fileID, large: usesDisplay), pixels: pixels)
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
            let thumbnail: UIImage
            if let localURL, let local = await HikingImageDecoder.shared.image(at: localURL, pixels: pixels) {
                thumbnail = local
            } else {
                let resource = route.resource(api, id: fileID, large: usesDisplay, deferMiss: trail?.deferMiss ?? false,
                                              links: trail?.links, batch: trail?.batch ?? [])
                thumbnail = try await HikingImagePipeline.shared.image(resource, pixels: pixels)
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

extension HikingRoutePhotoStrip {
    func wrapInAlbum() -> some View {
        ScrollView { self }.navigationTitle(L10n.ui("沿途风景")).navigationBarTitleDisplayMode(.inline)
    }
}

struct RoutePhotoPreview: ViewModifier {
    typealias Photo = HikingRoutePhotoStrip.Photo
    let api: DestinationAPI
    let route: HikingPublishedRoute
    let photos: [Photo]
    let title: String
    var package: HikingDownloadedRoute?
    let photoTransition: Namespace.ID
    @Binding var selection: Photo?
    var onPage: ((Int) -> Void)? = nil

    func body(content: Content) -> some View {
        content
            .imagePreviewPresentation(item: $selection, sourceID: \.id, in: photoTransition) { selected in
                let start = photos.firstIndex { $0.id == selected.id } ?? 0
                UnifiedFilePreview(count: photos.count, startIndex: start, onSelection: onPage, thumbnail: { index in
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
