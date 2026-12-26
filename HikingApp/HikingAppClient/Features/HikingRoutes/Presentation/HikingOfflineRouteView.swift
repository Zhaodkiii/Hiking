import CoreLocation
import SwiftUI

struct HikingOfflineRouteView: View {
    let api: DestinationAPI
    let package: HikingDownloadedRoute
    var selectRoute: ((HikingPublishedRoute) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var offline = HikingOfflineRouteStore.shared
    @StateObject private var network = NetworkPathMonitor()
    @State private var content: HikingOfflineRouteContent?
    @State private var update: HikingPublishedRoute?
    @State private var error: String?
    @State private var showsRemove = false
    @State private var checkedAt: Date?
    @State private var removalError: String?

    var body: some View {
        List {
            Section {
                HikingPublicRouteRow(route: content?.route ?? package.route)
                if content != nil {
                    Label("本机可用 · 第 \(package.route.versionNo) 版", systemImage: "checkmark.circle")
                } else if error != nil {
                    Label("本机文件未通过检查", systemImage: "exclamationmark.triangle")
                }
                if let update {
                    NavigationLink {
                        HikingPublishedRouteView(api: api, initial: update, selectRoute: selectRoute)
                    } label: {
                        Label("查看新版 · 第 \(update.versionNo) 版", systemImage: "arrow.down.circle")
                    }
                    if let content {
                        NavigationLink {
                            HikingRouteVersionComparisonView(api: api, route: update, other: content.route)
                        } label: {
                            Label("比较本机版本与新版", systemImage: "arrow.left.arrow.right")
                        }
                    }
                }
                if let content, let other = offline.packages(server: api.baseURL)
                    .filter({ $0.id.routeID == package.id.routeID && $0.id != package.id })
                    .min(by: { abs($0.id.versionNo - package.id.versionNo) < abs($1.id.versionNo - package.id.versionNo) }) {
                    NavigationLink {
                        HikingRouteVersionComparisonView(api: api, route: content.route, downloaded: other)
                    } label: {
                        Label("与本机第 \(other.id.versionNo) 版对比", systemImage: "arrow.left.arrow.right")
                    }
                }
            }
            if let content {
                Section("出发前检查") {
                    LabeledContent("参考轨迹", value: "本机可用")
                    LabeledContent("线路点位", value: "\(content.waypoints.count) 个")
                    LabeledContent("必需缩略图", value: "\(content.photos.count) / \(content.photos.count)")
                    if !content.photos.isEmpty {
                        Text("离线包不含高清图片，查看大图可能需要联网。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let checkedAt {
                        LabeledContent("最近检查", value: checkedAt.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                HikingOfflineBaseMap(package: package, content: content)
                Section("轨迹") {
                    HikingRouteTrackDiagram(lines: content.route.geometry?.lines ?? [],
                                            sites: content.waypoints.compactMap(\.location))
                        .frame(minHeight: 200, idealHeight: 240)
                        .accessibilityLabel("本机线路轨迹示意，共 \(content.route.geometry?.lines.count ?? 0) 段，包含起点、终点和 \(content.waypoints.count) 个线路点位")
                    HStack(spacing: 18) {
                        Label("起点", systemImage: "circle")
                        Label("终点", systemImage: "circle.fill")
                        if !content.waypoints.isEmpty { Label("点位", systemImage: "diamond.fill") }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                if !content.waypoints.isEmpty {
                    Section("线路点位") {
                        ForEach(content.waypoints) { point in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(point.name).font(.headline)
                                if let mileage = point.mileage { Text(mileage).font(.subheadline).foregroundStyle(.secondary) }
                                if let description = point.description, !description.isEmpty {
                                    Text(description).foregroundStyle(.secondary)
                                }
                                if !point.photos.isEmpty { thumbnails(point.photos, title: point.name) }
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
                if !content.photos.isEmpty {
                    Section("线路照片") { thumbnails(content.photos, title: package.route.title) }
                }
            } else if let error {
                Section {
                    Text(error).foregroundStyle(.secondary)
                    Button("再次检查本机文件") { Task { await load() } }
                    HikingRouteSaveActions(route: package.route, api: api, selectRoute: selectRoute, repair: true)
                }
            } else {
                ProgressView("正在校验本机线路")
            }
            Section {
                if offline.isInUse(package.id) {
                    Text("当前正在跟线，结束或切换线路后才能移除。")
                } else {
                    Button("移除此设备的下载", role: .destructive) { showsRemove = true }
                        .disabled(offline.progress(for: package.route, server: api.baseURL) != nil)
                }
                if let removalError { Text(removalError).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let content, let selectRoute, content.route.demo != true {
                Button {
                    selectRoute(content.route)
                } label: {
                    Label("以此离线线路为参考记录", systemImage: "figure.hiking")
                        .frame(maxWidth: 455, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier("hikingRoute.offlineReference")
                .padding(.vertical, 8)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity)
                .background(.bar)
            }
        }
        .navigationTitle("离线线路")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: package.downloadedAt) { await load() }
        .task { network.start() }
        .onReceive(NotificationCenter.default.publisher(for: .hikingRouteAccessRevoked)) { note in
            if let id = note.object as? UUID, id == package.id.routeID || id == package.id.versionID {
                content = nil
                dismiss()
            }
        }
        .onChange(of: offline.progress(for: package.route, server: api.baseURL) != nil) { wasActive, active in
            if wasActive && !active && offline.issues[package.id] == nil { Task { await load() } }
        }
        .task(id: network.isSatisfied) {
            guard network.isSatisfied else { return }
            if let latest = try? await api.routeMetadata(routeID: package.route.id),
               latest.versionNo > package.route.versionNo {
                update = try? await api.routeGeometry(latest)
            }
        }
        .confirmationDialog("移除第 \(package.route.versionNo) 版的下载？", isPresented: $showsRemove, titleVisibility: .visible) {
            Button("移除下载", role: .destructive) {
                do {
                    try offline.remove(package)
                    dismiss()
                } catch {
                    removalError = error.localizedDescription
                }
            }
        } message: {
            Text("离线轨迹、线路点位及缩略图将从本机移除。不会删除个人活动和原始照片。")
        }
    }

    private func thumbnails(_ photos: [HikingOfflineWaypoints.Waypoint.Photo], title: String) -> some View {
        HikingRoutePhotoStrip(api: api, route: package.route, photos: photos, title: title, package: package)
    }

    private func load() async {
        do {
            content = try await offline.open(package)
            checkedAt = Date()
            error = nil
        } catch {
            if !Task.isCancelled {
                self.error = error.localizedDescription
                content = nil
            }
        }
    }
}

struct HikingRouteTrackDiagram: View {
    let lines: [[CLLocationCoordinate2D]]
    var sites: [CLLocationCoordinate2D] = []
    var comparisonLines: [[CLLocationCoordinate2D]] = []
    var showsPrimary = true
    var showsComparison = true

    var body: some View {
        Canvas { context, size in
            guard let origin = lines.first?.first, size.width > 32, size.height > 32 else { return }
            let latitudeScale = max(0.01, cos(origin.latitude * .pi / 180))
            func project(_ point: CLLocationCoordinate2D) -> CGPoint {
                var lon = point.longitude - origin.longitude
                if lon > 180 { lon -= 360 }
                if lon < -180 { lon += 360 }
                return CGPoint(x: lon * latitudeScale, y: origin.latitude - point.latitude)
            }
            let tracks = lines.map { $0.map(project) }
            let comparisonTracks = comparisonLines.map { $0.map(project) }
            let projectedSites = sites.map(project)
            let points = tracks.flatMap { $0 } + comparisonTracks.flatMap { $0 } + projectedSites
            guard let xmin = points.map(\.x).min(), let xmax = points.map(\.x).max(),
                  let ymin = points.map(\.y).min(), let ymax = points.map(\.y).max() else { return }
            let scale = min((size.width - 32) / max(0.00001, xmax - xmin), (size.height - 32) / max(0.00001, ymax - ymin))
            func position(_ point: CGPoint) -> CGPoint {
                CGPoint(x: size.width / 2 + (point.x - (xmin + xmax) / 2) * scale,
                        y: size.height / 2 + (point.y - (ymin + ymax) / 2) * scale)
            }
            for line in tracks where showsPrimary {
                context.stroke(Path { path in path.addLines(line.map(position)) }, with: .color(.accentColor),
                               style: StrokeStyle(lineWidth: comparisonTracks.isEmpty ? 3 : 5, lineCap: .round, lineJoin: .round))
            }
            for line in comparisonTracks where showsComparison {
                context.stroke(Path { path in path.addLines(line.map(position)) }, with: .color(.orange),
                               style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round, dash: [7, 6]))
            }
            for site in projectedSites {
                let center = position(site)
                let marker = Path { p in
                    p.move(to: CGPoint(x: center.x, y: center.y - 5))
                    p.addLine(to: CGPoint(x: center.x + 5, y: center.y))
                    p.addLine(to: CGPoint(x: center.x, y: center.y + 5))
                    p.addLine(to: CGPoint(x: center.x - 5, y: center.y))
                    p.closeSubpath()
                }
                context.fill(marker, with: .color(.orange))
            }
            let endpointTracks = showsPrimary ? tracks : comparisonTracks
            if let start = endpointTracks.first?.first {
                let p = position(start)
                context.stroke(Path(ellipseIn: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)),
                               with: .color(.primary), lineWidth: 2)
            }
            if let end = endpointTracks.last?.last {
                let p = position(end)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(.primary))
            }
        }
        .background(.quaternary, in: .rect(cornerRadius: 12))
    }
}
