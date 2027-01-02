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
        let colors: [Color] = [.orange, .green, .blue, .indigo, .pink, .teal]
        return colors[index % colors.count]
    }
}

struct HikingDestinationRoutesSection: View {
    let api: DestinationAPI
    let destination: HikingDestination
    let routes: [HikingPublishedRoute]
    let selectRoute: ((HikingPublishedRoute) -> Void)?
    let showAll: (HikingDiscoveryRouteFilters) -> Void
    var sample = false
    @State private var position: Int? = 0

    private func metrics(_ route:HikingPublishedRoute) -> String {
        let km = String(format:"%.1f km",route.distanceM/1000)
        let duration = route.estimatedDurationS.map { seconds in
            let minutes = max(1,Int((Double(seconds)/60).rounded()))
            if minutes < 60 { return L10n.ui("约 {1} 分钟", "\(minutes)") }
            if minutes % 30 == 0 {
                let hours = minutes % 60 == 0 ? String(minutes/60) : "\(minutes/60).5"
                return L10n.ui("约 {1} 小时", "\(hours)")
            }
            return L10n.ui("约 {1} 小时 {2} 分钟", "\(minutes/60)", "\(minutes%60)")
        }
        return km + " · " + (duration ?? route.difficultyTitle)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L10n.ui("徒步线路")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { showAll(.init()) } label: {
                    HStack(spacing: 4) {
                        Text(L10n.ui("全部 {1} 条", "\(max(routes.count,destination.publishedRouteCount))"))
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
                }
            }
            let pages = (routes.count+2)/3
            let current = min(max(0, position ?? 0), max(0, pages - 1))
            HikingChatEntry(destinationID: destination.id,
                            map: DestinationMapContext(destination: destination, routes: routes,
                                                       selectRoute: selectRoute, previewPage: current))
                .padding(.top, 12)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 0) {
                    ForEach(0..<pages,id:\.self) { page in
                        VStack(spacing: 24) {
                            let group = routes.dropFirst(page * 3).prefix(3)
                            ForEach(Array(group.enumerated()), id: \.element.versionId) { offset, route in
                                HStack(spacing:10) {
                                    NavigationLink {
                                        HikingPublishedRouteView(api:api,initial:route,selectRoute:selectRoute)
                                    } label: {
                                        HStack(spacing: 16) {
                                            HikingTrailThumbnail(
                                                geometry: route.geometry,
                                                color: HikingTrailPalette.color(at: page * 3 + offset),
                                                size: CGSize(width: 48, height: 48),
                                                background: Color(uiColor: .systemGray5)
                                            )
                                            VStack(alignment:.leading,spacing:5) {
                                                Text(route.title).font(.headline).lineLimit(2)
                                                Text(metrics(route)).font(.subheadline).foregroundStyle(.secondary)
                                                if route.demo == true && !sample {
                                                    Text(L10n.ui("示意线路 · 不可用于实地参考")).font(.caption2).foregroundStyle(.secondary)
                                                } else if route.coverage != "complete" && !sample {
                                                    Text(L10n.ui("部分线路")).font(.caption2).foregroundStyle(.secondary)
                                                }
                                            }.frame(maxWidth:.infinity,alignment:.leading)
                                        }.contentShape(Rectangle())
                                    }.buttonStyle(.plain).accessibilityIdentifier("hikingDiscovery.route.\(route.id)")
                                    HikingRouteFavoriteButton(api:api,routeID:route.id)
                                }
                            }
                        }.containerRelativeFrame(.horizontal)
                            .id(page)
                    }
                }.scrollTargetLayout()
            }.scrollIndicators(.hidden).scrollTargetBehavior(.paging).scrollPosition(id:$position, anchor: .leading)
                .padding(.top, 28).padding(.bottom, 14)
                .accessibilityIdentifier("place.trails")
            if pages > 1 {
                HStack(spacing:7) {
                    ForEach(0..<pages,id:\.self) { page in
                        Circle().fill(page == current ? Color.outingGreen : .gray.opacity(0.4)).frame(width:7,height:7)
                    }
                }.frame(maxWidth:.infinity).padding(.bottom,14)
            }
        }
        .tint(HikingDiscoveryStyle.forest)
        .padding(.horizontal, 18)
        .padding(.top, 0)
        .padding(.bottom, 6)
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
                    Text(L10n.ui("{1} · 起点相距 {2} km", "\(route.destinationName ?? L10n.ui("目的地"))", String(format: "%.1f", locale: .current, meters / 1000)))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let match = route.placeMatch {
                    Text(match.summary).font(.footnote).foregroundStyle(.secondary)
                }
                if route.demo == true {
                    Label(L10n.ui("示意线路 · 不可用于实地参考"), systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if route.coverage != "complete" {
                    Text(L10n.ui("部分线路")).font(.caption).foregroundStyle(.secondary)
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
        case "loop": L10n.ui("环线")
        case "out_and_back": L10n.ui("往返")
        case "point_to_point": L10n.ui("穿越")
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
