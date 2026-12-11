import SwiftUI

struct HikingRoutePublicContent: View {
    let route: HikingPublishedRoute
    let api: DestinationAPI

    var body: some View {
        if let waypoints = route.waypoints, !waypoints.isEmpty {
            Divider()
            Text("线路点位").font(.headline)
            ForEach(waypoints) { point in
                VStack(alignment: .leading, spacing: 6) {
                    Label(point.name, systemImage: "mappin")
                        .font(.subheadline.weight(.medium))
                    if let note = point.description, !note.isEmpty {
                        Text(note).font(.subheadline).foregroundStyle(.secondary)
                    }
                    thumbnails(point.photos)
                }
            }
        }
        if let photos = route.photos, !photos.isEmpty {
            Divider()
            Text("线路照片").font(.headline)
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

private struct HikingRoutePublicThumbnail: View {
    let api: DestinationAPI
    let route: HikingPublishedRoute
    let fileID: UUID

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
            } else if failed {
                Button {
                    retry += 1
                } label: {
                    Label("重载照片", systemImage: "arrow.clockwise")
                        .font(.caption)
                }
            } else {
                ProgressView().accessibilityLabel("正在加载线路照片")
            }
        }
        .frame(width: 116, height: 88)
        .background(.quaternary)
        .clipShape(.rect(cornerRadius: 8))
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
