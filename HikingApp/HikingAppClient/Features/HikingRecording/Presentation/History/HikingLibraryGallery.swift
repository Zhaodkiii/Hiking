import MapKit
import SwiftUI

nonisolated struct HikingLibraryQuery {
    enum Source: String, CaseIterable { case all = "全部", activities = "徒步生成", starred = "已标星", files = "文件", health = "Apple 健康" }
    enum Order: String, CaseIterable { case recent = "最近更新", name = "线路名称", longest = "距离最长", shortest = "距离最短", ascent = "爬升最高" }
    var source = Source.all
    var order = Order.recent

    func results(_ items: [HikingGPXFiles.Entry], search: String) -> [HikingGPXFiles.Entry] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { item in
            let health = item.workoutID != nil || item.summary?.origin == "健康"
            guard term.isEmpty || item.name.localizedCaseInsensitiveContains(term) else { return false }
            switch source {
            case .all: return true
            case .starred: return item.starred == true
            case .activities: return item.sourceActivityID != nil
            case .health: return health
            case .files: return !health && item.sourceActivityID == nil
            }
        }.sorted { a, b in
            if order == .name { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            func score(_ item: HikingGPXFiles.Entry) -> Double {
                switch order {
                case .recent, .name: item.date.timeIntervalSince1970
                case .longest: item.summary?.distance ?? -.infinity
                case .shortest: item.summary.map { -$0.distance } ?? -.infinity
                case .ascent: item.summary?.ascent ?? -.infinity
                }
            }
            return score(a) > score(b)
        }
    }
}

struct HikingLibraryGallery: View {
    typealias Entry = HikingGPXFiles.Entry
    let index: HikingLibraryIndex
    private var items: [Entry] { index.routes }
    @Binding var search: String
    @Binding var query: HikingLibraryQuery
    let message: String?
    let loading: Bool
    let cancel: () -> Void
    let makePrivate: (HikingOwnedRoute) -> Void
    let edit: (HikingOwnedRoute) -> Void
    let open: (Entry) -> Void
    let use: (Entry) -> Void
    let star: (Entry) -> Void
    let rename: (Entry) -> Void
    let remove: (Entry) -> Void
    let files: HikingGPXFiles
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showSort = false
    @Binding var showMap: Bool
    @AppStorage("hiking.library.compact") private var compact = false

    var body: some View {
        let visible = query.results(items, search: search)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let message {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
                if !items.isEmpty {
                    HStack {
                        Button { showSort = true } label: {
                            HStack(spacing: 6) {
                                Text(L10n.ui(query.order.rawValue)).font(.subheadline.weight(.semibold))
                                Image(systemName: "chevron.down").font(.caption.bold())
                            }.frame(minHeight: 44)
                        }.foregroundStyle(.primary)
                        Spacer()
                        Text(L10n.ui("{1} 条线路", "\(visible.count)")).font(.subheadline).foregroundStyle(.secondary)
                        Button(compact ? L10n.ui("切换到大图") : L10n.ui("切换到列表"), systemImage: compact ? "rectangle.grid.1x2" : "list.bullet") {
                            compact.toggle()
                        }.labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                    }
                }
                if visible.isEmpty {
                    ContentUnavailableView {
                        Label(items.isEmpty ? L10n.ui("暂无线路") : L10n.ui("没有匹配的线路"), systemImage: items.isEmpty ? "map" : "magnifyingglass")
                    } description: {
                        Text(items.isEmpty ? L10n.ui("轻点右上角 + 导入路线，或从活动中生成。") : L10n.ui("试试其他名称。"))
                    } actions: {
                        if !items.isEmpty {
                            Button(L10n.ui("清除筛选")) { search = ""; query.source = .all }
                        }
                    }.padding(.top, 40)
                } else {
                    LazyVGrid(columns: [GridItem(.flexible())],
                              alignment: .leading, spacing: 24) {
                        ForEach(visible) { item in
                            card(item, list: compact && !typeSize.isAccessibilitySize)
                        }
                    }
                }
            }.padding(.horizontal, 18).padding(.top, 8)
        }
        .sheet(isPresented: $showSort) {
            NavigationStack {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(HikingLibraryQuery.Order.allCases, id: \.self) { order in
                            Button {
                                query.order = order
                                showSort = false
                            } label: {
                                HStack {
                                    Text(L10n.ui(order.rawValue))
                                    Spacer()
                                    if query.order == order { Image(systemName: "checkmark") }
                                }.padding().contentShape(Rectangle())
                                    .overlay(RoundedRectangle(cornerRadius: 17)
                                        .strokeBorder(query.order == order ? Color.primary : Color.secondary.opacity(0.3),
                                                      lineWidth: query.order == order ? 2 : 1))
                            }.buttonStyle(.plain)
                        }
                    }.padding()
                }.navigationTitle(L10n.ui("排序")).navigationBarTitleDisplayMode(.inline)
            }.presentationDetents([.height(440), .large]).presentationDragIndicator(.visible)
        }
        .background(Color(uiColor: .systemBackground))
        .tint(.hikingPine)
        .safeAreaInset(edge: .bottom) {
            if !loading && visible.contains(where: { $0.summary?.samples.isEmpty == false }) {
                Button(L10n.ui("地图"), systemImage: "map.fill") { showMap = true }
                    .font(.headline).buttonStyle(.glassProminent).controlSize(.large)
                    .tint(Color(red: 0.03, green: 0.4, blue: 0.28)).padding(.bottom, 8)
            }
            if loading {
                HStack { ProgressView(L10n.ui("解析轨迹…")); Spacer(); Button(L10n.ui("取消"), action: cancel) }.padding().background(.bar)
            }
        }
    }

    private func card(_ item: Entry, list: Bool) -> some View {
        let local = index.localIDs.contains(item.id)
        let route = index.owned[item.id]
        let visible = route?.status == "published"
        let layout = list ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
        return Button { open(item) } label: {
            layout {
                LibraryTrackImage(item: item)
                    .aspectRatio(list ? 1 : 1.5, contentMode: .fit)
                    .frame(width: list ? 98 : nil)
                    .clipShape(.rect(cornerRadius: 17))
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.name).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
                    if let summary = item.summary {
                        Text(summary.samples.isEmpty && local ? L10n.ui("仅含航点") : summary.km + (summary.ascent == nil ? "" : " · ↑ " + summary.climb))
                            .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                    }
                    if (item.summary?.gapCount ?? 0) > 0 {
                        Label(L10n.ui("轨迹不完整"), systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Label(index.visibility(item.id), systemImage: index.unverified.contains(item.id) ? "icloud.slash" : visible ? "globe" : "lock")
                        .font(.caption.weight(.medium)).foregroundStyle(visible ? Color.hikingPine : .secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 44)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if !list && local {
                Button { star(item) } label: {
                    Image(systemName: item.starred == true ? "heart.fill" : "heart")
                        .foregroundStyle(item.starred == true ? Color.red : Color.primary)
                        .frame(width: 36, height: 36).background(.regularMaterial, in: Circle())
                        .frame(width: 56, height: 56)
                }.accessibilityLabel(item.starred == true ? L10n.ui("取消标星") : L10n.ui("标星"))
            }
        }
        .overlay(alignment: list ? .trailing : .bottomTrailing) {
            Menu {
                if let route {
                    if visible {
                        Button(L10n.ui("设为私密"), systemImage: "lock") { makePrivate(route) }
                    }
                    Button(visible ? L10n.ui("编辑公开版本") : L10n.ui("重新公开"), systemImage: "globe") { edit(route) }
                        .disabled(route.operatorLocked)
                } else if !index.unverified.contains(item.id) {
                    Button(L10n.ui("查看并公开"), systemImage: "globe") { open(item) }
                }
                if local {
                    Button(item.starred == true ? L10n.ui("取消标星") : L10n.ui("标星"), systemImage: "heart") { star(item) }
                    Button(L10n.ui("沿此路线走"), systemImage: "location.north") { use(item) }
                    Button(L10n.ui("重命名"), systemImage: "pencil") { rename(item) }
                    ShareLink(item: files.original(item)) { Label(L10n.ui("分享 GPX 原件"), systemImage: "square.and.arrow.up") }
                    Divider()
                    Button(L10n.ui("删除本机原件"), systemImage: "trash", role: .destructive) { remove(item) }
                }
            } label: {
                Image(systemName: "ellipsis").font(.body.bold()).foregroundStyle(.primary)
                    .frame(width: 31, height: 31).background(.regularMaterial, in: Circle()).frame(width: 46, height: 46)
            }.accessibilityLabel(item.name + L10n.ui("的更多操作"))
        }
    }
}

struct LibraryTrackImage: View {
    let item: HikingGPXFiles.Entry
    @Environment(\.colorScheme) private var scheme
    @State private var image: UIImage?
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    var body: some View {
        Color.hikingPine.opacity(0.11).overlay {
            GeometryReader { proxy in
                let size = proxy.size
                let key = "\(item.id)-\(item.digest)-\(item.summary?.gapCount ?? -1)-\(Int(size.width))-\(Int(size.height))-\(scheme)"
                Group {
                    if let image {
                        Image(uiImage: image).resizable()
                    } else if let summary = item.summary, !summary.samples.isEmpty {
                        ImportSketch(lines: summary.lines, color: .hikingPine).padding(20)
                    } else {
                        Image(systemName: "map").font(.title).foregroundStyle(Color.hikingPine)
                    }
                }.frame(width: size.width, height: size.height)
                .task(id: key) { await draw(size, key: key as NSString) }
            }
        }
    }

    private func draw(_ size: CGSize, key: NSString) async {
        image = Self.cache.object(forKey: key)
        guard image == nil, size.width > 60, size.height > 60, let summary = item.summary else { return }
        let segments = summary.lines.map { line in
            line.map { item.system == .wgs84 ? HikingCoordinates.mapPoint($0) : $0 }
        }
        var rect = MKMapRect.null
        for point in segments.joined() {
            rect = rect.union(MKMapRect(origin: MKMapPoint(point), size: .init(width: 1, height: 1)))
        }
        guard !rect.isNull else { return }
        let scale = max(3, rect.width / (size.width * 0.68), rect.height / (size.height * 0.62))
        let w = scale * size.width, h = scale * size.height
        let options = MKMapSnapshotter.Options()
        options.mapRect = MKMapRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
        options.size = size
        options.traitCollection = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        options.preferredConfiguration = config
        let snapshotter = MKMapSnapshotter(options: options)
        defer { snapshotter.cancel() }
        guard let snapshot = try? await snapshotter.start(), !Task.isCancelled else { return }
        let result = UIGraphicsImageRenderer(size: size).image { _ in
            snapshot.image.draw(in: CGRect(origin: .zero, size: size))
            let path = UIBezierPath()
            path.lineJoinStyle = .round
            path.lineCapStyle = .round
            for line in segments {
                guard let first = line.first else { continue }
                path.move(to: snapshot.point(for: first))
                for point in line.dropFirst() { path.addLine(to: snapshot.point(for: point)) }
            }
            UIColor.white.setStroke()
            path.lineWidth = 6
            path.stroke()
            UIColor(red: 0, green: 0.45, blue: 0.30, alpha: 1).setStroke()
            path.lineWidth = 3.5
            path.stroke()
            if let first = segments.first?.first {
                let point = snapshot.point(for: first)
                let dot = UIBezierPath(ovalIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10))
                UIColor.black.setFill()
                dot.fill()
                UIColor.white.setStroke()
                dot.lineWidth = 2
                dot.stroke()
            }
        }
        Self.cache.setObject(result, forKey: key, cost: (result.cgImage?.bytesPerRow ?? 0) * (result.cgImage?.height ?? 0))
        image = result
    }
}

struct HikingLibraryMap<Detail: View>: View {
    typealias Entry = HikingGPXFiles.Entry
    let items: [Entry]
    let index: HikingLibraryIndex
    let detail: (Entry) -> Detail
    @Environment(\.dismiss) private var dismiss
    @State private var position: MapCameraPosition = .automatic
    @State private var selected: UUID?
    @State private var satellite = false

    private func coordinates(_ entry: Entry) -> [[CLLocationCoordinate2D]] {
        let lines = entry.summary?.lines ?? []
        return entry.system == .wgs84 ? HikingCoordinates.project(lines) : lines
    }

    var body: some View {
        Map(position: $position) {
            ForEach(items) { item in
                let lines = coordinates(item)
                if selected == item.id || (selected == nil && items.count == 1) {
                    ForEach(lines.indices, id: \.self) { index in
                        MapPolyline(coordinates: lines[index]).stroke(.white, lineWidth: 7)
                        MapPolyline(coordinates: lines[index]).stroke(.green, lineWidth: 4)
                    }
                }
                if let first = lines.first?.first {
                    Annotation(item.name, coordinate: first) {
                        Button {
                            selected = item.id
                        } label: {
                            Text(item.summary?.km ?? "").font(.caption.bold())
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .foregroundStyle(selected == item.id ? Color.white : Color.black)
                                .background(selected == item.id ? Color(red: 0, green: 0.36, blue: 0.23) : Color.white, in: Capsule())
                                .shadow(radius: 2)
                        }
                    }.annotationTitles(.hidden)
                }
            }
        }
        .mapStyle(satellite ? .hybrid : .standard)
        .mapControls { MapCompass(); MapScaleView() }
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(L10n.ui("返回列表"), systemImage: "chevron.down") { dismiss() }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(L10n.ui("显示全部"), systemImage: "arrow.up.left.and.arrow.down.right") {
                    selected = nil
                    position = .automatic
                }
                Button(L10n.ui("切换底图"), systemImage: "square.2.layers.3d") { satellite.toggle() }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selected != nil || items.count == 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(items) { item in
                            NavigationLink { detail(item) } label: {
                                HStack {
                                    ImportLibraryRow(entry: item, visibility: index.visibilityState(item.id))
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                }.padding(12).background(.regularMaterial, in: .rect(cornerRadius: 20))
                            }.buttonStyle(.plain).containerRelativeFrame(.horizontal).id(item.id)
                        }
                    }.scrollTargetLayout()
                }.contentMargins(.horizontal, 18, for: .scrollContent)
                    .scrollTargetBehavior(.viewAligned).scrollPosition(id: $selected, anchor: .center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: selected) { _, id in
            guard let entry = items.first(where: { $0.id == id }) else { return }
            var rect = MKMapRect.null
            for coordinate in coordinates(entry).joined() {
                rect = rect.union(MKMapRect(origin: MKMapPoint(coordinate), size: .init(width: 1, height: 1)))
            }
            if !rect.isNull {
                withAnimation(.easeInOut(duration: 0.35)) {
                    position = .rect(rect.insetBy(dx: -max(rect.width * 0.22, 500), dy: -max(rect.height * 0.22, 500)))
                }
            }
        }
    }
}
