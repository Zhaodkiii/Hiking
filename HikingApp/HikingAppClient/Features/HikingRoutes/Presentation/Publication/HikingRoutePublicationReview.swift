import CoreLocation
import ImageIO
import SwiftUI

struct HikingPublicationPhotoChoice: Identifiable {
    let id: UUID
    let waypointID: UUID?
    let title: String
    let localURL: URL?
    let activityID: UUID
    let revision: Int64
    let fileID: UUID
    let size: Int
    let sha256: String
}

struct HikingPublicationSelection: View {
    let activity: HikingCloudActivityRevision
    let photoChoices: [HikingPublicationPhotoChoice]
    @Binding var waypointIDs: Set<UUID>
    @Binding var attachmentIDs: Set<UUID>

    var body: some View {
        if !activity.waypoints.isEmpty {
            Section {
                ForEach(activity.waypoints, id: \.id) { point in
                    Toggle(isOn: pointSelection(point.id)) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(point.name)
                            if let note = point.description, !note.isEmpty {
                                Text(note).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(waypointIDs.count >= 100 && !waypointIDs.contains(point.id))
                }
            } header: {
                Text("公开标记")
            } footer: {
                Text("最多选择 100 个标记。发布前会核对每个标记是否仍在保留的轨迹范围内。")
            }
        }
        if !photoChoices.isEmpty {
            Section {
                ForEach(photoChoices) { photo in
                    let parentSelected = photo.waypointID.map { waypointIDs.contains($0) } ?? true
                    Toggle(isOn: photoSelection(photo.id)) {
                        HikingPublicationPhotoRow(choice: photo, title: photo.title)
                    }
                    .disabled(!parentSelected || attachmentIDs.count >= 12 && !attachmentIDs.contains(photo.id))
                    .accessibilityHint(parentSelected ? "可选择公开此照片" : "先选择这张照片的沿途标记")
                }
            } header: {
                Text("公开照片")
            } footer: {
                Text("最多选择 12 张照片。沿途照片需先选中关联的标记。")
            }
        }
    }

    private func pointSelection(_ id: UUID) -> Binding<Bool> {
        Binding {
            waypointIDs.contains(id)
        } set: { on in
            if on { waypointIDs.insert(id) }
            else {
                waypointIDs.remove(id)
                attachmentIDs.subtract(photoChoices.filter { $0.waypointID == id }.map(\.id))
            }
        }
    }

    private func photoSelection(_ id: UUID) -> Binding<Bool> {
        Binding {
            attachmentIDs.contains(id)
        } set: { on in
            if on { attachmentIDs.insert(id) }
            else { attachmentIDs.remove(id) }
        }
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
                if let destinationName { LabeledContent("所属目的地", value: destinationName) }
                LabeledContent("公开里程", value: (preview.distanceM / 1_000).formatted(.number.precision(.fractionLength(2))) + " km")
                HikingSavedRouteMap(segments: preview.geometry.lines, waypoints: mapWaypoints, interactive: true,
                                   onSelect: { _ in }, onCluster: { _ in })
                    .id(preview.id)
                    .frame(height: 240)
                    .accessibilityLabel("裁剪后公开轨迹，共 \(preview.geometry.lines.count) 段")
                if let warning = preview.warnings, !warning.isEmpty {
                    ForEach(warning.indices, id: \.self) { index in
                        Label(warning[index], systemImage: "info.circle")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            Section("标记 · \(preview.waypoints.count)") {
                if preview.waypoints.isEmpty { Text("没有公开标记").foregroundStyle(.secondary) }
                ForEach(preview.waypoints) { point in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(point.name)
                        if let description = point.description, !description.isEmpty {
                            Text(description).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("照片 · \(preview.photos.count)") {
                if preview.photos.isEmpty { Text("没有公开照片").foregroundStyle(.secondary) }
                ForEach(preview.photos) { photo in
                    let choice = photos.first { $0.id == photo.id }
                    HikingPublicationPhotoRow(choice: choice, title: choice?.title ?? "已选择的照片")
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .navigationTitle("核对公开内容")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(sending)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if sending {
                    ProgressView("正在确认公开线路…")
                        .frame(maxWidth: .infinity, minHeight: 46)
                } else {
                    Text("所有人都能查看并下载预览中的线路、标记和照片。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button(action: publish) {
                        Text(hasSubmitted ? "重新确认发布结果" : "公开发布")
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
            .frame(width: 48, height: 48)
            .background(.quaternary).clipShape(.rect(cornerRadius: 8))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if failed {
                    Text("预览暂不可用").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .task(id: choice?.fileID) {
            thumbnail = nil
            failed = false
            guard let choice else { failed = true; return }
            if let local = choice.localURL, let image = Self.image(at: local) {
                thumbnail = image
                return
            }
            do {
                guard let api, let account = api.accountID else { throw DestinationAPIError.signIn }
                let backend = HikingOSSBackend(baseURL: api.baseURL, accountID: account, tokens: api.tokens)
                let links = try await backend.revisionFileLinks(activityID: choice.activityID, revision: choice.revision,
                                                               fileIDs: [choice.fileID])
                guard let link = links.first, links.count == 1, link.fileID == choice.fileID,
                      link.size == choice.size, link.sha256 == choice.sha256,
                      (1...(15 * 1024 * 1024)).contains(link.size)
                else { throw HikingOSSFileError.badResponse }
                let request = try HikingOSSFiles.signedRequest(link.url, method: "GET")
                let (file, response) = try await URLSession.shared.download(for: request)
                defer { try? FileManager.default.removeItem(at: file) }
                try Task.checkCancellation()
                try HikingOSSFiles.check(response)
                try HikingOSSFiles.verify(file, size: link.size, sha256: link.sha256)
                guard let decoded = Self.image(at: file) else { throw HikingOSSFileError.unsupportedPhoto }
                thumbnail = decoded
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private static func image(at url: URL) -> UIImage? {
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
                                        Text([match.startHit ? "起点":nil,match.insideM>=500 ? "途经":nil,match.endHit ? "终点":nil].compactMap{$0}.joined(separator:" · ")).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if selectedID==match.id {Image(systemName:"checkmark")}
                                }
                            }
                        }
                    }header:{Text("按保留路段推荐")} footer:{Text("只需选择一个主要地点，其他地点由公开轨迹自动关联。")}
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
                    ProgressView("正在搜索…")
                } else if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button("重新搜索") { Task { await search() } }
                } else if results.isEmpty {
                    Text("没有找到已公开的目的地。").foregroundStyle(.secondary)
                }
                if let cursor {
                    Button("加载更多") { Task { await search(cursor) } }.disabled(loading)
                }
            }
            .navigationTitle("所属地点")
            .task {
                if !segments.isEmpty {
                    croppedMatches=try? await api.candidates(segments:HikingGeometry.preview(segments).lines).items
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "搜索地点或别名")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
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
