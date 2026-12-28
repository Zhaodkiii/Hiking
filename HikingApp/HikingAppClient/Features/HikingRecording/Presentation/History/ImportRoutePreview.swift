import SwiftUI
import MapKit
import Charts

struct ImportSketch: View {
    let lines: [[CLLocationCoordinate2D]]
    var color: Color = .white
    var body: some View {
        Canvas { context, size in
            let parts = lines.map { $0.map(MKMapPoint.init) }
            let all = parts.flatMap { $0 }
            guard let left = all.map(\.x).min(), let right = all.map(\.x).max(),
                  let top = all.map(\.y).min(), let bottom = all.map(\.y).max() else { return }
            let scale = min(size.width / max(1, right-left), size.height / max(1, bottom-top))
            for part in parts {
                var path = Path()
                path.addLines(part.map {
                    CGPoint(x: size.width / 2 + ($0.x - (left + right) / 2) * scale,
                            y: size.height / 2 + ($0.y - (top + bottom) / 2) * scale)
                })
                context.stroke(path, with: .color(color), style: .init(lineWidth: 2.8, lineCap: .round, lineJoin: .round))
            }
        }.accessibilityHidden(true)
    }
}

struct ImportLibraryRow: View {
    let entry: HikingGPXFiles.Entry
    var visibility: HikingLibraryIndex.Visibility?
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
                    Text(s.samples.isEmpty ? L10n.ui("仅含航点") : "\(s.km) · \(s.climb)").font(.subheadline).foregroundStyle(.secondary)
                }
                if (entry.summary?.gapCount ?? 0) > 0 {
                    Label(L10n.ui("轨迹不完整"), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary)
                }
                Label(visibility?.label ?? "\(L10n.ui(entry.summary?.origin ?? "GPX")) · \(entry.date.formatted(date: .numeric, time: .omitted))",
                      systemImage: visibility == .published ? "globe" : "lock").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 4)
    }
}

struct ImportRoutePreview: View {
    let source: HikingGPXFiles.Source
    let rename: (String) -> Void
    let save: () -> Void
    let follow: () -> Void
    @State private var editing = false
    @State private var draft = ""
    @Environment(\.dismiss) private var dismiss
    @State private var expanded = false
    @State private var showMarkers = true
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
                        .navigationTitle(L10n.ui("航点")).navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button(L10n.ui("完成")) { selected = [] } }
                }.presentationDetents([.medium, .large])
            }
    }
    var body: some View {
        ScrollView {
            map.frame(height: 310).overlay(alignment: .topTrailing) {
                Button(L10n.ui("全屏地图"), systemImage: "arrow.up.left.and.arrow.down.right") { expanded = true }
                    .labelStyle(.iconOnly).buttonStyle(.glass).padding()
            }
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(source.entry.name).font(.title2.bold())
                    Spacer()
                    Button(L10n.ui("修改名称"), systemImage: "pencil") {
                        draft = source.entry.name
                        editing = true
                    }.labelStyle(.iconOnly).buttonStyle(.glass)
                }
                if let s = source.entry.summary {
                    Text(L10n.ui("{1} · {2} 个点", "\(s.origin)", "\(s.count)")).foregroundStyle(.secondary)
                    HStack {
                        VStack(alignment: .leading) { Text(L10n.ui("距离")).font(.caption); Text(s.km).font(.title2.bold()) }
                        Spacer()
                        VStack(alignment: .leading) { Text(L10n.ui("累计爬升")).font(.caption); Text(s.climb).font(.title2.bold()) }
                        Spacer()
                    }
                    HikingTrackQualityNotice(gaps: s.gapCount ?? 0, health: source.entry.workoutID != nil)
                    if s.ascent != nil {
                        Text(L10n.ui("海拔变化（米）")).font(.headline)
                        Chart {
                            ForEach(s.samples.indices, id: \.self) { segment in
                                ForEach(s.samples[segment].indices, id: \.self) { index in
                                    let p = s.samples[segment][index]
                                    if let altitude = p.altitude {
                                        LineMark(x: .value(L10n.ui("公里"), p.meters / 1000), y: .value(L10n.ui("海拔"), altitude),
                                                 series: .value(L10n.ui("分段"), segment)).foregroundStyle(.green)
                                    }
                                }
                            }
                        }
                        .chartXScale(domain: 0...max(0.001, s.distance/1000))
                        .chartYScale(domain: .automatic(includesZero: false))
                        .frame(height: 130).chartXAxisLabel("km")
                    }
                    if !source.document.markers.isEmpty && !s.samples.isEmpty {
                        Toggle(L10n.ui("显示 {1} 个航点", "\(source.document.markers.count)"), isOn: $showMarkers)
                    }
                    if source.document.warnings > 0 {
                        Text(L10n.ui("已忽略 {1} 个异常值", "\(source.document.warnings)")).foregroundStyle(.secondary)
                    }
                }
            }.padding().frame(maxWidth: .infinity, alignment: .leading)
        }
        .alert(L10n.ui("修改线路名称"), isPresented: $editing) {
            TextField(L10n.ui("线路名称"), text: $draft)
            Button(L10n.ui("完成")) { rename(draft) }
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button(L10n.ui("取消"), role: .cancel) {}
        }
        .navigationTitle(L10n.ui("路线预览")).navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $expanded) {
            ZStack(alignment: .topTrailing) {
                map.ignoresSafeArea()
                Button(L10n.ui("关闭"), systemImage: "xmark") { expanded = false }.labelStyle(.iconOnly).buttonStyle(.glass).padding()
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack {
                Label(L10n.ui("仅自己可见"), systemImage: "lock").font(.footnote).foregroundStyle(.secondary)
                Button(action: save) { Text(L10n.ui("保存到路线")).frame(maxWidth: .infinity) }
                    .buttonStyle(.glassProminent).controlSize(.large)
                if !lines.isEmpty {
                    Button(L10n.ui("直接跟走"), systemImage: "location.north", action: follow).frame(minHeight: 44)
                }
            }.padding().background(.bar)
        }
    }
}


struct HikingTrackQualityNotice: View {
    let gaps: Int
    let health: Bool

    var body: some View {
        if gaps > 0 {
            Label {
                Text(health
                     ? L10n.ui("有 {1} 处定位中断。地图仅展示有定位的路段，运动统计优先使用苹果健康数据。", "\(gaps)")
                     : L10n.ui("有 {1} 处定位中断，地图已断开显示，缺失路段无法还原。", "\(gaps)"))
            } icon: {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
