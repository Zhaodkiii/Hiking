import SwiftUI
import MapKit
import Charts

struct ImportTile: View {
    let entry: HikingGPXFiles.Entry
    let open: () -> Void
    let remove: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 12) {
                Text(entry.summary?.origin ?? "GPX").font(.caption.bold())
                Text(entry.name).font(.title2.bold()).lineLimit(2).minimumScaleFactor(0.7)
                if let summary = entry.summary {
                    if summary.samples.isEmpty {
                        Label("仅含航点", systemImage: "mappin").frame(maxWidth: .infinity, minHeight: 144)
                    } else {
                        ImportSketch(lines: summary.lines).padding(10).frame(height: 164)
                    }
                    Label(summary.km, systemImage: "point.topleft.down.curvedto.point.bottomright.up.fill")
                    Label(summary.climb, systemImage: summary.ascent == nil ? "exclamationmark.circle" : "mountain.2")
                }
            }
            .font(.headline).foregroundStyle(.white).padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LinearGradient(colors: [.init(red: 0.03, green: 0.39, blue: 0.83),
                .init(red: 0.01, green: 0.57, blue: 0.64), .init(red: 0.02, green: 0.57, blue: 0.31)],
                startPoint: .top, endPoint: .bottomTrailing), in: .rect(cornerRadius: 25))
        }
        .buttonStyle(.plain)
        .accessibilityHint("查看地图和海拔")
        .overlay(alignment: .topTrailing) {
            Button("移除", systemImage: "xmark.circle.fill", action: remove).labelStyle(.iconOnly)
                .foregroundStyle(.white).font(.title2).frame(width: 48, height: 48).padding(4)
        }
        .contextMenu { Button("移除", systemImage: "trash", role: .destructive, action: remove) }
    }
}

private struct ImportSketch: View {
    let lines: [[CLLocationCoordinate2D]]
    var color: Color = .white
    var body: some View {
        Canvas { context, size in
            let parts = lines.map { $0.map(MKMapPoint.init) }
            let all = parts.flatMap { $0 }
            guard let left = all.map(\.x).min(), let right = all.map(\.x).max(),
                  let top = all.map(\.y).min(), let bottom = all.map(\.y).max() else { return }
            let scale = min(size.width / max(1, right-left), size.height / max(1, bottom-top))
            var path = Path()
            for part in parts {
                path.addLines(part.map {
                    CGPoint(x: size.width / 2 + ($0.x - (left + right) / 2) * scale,
                            y: size.height / 2 + ($0.y - (top + bottom) / 2) * scale)
                })
            }
            context.stroke(path, with: .color(color), style: .init(lineWidth: 2.8, lineCap: .round, lineJoin: .round))
        }.accessibilityHidden(true)
    }
}

struct ImportLibraryRow: View {
    let entry: HikingGPXFiles.Entry
    var body: some View {
        HStack(spacing: 12) {
            if let s = entry.summary, !s.samples.isEmpty {
                ImportSketch(lines: s.lines, color: Color(red: 0.03, green: 0.45, blue: 0.29))
                    .padding(9).frame(width: 82, height: 74)
                    .background(LinearGradient(colors: [.mint.opacity(0.16), .green.opacity(0.21)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: .rect(cornerRadius: 14))
            } else {
                Image(systemName: "map").font(.title2).frame(width: 64, height: 60)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(entry.name).font(.headline).lineLimit(2)
                if let s = entry.summary {
                    Text(s.samples.isEmpty ? "仅含航点" : "\(s.km) · \(s.climb)").font(.subheadline).foregroundStyle(.secondary)
                }
                Label("\(entry.summary?.origin ?? "GPX") · \(entry.date.formatted(date: .numeric, time: .omitted))",
                      systemImage: "lock").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 4)
    }
}

struct ImportRoutePreview: View {
    let source: HikingGPXFiles.Source
    @Environment(\.dismiss) private var dismiss
    @State private var expanded = false
    @State private var showMarkers = false
    @State private var selected: [HikingWaypoint] = []

    private var lines: [[CLLocationCoordinate2D]] {
        let doc = source.document
        return (doc.tracks.isEmpty ? doc.routes : doc.tracks).filter { $0.points.count > 1 }.map { $0.points.map(\.coordinate) }
    }
    private var map: some View {
        HikingSavedRouteMap(segments: lines, waypoints: showMarkers || lines.isEmpty
            ? source.document.markers.enumerated().map { $0.element.waypoint(index: $0.offset) } : [],
            interactive: true, onSelect: { selected = [$0] }, onCluster: { selected = $0 })
            .sheet(isPresented: Binding(get: { !selected.isEmpty }, set: { if !$0 { selected = [] } })) {
                NavigationStack {
                    List(selected) { HikingGPXMarkerDetail(point: $0) }
                        .navigationTitle("航点").navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("完成") { selected = [] } }
                }.presentationDetents([.medium, .large])
            }
    }
    var body: some View {
        ScrollView {
            map.frame(height: 310).overlay(alignment: .topTrailing) {
                Button("全屏地图", systemImage: "arrow.up.left.and.arrow.down.right") { expanded = true }
                    .labelStyle(.iconOnly).buttonStyle(.glass).padding()
            }
            VStack(alignment: .leading, spacing: 14) {
                Text(source.entry.name).font(.title.bold())
                if let s = source.entry.summary {
                    Text("\(s.origin) · \(s.count) 个点").foregroundStyle(.secondary)
                    HStack {
                        VStack(alignment: .leading) { Text("距离").font(.caption); Text(s.km).font(.title2.bold()) }
                        Spacer()
                        VStack(alignment: .leading) { Text("累计爬升").font(.caption); Text(s.climb).font(.title2.bold()) }
                        Spacer()
                    }
                    if s.ascent != nil {
                        Text("海拔变化（米）").font(.headline)
                        Chart {
                            ForEach(s.samples.indices, id: \.self) { segment in
                                ForEach(s.samples[segment].indices, id: \.self) { index in
                                    let p = s.samples[segment][index]
                                    if let altitude = p.altitude {
                                        LineMark(x: .value("公里", p.meters / 1000), y: .value("海拔", altitude),
                                                 series: .value("分段", segment)).foregroundStyle(.green)
                                    }
                                }
                            }
                        }
                        .chartXScale(domain: 0...max(0.001, s.distance/1000))
                        .chartYScale(domain: .automatic(includesZero: false))
                        .frame(height: 130).chartXAxisLabel("km")
                    }
                    if !source.document.markers.isEmpty && !s.samples.isEmpty {
                        Toggle("显示 \(source.document.markers.count) 个航点", isOn: $showMarkers)
                    }
                    if source.document.warnings > 0 {
                        Text("已忽略 \(source.document.warnings) 个异常值").foregroundStyle(.secondary)
                    }
                }
            }.padding().frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("线路预览").navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $expanded) {
            ZStack(alignment: .topTrailing) {
                map.ignoresSafeArea()
                Button("关闭", systemImage: "xmark") { expanded = false }.labelStyle(.iconOnly).buttonStyle(.glass).padding()
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button { dismiss() } label: { Text("返回核对").frame(maxWidth: .infinity) }
                .buttonStyle(.glassProminent).controlSize(.large).padding()
                .background(.bar)
        }
    }
}
