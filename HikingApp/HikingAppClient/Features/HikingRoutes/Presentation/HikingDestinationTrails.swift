import MapKit
import SwiftUI

struct HikingTrailThumbnail: View {
    let geometry: HikingGeometry?
    var color: Color = HikingDiscoveryStyle.forest
    var size = CGSize(width: 52, height: 52)
    var background = HikingDiscoveryStyle.muted

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(background)
            if let segments = geometry?.lines.filter({ $0.count > 1 }), !segments.isEmpty {
                Canvas { context, size in
                    let segments = segments.map { $0.map { MKMapPoint($0) } }
                    let bounds = segments.joined().reduce(MKMapRect.null) { result, point in
                        result.union(MKMapRect(x: point.x, y: point.y, width: 1, height: 1))
                    }
                    guard !bounds.isNull else { return }
                    let scale = min(size.width / bounds.width, size.height / bounds.height)
                    var path = Path()
                    var start: CGPoint?
                    for segment in segments {
                        for (index, point) in segment.enumerated() {
                            let pixel = CGPoint(x: size.width / 2 + (point.x - bounds.midX) * scale,
                                                y: size.height / 2 + (point.y - bounds.midY) * scale)
                            if index == 0 { path.move(to: pixel) } else { path.addLine(to: pixel) }
                            if start == nil { start = pixel }
                        }
                    }
                    context.stroke(path, with: .color(color),
                                   style: StrokeStyle(lineWidth: 2.25, lineCap: .round, lineJoin: .round))
                    if let start {
                        let dot = Path(ellipseIn: CGRect(x: start.x - 3, y: start.y - 3, width: 6, height: 6))
                        context.fill(dot, with: .color(.white))
                        context.stroke(dot, with: .color(color), lineWidth: 1.5)
                    }
                }.padding(size.width > 52 ? 12 : 9)
            } else {
                Image(systemName: "point.bottomleft.forward.to.point.topright.scurvepath")
                    .foregroundStyle(color)
            }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
    }
}

enum HikingTrailPalette {
    static func color(at index: Int) -> Color {
        let colors: [Color] = [.blue, .teal, .orange, .indigo, .pink, .green]
        return colors[index % colors.count]
    }
}

struct HikingDestinationRoutesSection: View {
    let api: DestinationAPI
    let destination: HikingDestination
    let routes: [HikingPublishedRoute]
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    let showAll: (HikingDiscoveryRouteFilters) -> Void
    let showNearby: () -> Void

    @State private var showsFilters = false
    @State private var appliedFilters: HikingDiscoveryRouteFilters?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("徒步线路").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { showAll(.init()) } label: {
                    HStack(spacing: 4) {
                        Text("全部 \(max(routes.count, destination.publishedRouteCount)) 条")
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    }
                    .font(.subheadline)
                    .frame(minHeight: 44)
                }
            }
            ViewThatFits(in: .horizontal) {
                filters
                ScrollView(.horizontal) { filters }.scrollIndicators(.hidden)
            }
            Divider()
            ForEach(Array(routes.prefix(3).enumerated()), id: \.element.versionId) { index, route in
                if index > 0 { Divider().padding(.leading, 100) }
                NavigationLink {
                    HikingPublishedRouteView(api: api, initial: route, selectRoute: selectRoute)
                } label: {
                    HikingDestinationTrailRow(route: route, color: HikingTrailPalette.color(at: index))
                        .padding(.vertical, 12)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("hikingDiscovery.route.\(route.id)")
            }
            if destination.center != nil {
                Divider()
                Button(action: showNearby) {
                    HStack {
                        Text("查看附近起点").foregroundStyle(.blue).layoutPriority(1)
                        Spacer()
                        Text("距\(destination.name)中心 20 公里内").font(.footnote).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .font(.subheadline)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .tint(.blue)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 6)
        .sheet(isPresented: $showsFilters, onDismiss: {
            guard let appliedFilters else { return }
            self.appliedFilters = nil
            showAll(appliedFilters)
        }) {
            HikingDiscoveryFilterSheet(draft: .init()) { appliedFilters = $0 }
        }
    }

    private var filters: some View {
        HStack(spacing: 18) {
            Menu {
                Button("全部难度") { showAll(.init()) }
                ForEach(HikingRouteDifficulty.allCases) { level in
                    Button(level.title) { showAll(.init(difficulty: level.rawValue)) }
                }
            } label: { menuLabel("难度") }
            Menu {
                Button("不限里程") { showAll(.init()) }
                ForEach(HikingDiscoveryRouteFilters.distancesKM, id: \.self) { km in
                    Button("\(km) km 以内") { showAll(.init(distance: km * 1000)) }
                }
            } label: { menuLabel("里程") }
            Menu {
                Button("不限用时") { showAll(.init()) }
                ForEach(HikingDiscoveryRouteFilters.durationsHours, id: \.self) { hours in
                    Button("\(hours) 小时以内") { showAll(.init(duration: hours * 3600)) }
                }
            } label: { menuLabel("用时") }
            Spacer(minLength: 0)
            Button { showsFilters = true } label: {
                Label("筛选", systemImage: "slider.horizontal.3").fixedSize().frame(minHeight: 44)
            }
            .accessibilityIdentifier("hikingDiscovery.filters")
        }
        .font(.subheadline)
    }

    private func menuLabel(_ title: String) -> some View {
        HStack(spacing: 5) {
            Text(title)
            Image(systemName: "chevron.down").font(.caption.weight(.medium))
        }
        .fixedSize()
        .frame(minWidth: 44, minHeight: 44)
        .foregroundStyle(Color.primary)
    }
}

struct HikingDestinationTrailRow: View {
    let route: HikingPublishedRoute
    let color: Color
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        HStack(spacing: 14) {
            if !textSize.isAccessibilitySize {
                HikingTrailThumbnail(geometry: route.geometry, color: color,
                                     size: CGSize(width: 86, height: 80), background: color.opacity(0.09))
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(route.title).font(.headline)
                Text([route.difficultyTitle, routeType].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary)
                Text(metrics).font(.footnote).monospacedDigit()
                if let meters = route.startDistanceM {
                    Text("\(route.destinationName ?? "目的地") · 起点相距 \(meters / 1000, specifier: "%.1f") km")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if route.demo == true {
                    Label("示意线路 · 不可用于实地参考", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if route.coverage != "complete" {
                    Text("部分线路").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var routeType: String? {
        switch route.routeType {
        case "loop": "环线"
        case "out_and_back": "往返"
        case "point_to_point": "穿越"
        default: nil
        }
    }

    private var metrics: String {
        let distance = route.distanceM < 1_000
            ? String(format: "%.0f m", route.distanceM)
            : String(format: "%.1f km", route.distanceM / 1_000)
        let ascent = route.ascentM.map { "↑ " + $0.formatted(.number.precision(.fractionLength(0))) + " m" }
        let duration = route.estimatedDurationS.map {
            Duration.seconds($0).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 2))
        }
        return [distance, ascent, duration].compactMap { $0 }.joined(separator: "  ·  ")
    }
}
