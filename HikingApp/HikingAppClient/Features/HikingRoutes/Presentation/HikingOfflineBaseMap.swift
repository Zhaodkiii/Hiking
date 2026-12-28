import MapKit
import SwiftUI
import UniformTypeIdentifiers

struct HikingOfflineBaseMap: View {
    let package: HikingDownloadedRoute
    let content: HikingOfflineRouteContent
    @State private var tiles: HikingRasterTiles?
    @State private var coverage: HikingRasterTiles.Coverage?
    @State private var importer = false
    @State private var removing = false
    @State private var busy = false
    @State private var failure: String?
    @State private var importTask: Task<Void, Never>?

    private var file: URL { package.directory.appendingPathComponent("basemap.mbtiles") }

    var body: some View {
        Section(L10n.ui("离线底图")) {
            if let tiles {
                RasterRouteMap(tiles: tiles, lines: content.route.geometry?.lines ?? [],
                               sites: content.waypoints.compactMap(\.location))
                    .id(tiles.version)
                    .frame(height: 270)
                Text(L10n.ui("{1} · {2} · 缩放级别 {3}–{4}", "\(ByteCountFormatter.string(fromByteCount: tiles.size, countStyle: .file))", "\(tiles.scheme.rawValue.uppercased())", "\(tiles.minZoom)", "\(tiles.maxZoom)"))
                LabeledContent(L10n.ui("离线覆盖"), value: coverage.map { L10n.ui($0.rawValue) } ?? L10n.ui("正在检查线路…"))
                    .task(id: tiles.version) {
                        coverage = nil
                        let result = await tiles.coverage(of: content.route.geometry?.lines ?? [])
                        if !Task.isCancelled { coverage = result }
                    }
                Text(L10n.ui("范围外或缺少瓦片时仅显示轨迹和点位。"))
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                if !busy && failure == nil { Label(L10n.ui("未导入离线底图"), systemImage: "map") }
                Text(L10n.ui("导入本机 WGS84 栅格 MBTiles（TMS 或标注为 XYZ，PNG 或 JPEG），即可配合这条参考线路离线使用。"))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if HikingOfflineRouteStore.shared.isInUse(package.id) {
                Text(L10n.ui("当前正在跟线，切换或结束后可管理底图。")).font(.footnote)
            } else if busy {
                ProgressView(L10n.ui("正在校验离线底图…"))
            } else {
                Button(tiles == nil ? L10n.ui("导入离线底图") : L10n.ui("替换离线底图")) { importer = true }
                if tiles != nil || FileManager.default.fileExists(atPath: file.path) {
                    Button(L10n.ui("移除底图"), role: .destructive) { removing = true }
                }
            }
            if let failure { Text(failure).font(.footnote).foregroundStyle(.secondary) }
        }
        .task(id: file) {
            let url = file
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            busy = true
            defer { busy = false }
            do {
                let loaded = try await Task.detached { try HikingRasterTiles.inspect(url) }.value
                if !Task.isCancelled { tiles = loaded }
            } catch { failure = error.localizedDescription }
        }
        .fileImporter(isPresented: $importer, allowedContentTypes: [UTType(filenameExtension: "mbtiles") ?? .data]) { result in
            busy = true
            failure = nil
            importTask = Task {
                defer { busy = false }
                do {
                    let source = try result.get()
                    tiles = try await HikingRasterTiles.install(from: source, destination: file)
                } catch { if !Task.isCancelled { failure = error.localizedDescription } }
            }
        }
        .onDisappear { importTask?.cancel() }
        .confirmationDialog(L10n.ui("移除底图并保留线路与点位？"), isPresented: $removing) {
            Button(L10n.ui("移除底图"), role: .destructive) {
                do {
                    guard !HikingOfflineRouteStore.shared.isInUse(package.id) else { throw HikingOfflineRouteError.inUse }
                    try FileManager.default.removeItem(at: file)
                    tiles = nil
                    failure = nil
                } catch { failure = error.localizedDescription }
            }
        }
    }
}

private struct RasterRouteMap: UIViewRepresentable {
    let tiles: HikingRasterTiles
    let lines: [[CLLocationCoordinate2D]]
    let sites: [CLLocationCoordinate2D]

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsScale = true
        if let overlay = try? HikingRasterOverlay(tiles: tiles) {
            map.addOverlay(overlay, level: .aboveRoads)
        }
        var rect = MKMapRect.null
        for line in lines where line.count > 1 {
            let path = MKPolyline(coordinates: line, count: line.count)
            map.addOverlay(path, level: .aboveLabels)
            rect = rect.union(path.boundingMapRect)
        }
        for site in sites { map.addAnnotation(MKPointAnnotation(coordinate: site)) }
        if !rect.isNull {
            map.setVisibleMapRect(rect.insetBy(dx: -200, dy: -200),
                                  edgePadding: .init(top: 30, left: 24, bottom: 30, right: 24), animated: false)
        }
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {}

    final class Coordinator: NSObject, MKMapViewDelegate {
        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let tile = overlay as? MKTileOverlay { return MKTileOverlayRenderer(tileOverlay: tile) }
            guard let line = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let renderer = MKPolylineRenderer(polyline: line)
            renderer.strokeColor = .systemGreen
            renderer.lineWidth = 4
            return renderer
        }
    }
}
