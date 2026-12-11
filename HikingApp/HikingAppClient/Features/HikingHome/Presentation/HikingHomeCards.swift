import CoreLocation
import SwiftUI

enum HikingHomeColor {
    static let paper = adaptive(light: 0xf6f4eb, dark: 0x141c17)
    static let surface = adaptive(light: 0xfffdf6, dark: 0x1e2a22)
    static let ink = adaptive(light: 0x1e3c2d, dark: 0xe4eddf)
    static let muted = adaptive(light: 0x57645a, dark: 0xaebdb0)
    static let border = adaptive(light: 0xe4e3d7, dark: 0x35473b)
    static let moss = adaptive(light: 0xe2ebdf, dark: 0x2e4537)
    static let sand = adaptive(light: 0xefdfc8, dark: 0x534532)
    static let ochre = adaptive(light: 0x6a4b2f, dark: 0xf0d8b7)
    static let pine = Color(hex: 0x1b3a2b)
    static let cream = Color(hex: 0xf4e5cd)

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        let lightColor = UIColor(hikingHex: light)
        let darkColor = UIColor(hikingHex: dark)
        return Color(uiColor: UIColor { @Sendable trait in
            trait.userInterfaceStyle == .dark ? darkColor : lightColor
        })
    }
}

private extension Color {
    init(hex: UInt32) { self.init(uiColor: UIColor(hikingHex: hex)) }
}

private extension UIColor {
    convenience init(hikingHex: UInt32) {
        self.init(red: CGFloat((hikingHex >> 16) & 255) / 255,
                  green: CGFloat((hikingHex >> 8) & 255) / 255,
                  blue: CGFloat(hikingHex & 255) / 255, alpha: 1)
    }
}

struct HikingHomeHero: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("找徒步线路")
                .font(.title.weight(.bold))
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
            Text("按目的地、难度和距离挑选")
                .font(.subheadline)
                .foregroundStyle(HikingHomeColor.cream)
            HStack(spacing: 7) {
                Text("开始探索")
                Image(systemName: "arrow.up.right")
            }
            .font(.subheadline.weight(.bold))
            .foregroundStyle(HikingHomeColor.pine)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(HikingHomeColor.cream, in: Capsule())
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, minHeight: 184, alignment: .bottomLeading)
        .padding(20)
        .background {
            GeometryReader { proxy in
                ZStack {
                    HikingHomeColor.pine
                    Image("HikingHomeHero")
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .accessibilityHidden(true)
                    LinearGradient(stops: [.init(color: .clear, location: 0.05),
                                           .init(color: .black.opacity(0.09), location: 0.35),
                                           .init(color: .black.opacity(0.86), location: 1)],
                                   startPoint: .topTrailing, endPoint: .bottomLeading)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 23))
        .contentShape(.rect)
    }
}

struct HikingHomeDestinationCard: View {
    let place: HikingDestination
    let regionName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .topTrailing) {
                HikingHomeGeometrySample(geometry: place.geometry, fallback: "mountain.2", tint: HikingHomeColor.ink)
                    .frame(height: 72)
                    .frame(maxWidth: .infinity)
                    .background(HikingHomeColor.moss, in: RoundedRectangle(cornerRadius: 11))
                Image(systemName: "arrow.up.right")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(HikingHomeColor.ink)
                    .padding(8)
            }
            Text(place.name)
                .font(.headline)
                .padding(.top, 3)
            Text(regionName)
                .font(.caption)
                .foregroundStyle(HikingHomeColor.muted)
            Text("\(place.publishedRouteCount) 条线路")
                .font(.footnote.weight(.medium))
                .foregroundStyle(HikingHomeColor.ink)
        }
        .foregroundStyle(HikingHomeColor.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(HikingHomeColor.surface, in: RoundedRectangle(cornerRadius: 15))
        .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(HikingHomeColor.border) }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

struct HikingHomeRouteRow: View {
    let route: HikingPublishedRoute

    var body: some View {
        HStack(spacing: 12) {
            HikingHomeGeometrySample(geometry: route.geometry, fallback: "point.topleft.down.to.point.bottomright.curvepath",
                                     tint: HikingHomeColor.ochre)
                .frame(width: 53, height: 53)
                .background(HikingHomeColor.sand, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 4) {
                Text(route.title).font(.headline)
                if let place = route.destinationName {
                    Text(place).font(.caption).foregroundStyle(HikingHomeColor.muted)
                }
                Text(metrics)
                    .font(.footnote)
                    .foregroundStyle(HikingHomeColor.muted)
                if route.demo == true {
                    Text("示意线路")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(HikingHomeColor.ochre)
                }
            }
            Spacer(minLength: 3)
            Image(systemName: "chevron.right").font(.footnote)
        }
        .foregroundStyle(HikingHomeColor.ink)
        .padding(13)
        .frame(minHeight: 75)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var metrics: String {
        var parts = [route.difficultyTitle, "\((route.distanceM / 1_000).formatted(.number.precision(.fractionLength(1)))) km"]
        if let ascent = route.ascentM { parts.append("爬升 \(ascent.formatted(.number.precision(.fractionLength(0)))) m") }
        return parts.joined(separator: " · ")
    }
}

private struct HikingHomeGeometrySample: View {
    let geometry: HikingGeometry?
    let fallback: String
    let tint: Color

    var body: some View {
        let polygons = (geometry?.polygons ?? []).map { polygon in
            polygon.map { $0.compactMap(HikingGeometry.coordinate) }
        }
        let lines = geometry?.lines ?? []
        let points = lines.flatMap { $0 } + polygons.flatMap { $0.flatMap { $0 } }
        Group {
            if let first = points.first, points.count > 1 {
                Canvas { canvas, size in
                    let centerLatitude = first.latitude * .pi / 180
                    let ratio = max(0.01, abs(cos(centerLatitude)))
                    func project(_ coordinate: CLLocationCoordinate2D) -> CGPoint {
                        let delta = (coordinate.longitude - first.longitude + 540)
                            .truncatingRemainder(dividingBy: 360) - 180
                        return CGPoint(x: delta * ratio, y: first.latitude - coordinate.latitude)
                    }
                    let projected = points.map(project)
                    guard let minX = projected.map(\.x).min(), let maxX = projected.map(\.x).max(),
                          let minY = projected.map(\.y).min(), let maxY = projected.map(\.y).max() else { return }
                    let horizontalScale = max(1, size.width - 18) / max(maxX - minX, 0.000_01)
                    let verticalScale = max(1, size.height - 18) / max(maxY - minY, 0.000_01)
                    let scale = min(horizontalScale, verticalScale)
                    func position(_ coordinate: CLLocationCoordinate2D) -> CGPoint {
                        let point = project(coordinate)
                        return CGPoint(x: size.width / 2 + (point.x - (minX + maxX) / 2) * scale,
                                       y: size.height / 2 + (point.y - (minY + maxY) / 2) * scale)
                    }
                    for polygon in polygons {
                        var outline = Path()
                        for ring in polygon where ring.count >= 3 {
                            outline.addLines(ring.map(position))
                            outline.closeSubpath()
                        }
                        canvas.fill(outline, with: .color(tint.opacity(0.13)), style: FillStyle(eoFill: true))
                        canvas.stroke(outline, with: .color(tint.opacity(0.64)), lineWidth: 1.1)
                    }
                    for line in lines where line.count > 1 {
                        var stroke = Path()
                        stroke.addLines(line.map(position))
                        canvas.stroke(stroke, with: .color(tint), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                    }
                }
            } else {
                Image(systemName: fallback)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(tint)
            }
        }
        .accessibilityHidden(true)
    }
}
