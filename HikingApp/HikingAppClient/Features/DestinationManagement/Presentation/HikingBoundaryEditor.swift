import MapKit
import SwiftUI

struct HikingBoundaryEditor: View {
    let original: HikingDestinationFields
    let onSave: (HikingDestinationFields) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var fields: HikingDestinationFields
    @State private var vertices: [CLLocationCoordinate2D]
    @State private var part = 0
    @State private var ring = 0
    @State private var mode = Mode.outline
    @State private var snapshot: [[CLLocationCoordinate2D]] = []
    @State private var redo: [[CLLocationCoordinate2D]] = []
    @State private var selected: Int?
    @State private var fit = UUID()
    @State private var cameraCenter: CLLocationCoordinate2D?
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool
    @State private var results: [MKMapItem] = []
    @State private var warning: String?
    @State private var issueEdges: [Int]
    @State private var showRadius = false
    @State private var radius = 2000.0
    @State private var confirmClear = false

    private enum Mode: String, CaseIterable, Identifiable {
        case browse = "浏览", center = "中心", adjust = "微调", outline = "画范围", insert = "插点"
        var id: Self { self }
    }

    init(fields: HikingDestinationFields, issue: String? = nil, edges: [Int] = [], onSave: @escaping (HikingDestinationFields) -> Void) {
        original = fields
        self.onSave = onSave
        _fields = State(initialValue: fields)
        _warning = State(initialValue: issue)
        _issueEdges = State(initialValue: edges)
        if fields.sourceKind == "osm" && fields.geometry != nil { _mode = State(initialValue: .adjust) }
        _searchText = State(initialValue: fields.name)

        let ring = fields.geometry?.polygons.first?.first ?? []
        _vertices = State(initialValue: ring.dropLast().compactMap(HikingGeometry.coordinate))
    }

    private var complex: Bool {
        let polygons = original.geometry?.polygons ?? []
        return polygons.count > 1 || (polygons.first?.count ?? 0) > 1
    }

    private var geometry: HikingGeometry? {
        if complex {
            var parts = fields.geometry?.polygons ?? []
            guard vertices.count >= 3 else { return nil }
            parts[part][ring] = HikingGeometry.polygon(vertices).polygons[0][0]
            return .multiPolygon(parts)
        }
        return vertices.count >= 3 ? .polygon(vertices) : nil
    }

    private func choose(_ p: Int, _ r: Int) {
        guard let current = geometry, p != part || r != ring else { return }
        fields.geometry = current
        part = p
        ring = r
        vertices = current.polygons[p][r].dropLast().compactMap(HikingGeometry.coordinate)
        selected = nil
        snapshot = []
        redo = []
        issueEdges = []
        warning = nil
        mode = .adjust
        fit = UUID()
    }

    private func ringTitle(_ p: Int, _ r: Int) -> String {
        L10n.ui("片区 {1} · ", "\(p + 1)") + (r == 0 ? L10n.ui("外边界") : L10n.ui("内孔 {1}", "\(r)"))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    TextField(L10n.ui("搜索地图地名"), text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .focused($searchFocused)
                        .submitLabel(.search)
                        .onSubmit(search)
                    Button(L10n.ui("搜索"), action: search).disabled(searchText.trimmingCharacters(in: .whitespaces).isEmpty)
                }.padding(.horizontal).padding(.vertical, 6)
                if !results.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(results.indices, id: \.self) { index in
                                let place = results[index]
                                Button {
                                    fields.centerLat = place.location.coordinate.latitude
                                    fields.centerLon = place.location.coordinate.longitude
                                    results = []
                                    fit = UUID()
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(place.name ?? L10n.ui("地图结果"))
                                        if let address = place.address?.shortAddress {
                                            Text(address).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .accessibilityLabel(place.name ?? L10n.ui("地图结果"))
                                .accessibilityValue(place.address?.shortAddress ?? "")
                            }
                        }.padding(.horizontal).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 130)
                }
                HikingDestinationMap(boundary: geometry, center: fields.center, vertices: vertices, issueEdges: issueEdges,
                                     editing: mode == .adjust || mode == .outline || mode == .insert, selectedVertex: selected, fitRequest: fit,
                                     onTap: handleTap, onMove: move, onRegionCenter: { cameraCenter = $0 })
                    .overlay {
                        if mode != .browse { Image(systemName: "scope").font(.title2).allowsHitTesting(false) }
                    }
                controls
            }
            .onAppear {
                if fields.center == nil && vertices.isEmpty && !searchText.isEmpty { search() }
            }
            .navigationTitle(L10n.ui("地图范围"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.ui("应用")) {
                        fields.geometry = geometry
                        onSave(fields)
                        dismiss()
                    }.disabled(!complex && (1...2).contains(vertices.count))
                }
            }
            .sheet(isPresented: $showRadius) {
                NavigationStack {
                    Form {
                        Slider(value: $radius, in: 100...20_000, step: 100)
                        Text(L10n.ui("半径 {1} 米", "\(Int(radius))"))
                    }
                    .navigationTitle(L10n.ui("估算范围"))
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(L10n.ui("应用")) { applyRadius(); showRadius = false }
                        }
                    }
                }.presentationDetents([.medium])
            }
            .confirmationDialog(L10n.ui("清除当前草稿范围？"), isPresented: $confirmClear) {
                Button(L10n.ui("清除范围"), role: .destructive) { change([]) }
                Button(L10n.ui("取消"), role: .cancel) {}
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Menu {
                    Picker(L10n.ui("地图操作"), selection: $mode) {
                        ForEach(Mode.allCases) { Text(L10n.ui($0.rawValue)).tag($0) }
                    }
                } label: { Label(L10n.ui(mode.rawValue), systemImage: "pencil.and.outline").frame(minHeight: 44) }
                Spacer()
                Button { fit = UUID() } label: { Image(systemName: "viewfinder").frame(width: 44, height: 44) }
                    .accessibilityLabel(L10n.ui("查看全范围"))
            }.font(.headline)
            if mode == .adjust {
                Text(L10n.ui("放大后长按拖动圆点，或选中顶点后用准星定位。")).foregroundStyle(.secondary)
            } else if mode == .outline {
                Text(vertices.count < 3 ? L10n.ui("依次轻点地图上的边界，至少标出 3 个点。") : L10n.ui("长按并拖动顶点微调边界，完成后点右上角“应用”。"))
                    .foregroundStyle(.secondary)
            } else if mode == .insert { Text(L10n.ui("轻点现有边线附近即可插入顶点。")).foregroundStyle(.secondary) }
            if complex {
                let parts = original.geometry?.polygons ?? []
                Menu(ringTitle(part, ring)) {
                    ForEach(parts.indices, id: \.self) { p in
                        ForEach(parts[p].indices, id: \.self) { r in
                            Button(ringTitle(p, r)) { choose(p, r) }
                        }
                    }
                }
            }
            Group {
                HStack {
                    Text(L10n.ui("{1} 个顶点", "\(vertices.count)"))
                    if vertices.count >= 3 {
                        Text(L10n.ui("当前环约 {1} km²", String(format: "%.2f", locale: .current, areaSquareMeters / 1_000_000)))
                    } else if !vertices.isEmpty { Text(L10n.ui("至少添加三个顶点")) }
                    Spacer()
                }
                HStack {
                    Button(L10n.ui("撤销")) { if let value = snapshot.popLast() { redo.append(vertices); vertices = value; selected = nil } }
                        .disabled(snapshot.isEmpty)
                    Button(L10n.ui("重做")) { if let value = redo.popLast() { snapshot.append(vertices); vertices = value; selected = nil } }
                        .disabled(redo.isEmpty)
                    if selected != nil && (!complex || vertices.count > 3) {
                        Button(L10n.ui("移除顶点"), role: .destructive) {
                            guard let selected, vertices.indices.contains(selected) else { return }
                            var next = vertices
                            next.remove(at: selected)
                            change(next)
                        }
                    }
                    Spacer()
                    if !complex { Menu(L10n.ui("范围工具")) {
                        Button(L10n.ui("按半径估算")) { showRadius = true }.disabled(fields.center == nil && cameraCenter == nil)
                        Button(L10n.ui("清除范围"), role: .destructive) { confirmClear = true }.disabled(vertices.isEmpty)
                    } }
                }
                if (mode == .adjust && selected != nil) || mode == .outline || mode == .insert {
                    Button(selected == nil ? L10n.ui("使用十字准星位置") : L10n.ui("将顶点移到十字准星")) {
                        guard let cameraCenter else { return }
                        if let selected { move(selected, cameraCenter) }
                        else { handleTap(cameraCenter, nil) }
                    }.disabled(cameraCenter == nil)
                }
            }
            if mode == .center {
                Button(L10n.ui("将十字准星设为展示中心")) { if let cameraCenter { handleTap(cameraCenter, nil) } }
                    .disabled(cameraCenter == nil)
            }
            if fields.sourceKind == "osm" { OSMCredit() }
            if let warning { Text(warning).foregroundStyle(.secondary) }
        }
        .font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
        .padding().background(.regularMaterial)
    }

    private func handleTap(_ coordinate: CLLocationCoordinate2D, _ vertex: Int?) {
        switch mode {
        case .center:
            fields.centerLat = coordinate.latitude
            fields.centerLon = coordinate.longitude
        case .adjust: selected = vertex
        case .outline:
            if let vertex { selected = vertex }
            else { change(vertices + [coordinate]) }
        case .insert:
            if let vertex { selected = vertex; return }
            guard vertices.count >= 2 else { return }
            let point = MKMapPoint(coordinate)
            let edge = vertices.indices.min {
                edgeDistance(point, from: $0) < edgeDistance(point, from: $1)
            }
            guard let edge else { return }
            var next = vertices
            next.insert(coordinate, at: edge + 1)
            change(next)
        case .browse: break
        }
    }

    private func move(_ index: Int, _ coordinate: CLLocationCoordinate2D) {
        guard vertices.indices.contains(index) else { return }
        var next = vertices
        next[index] = coordinate
        change(next)
        selected = index
    }

    private func edgeDistance(_ point: MKMapPoint, from index: Int) -> Double {
        let a = MKMapPoint(vertices[index])
        let b = MKMapPoint(vertices[(index + 1) % vertices.count])
        let dx = b.x - a.x, dy = b.y - a.y
        let scale = max(1, dx * dx + dy * dy)
        let t = min(1, max(0, ((point.x - a.x) * dx + (point.y - a.y) * dy) / scale))
        return hypot(point.x - a.x - dx * t, point.y - a.y - dy * t)
    }

    private func change(_ next: [CLLocationCoordinate2D]) {
        snapshot.append(vertices)
        redo = []
        issueEdges = []
        warning = nil
        vertices = next
        if next.isEmpty { mode = .outline }
        selected = nil
        fields.quality = "approximate"
        if fields.sourceKind != "osm" || next.isEmpty {
            fields.sourceKind = "manual"
            if next.isEmpty { fields.sourceRef = nil }
        }
    }

    private var areaSquareMeters: Double {
        guard let first = vertices.first else { return 0 }
        let origin = MKMapPoint(first)
        let scale = MKMetersPerMapPointAtLatitude(first.latitude)
        let points = vertices.map(MKMapPoint.init)
        let sum = points.indices.reduce(0.0) { total, index in
            let a = points[index], b = points[(index + 1) % points.count]
            return total + (a.x - origin.x) * (b.y - origin.y) - (b.x - origin.x) * (a.y - origin.y)
        }
        return abs(sum) * scale * scale / 2
    }

    private func applyRadius() {
        guard let center = fields.center ?? cameraCenter else { return }
        let origin = MKMapPoint(center)
        let points = radius * MKMapPointsPerMeterAtLatitude(center.latitude)
        change((0..<32).map { i in
            let radians = Double(i) * .pi / 16
            return MKMapPoint(x: origin.x + points * cos(radians), y: origin.y + points * sin(radians)).coordinate
        })
        fields.sourceKind = "manual"
        fields.sourceRef = nil
        fit = UUID()
    }

    private func search() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        searchFocused = false
        warning = nil
        Task {
            do {
                let request = MKLocalSearch.Request()
                request.naturalLanguageQuery = query
                let response = try await MKLocalSearch(request: request).start()
                guard query == searchText.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
                results = Array(response.mapItems.prefix(6))
                if results.isEmpty { warning = L10n.ui("没有找到该地名，可在地图手动设置中心。") }
            } catch { warning = L10n.ui("地图搜索暂不可用，可在地图手动设置中心。") }
        }
    }
}
