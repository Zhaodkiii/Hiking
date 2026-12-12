import SwiftUI

struct HikingRoutePublicContent: View {
    let route: HikingPublishedRoute
    let api: DestinationAPI
    var showsEmptyWaypoints = false

    var body: some View {
        let waypoints = route.waypoints ?? []
        if showsEmptyWaypoints || !waypoints.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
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
                                if let note = point.description, !note.isEmpty {
                                    Text(note).font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                        thumbnails(point.photos).padding(.leading, 35)
                    }
                    .padding(.vertical, 8)
                    .frame(minHeight: 44, alignment: .leading)
                    if point.id != waypoints.last?.id {
                        Divider().padding(.leading, 35)
                    }
                }
            }
        }
        if let photos = route.photos, !photos.isEmpty {
            Divider()
            Text("线路照片").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            thumbnails(photos)
        }
    }

    @ViewBuilder
    private func thumbnails(_ photos: [HikingOfflineWaypoints.Waypoint.Photo]) -> some View {
        if !photos.isEmpty {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(photos) { photo in
                        HikingRoutePublicThumbnail(api: api, route: route, fileID: photo.thumbnailFileId)
                    }
                }
            }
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

    @State private var image: UIImage?
    @State private var failed = false
    @State private var retry = 0

    private static let transfers = HikingOSSFiles.makeTransferSession()

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .accessibilityLabel("线路照片缩略图")
            } else if failed && showsLoadingStatus {
                Button {
                    retry += 1
                } label: {
                    Label("重载照片", systemImage: "arrow.clockwise")
                        .font(.caption)
                }
            } else if showsLoadingStatus {
                ProgressView().accessibilityLabel("正在加载线路照片")
            }
        }
        .frame(width: width, height: height)
        .background {
            if showsLoadingStatus { Rectangle().fill(.quaternary) }
        }
        .clipShape(.rect(cornerRadius: showsLoadingStatus ? 8 : 0))
        .task(id: TaskIdentity(version: route.versionId, file: fileID, retry: retry)) { await load() }
    }

    private struct TaskIdentity: Equatable {
        let version: String
        let file: UUID
        let retry: Int
    }

    private func load() async {
        image = nil
        failed = false
        for attempt in 0...1 {
            do {
                let links = try await api.offlineFileLinks(routeID: route.id, version: route.versionNo, fileIDs: [fileID])
                guard links.count == 1, let link = links.first, link.fileId == fileID,
                      (1...4_000_000).contains(link.size) else { throw HikingOfflineRouteError.response }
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
