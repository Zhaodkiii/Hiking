import CoreLocation
import ImageIO
import SwiftUI

struct HikingPublicationPhotoChoice: Identifiable {
    let id: UUID
    let waypointID: UUID?
    let title: String
    let localURL: URL?
    var segmentID: String?
    var offsetMM: Int?
}

extension HikingRoutePublicationPreview {
    func thumbnailChoices(local: [HikingPublicationPhotoChoice] = []) -> [HikingPublicationPhotoChoice] {
        let locals = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let names = Dictionary(waypoints.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return photos.enumerated().map { index, item in
            let name = item.waypointId.flatMap { names[$0] } ?? L10n.ui("活动相册")
            return .init(id: item.id, waypointID: item.waypointId, title: L10n.ui("{1} · 照片 {2}", "\(name)", "\(index + 1)"),
                         localURL: locals[item.id]?.localURL)
        }
    }
}

/// Only public derivatives are reusable, scoped by server, owner and digest.
@MainActor
enum HikingPreviewThumbnails {
    private static let variants: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = 4_000_000
        cache.countLimit = 40
        for name in [Notification.Name.hikingCacheDidClear, .hikingRouteAccessRevoked,
                     UIApplication.didReceiveMemoryWarningNotification] {
            _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { HikingPreviewThumbnails.variants.removeAllObjects() }
            }
        }
        return cache
    }()
    static func remember(_ data: Data, server: URL, account: Int64, digest: String) {
        guard HikingCacheConfiguration.uploadReuseEnabled else { return }
        let key = HikingCacheKey.digest([server.absoluteString, String(account), "reviewThumbnail", digest])
        variants.setObject(data as NSData, forKey: key as NSString, cost: data.count)
    }

    static func candidate(server: URL, account: Int64, digest: String) -> Data? {
        let key = HikingCacheKey.digest([server.absoluteString, String(account), "reviewThumbnail", digest])
        return variants.object(forKey: key as NSString) as Data?
    }

}

struct HikingRoutePublicationReview: View {
    let preview: HikingRoutePublicationPreview
    let destinationName: String?
    let photos: [HikingPublicationPhotoChoice]
    let sending: Bool
    let hasSubmitted: Bool
    let error: String?
    let publish: () -> Void


    private var mapWaypoints: [HikingWaypoint] {
        preview.waypoints.compactMap { point in
            guard let coordinate = HikingGeometry.coordinate([point.lon, point.lat]) else { return nil }
            return HikingWaypoint(id: point.id.uuidString, coordinate: coordinate, title: point.name,
                                  note: point.description ?? "", createdAt: .distantPast, photoURL: nil,
                                  symbol: "mappin")
        }
    }

    var body: some View {
        List {
            Section {
                Text(preview.title).font(.headline)
                if let destinationName { LabeledContent(L10n.ui("所属目的地"), value: destinationName) }
                LabeledContent(L10n.ui("公开里程"), value: (preview.distanceM / 1_000).formatted(.number.precision(.fractionLength(2))) + " km")
                HikingSavedRouteMap(segments: preview.geometry.lines, waypoints: mapWaypoints, interactive: true,
                                   onSelect: { _ in }, onCluster: { _ in })
                    .id(preview.id)
                    .frame(height: 240)
                    .accessibilityLabel(L10n.ui("裁剪后公开轨迹，共 {1} 段", "\(preview.geometry.lines.count)"))
                if let warning = preview.warnings, !warning.isEmpty {
                    ForEach(warning.indices, id: \.self) { index in
                        Label(warning[index], systemImage: "info.circle")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            Section(L10n.ui("标记 · {1}", "\(preview.waypoints.count)")) {
                if preview.waypoints.isEmpty { Text(L10n.ui("没有公开标记")).foregroundStyle(.secondary) }
                ForEach(preview.waypoints) { point in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(point.name)
                        if let description = point.description, !description.isEmpty {
                            Text(description).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section(L10n.ui("照片 · {1}", "\(preview.photos.count)")) {
                if preview.photos.isEmpty { Text(L10n.ui("没有公开照片")).foregroundStyle(.secondary) }
                ForEach(preview.photos) { photo in
                    let choice = photos.first { $0.id == photo.id }
                    HikingPublicationPhotoRow(choice: choice, title: choice?.title ?? L10n.ui("活动照片"))
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .navigationTitle(L10n.ui("核对公开内容"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(sending)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if sending {
                    ProgressView(L10n.ui("正在确认公开线路…"))
                        .frame(maxWidth: .infinity, minHeight: 46)
                } else {
                    Text(L10n.ui("所有人都能查看并下载预览中的线路、标记和照片。"))
                        .font(.footnote).foregroundStyle(.secondary)
                    Button(action: publish) {
                        Text(hasSubmitted ? L10n.ui("重新确认发布结果") : L10n.ui("公开发布"))
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glassProminent)
                    .accessibilityIdentifier("hiking.publication.confirm")
                }
            }
            .padding(.horizontal).padding(.bottom, 6)
            .background(.bar)
        }

    }
}

struct HikingPublicationPhotoRow: View {
    @Environment(\.destinationAPI) private var api
    let choice: HikingPublicationPhotoChoice?
    let title: String
    var imageOnly = false
    private struct Source: Equatable {
        let server: URL?
        let owner: Int64?
        let id: UUID?
        let local: URL?
    }
    @State private var thumbnail: UIImage?
    @State private var failed = false

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFill()
                } else {
                    Image(systemName: failed ? "photo.badge.exclamationmark" : "photo")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: imageOnly ? 82 : 48, height: imageOnly ? 82 : 48)
            .background(.quaternary).clipShape(.rect(cornerRadius: 8))
            .accessibilityLabel(title)
            .accessibilityHidden(!imageOnly)
            if !imageOnly {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if failed { Text(L10n.ui("预览暂不可用")).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
        .task(id: Source(server: api?.baseURL, owner: api?.accountID, id: choice?.id,
                         local: choice?.localURL)) {
            thumbnail = nil
            failed = false
            guard let choice else { failed = true; return }
            if let local = choice.localURL, let image = await Self.image(at: local) {
                guard !Task.isCancelled else { return }
                thumbnail = image
                return
            }
            if !Task.isCancelled { failed = true }
        }
    }

    @concurrent private static func image(at url: URL) async -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 180
              ] as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
    }
}

struct HikingPublicationDestinationPicker: View {
    let api: DestinationAPI
    let selectedID: String?
    var matches:[HikingDestinationCandidates.Match]=[]
    var segments:[[CLLocationCoordinate2D]]=[]
    @State private var croppedMatches:[HikingDestinationCandidates.Match]?
    private var suggestions:[HikingDestinationCandidates.Match] {croppedMatches ?? matches}
    let select: (HikingDestination) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [HikingDestination] = []
    @State private var cursor: String?
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if query.isEmpty,!suggestions.isEmpty {
                    Section {
                        ForEach(suggestions){match in
                            Button {select(match.destination);dismiss()}label:{
                                HStack{
                                    VStack(alignment:.leading){
                                        Text(match.destination.name).foregroundStyle(Color.primary)
                                        Text([match.startHit ? L10n.ui("起点"):nil,match.insideM>=500 ? L10n.ui("途经"):nil,match.endHit ? L10n.ui("终点"):nil].compactMap{$0}.joined(separator:" · ")).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if selectedID==match.id {Image(systemName:"checkmark")}
                                }
                            }
                        }
                    }header:{Text(L10n.ui("按保留路段推荐"))} footer:{Text(L10n.ui("只需选择一个主要地点，其他地点由公开轨迹自动关联。"))}
                }
                ForEach(results.filter{item in !query.isEmpty || !suggestions.contains{$0.id==item.id}}) { item in
                    Button {
                        select(item)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.name).foregroundStyle(.primary)
                                Text(item.regionCode).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if selectedID == item.id { Image(systemName: "checkmark") }
                        }
                    }
                }
                if loading {
                    ProgressView(L10n.ui("正在搜索…"))
                } else if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button(L10n.ui("重新搜索")) { Task { await search() } }
                } else if results.isEmpty {
                    Text(L10n.ui("没有找到已公开的目的地。")).foregroundStyle(.secondary)
                }
                if let cursor {
                    Button(L10n.ui("加载更多")) { Task { await search(cursor) } }.disabled(loading)
                }
            }
            .navigationTitle(L10n.ui("所属地点"))
            .task {
                if !segments.isEmpty {
                    croppedMatches=try? await api.candidates(segments:HikingGeometry.preview(segments).lines).items
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: L10n.ui("搜索地点或别名"))
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("关闭")) { dismiss() } } }
            .task(id: query) {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                await search()
            }
        }
    }

    private func search(_ next: String? = nil) async {
        let term = query
        if next == nil { results = []; cursor = nil }
        loading = true
        error = nil
        defer { if term == query && !Task.isCancelled { loading = false } }
        do {
            let response = try await api.destinations(query: term, cursor: next)
            guard term == query, !Task.isCancelled else { return }
            if next == nil { results = response.items } else { results += response.items }
            cursor = response.nextCursor
        } catch {
            guard term == query, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}

struct HikingPublicationContents: View {
    let preview: HikingRoutePublicationPreview
    let choices: [HikingPublicationPhotoChoice]

    var body: some View {
        let byID = Dictionary(choices.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let grouped = Dictionary(grouping: preview.photos, by: \.waypointId)
        Section(L10n.ui("标记点 · {1}", "\(preview.waypoints.count)")) {
            ForEach(preview.waypoints) { point in
                VStack(alignment: .leading, spacing: 6) {
                    Label(point.name, systemImage: "mappin")
                    if let note = point.description, !note.isEmpty {
                        Text(note).font(.subheadline).foregroundStyle(.secondary)
                    }
                    if let photos = grouped[point.id] {
                        ScrollView(.horizontal) {
                            LazyHStack {
                                ForEach(photos) { photo in
                                    HikingPublicationPhotoRow(choice: byID[photo.id], title: point.name, imageOnly: true)
                                }
                            }
                        }
                    }
                }
            }
            if preview.waypoints.isEmpty { Text(L10n.ui("没有公开标记点")).foregroundStyle(.secondary) }
        }
        if let unlinked = grouped[nil] {
            Section(L10n.ui("沿途照片 · {1}", "\(unlinked.count)")) {
                ForEach(unlinked) { photo in
                    HikingPublicationPhotoRow(choice: byID[photo.id], title: byID[photo.id]?.title ?? L10n.ui("活动照片"))
                }
            }
        }
    }
}
