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
    let showNearby: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("公开线路").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { showAll(.init()) } label: {
                    HStack(spacing: 4) {
                        Text("查看全部")
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
                }
            }
            ForEach(Array(routes.prefix(3).enumerated()), id: \.element.versionId) { index, route in
                if index > 0 { Divider().padding(.bottom, 21) }
                NavigationLink {
                    HikingPublishedRouteView(api: api, initial: route, selectRoute: selectRoute)
                } label: {
                    DestinationPopularTrail(api: api, destination: destination, route: route, index: index)
                        .padding(.bottom, 17)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("hikingDiscovery.route.\(route.id)")
            }
            if destination.center != nil {
                Divider()
                Button(action: showNearby) {
                    HStack {
                        Text("查看附近起点").foregroundStyle(HikingDiscoveryStyle.forest).layoutPriority(1)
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
        .tint(HikingDiscoveryStyle.forest)
        .padding(.horizontal, 18)
        .padding(.top, 15)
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
                    Text("\(route.destinationName ?? "目的地") · 起点相距 \(meters / 1000, specifier: "%.1f") km")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let match = route.placeMatch {
                    Text(match.summary).font(.footnote).foregroundStyle(.secondary)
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

private struct DestinationPopularTrail: View {
    let api: DestinationAPI
    let destination: HikingDestination
    let route: HikingPublishedRoute
    let index: Int
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if !typeSize.isAccessibilitySize {
                cover
                    .frame(width: 117, height: 93)
                    .clipShape(.rect(cornerRadius: 12))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 9) {
                Text(route.title)
                    .font(.headline)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                HStack(spacing: 14) {
                    Text(distance)
                    if let meters = route.ascentM {
                        Label("\(meters.formatted(.number.precision(.fractionLength(0)))) m",
                              systemImage: "arrow.up")
                            .accessibilityLabel("累计爬升 \(Int(meters)) 米")
                    }
                }
                .font(.footnote).foregroundStyle(.secondary)
                if let seconds = route.estimatedDurationS {
                    Label(Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated,
                                                                      maximumUnitCount: 2)), systemImage: "clock")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    Text(route.difficultyTitle)
                        .font(.caption)
                        .foregroundStyle(HikingDiscoveryStyle.forest)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(scheme == .dark ? HikingDiscoveryStyle.muted :
                            Color(red: 0.875, green: 0.941, blue: 0.886), in: Capsule())
                    if route.coverage != "complete" {
                        Text("部分线路").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if route.demo == true {
                    Label("示意线路 · 不可用于实地参考", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.top, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                .padding(.top, 38).accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var distance: String {
        route.distanceM < 1_000
            ? String(format: "%.0f m", route.distanceM)
            : String(format: "%.1f km", route.distanceM / 1_000)
    }

    private var placePhoto: URL? {
        guard let guide = destination.guide else { return nil }
        let linked = guide.sights.filter { $0.routeIds.contains(route.id) }.compactMap(\.photoUrl)
        let photos = guide.photos
        let candidates = linked + Array(photos.dropFirst(index)) + photos
        return candidates.compactMap { URL(string: $0) }.first { $0.scheme == "https" }
    }

    private var cover: some View {
        ZStack {
            HikingTrailThumbnail(geometry: route.geometry, color: HikingTrailPalette.color(at: index),
                                 size: CGSize(width: 117, height: 93))
            if let placePhoto {
                DestinationPhotoImage(url: placePhoto) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill().frame(width: 117, height: 93).clipped()
                    }
                }
            }
            if let photo = route.photos?.first {
                HikingRoutePublicThumbnail(api: api, route: route, fileID: photo.thumbnailFileId,
                                           width: 117, height: 93, showsLoadingStatus: false)
            }
        }
    }
}
