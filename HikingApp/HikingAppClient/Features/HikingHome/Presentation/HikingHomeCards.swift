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

struct HikingHomeRouteRow: View {
    let route: HikingPublishedRoute
    let index: Int

    var body: some View {
        HStack(spacing: 10) {
            HikingHomeGeometrySample(geometry: route.geometry, fallback: "figure.hiking",
                                     tint: HikingTrailPalette.color(at: index))
                .frame(width: 48, height: 48)
                .background(.quaternary, in: .rect(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 5) {
                Text(route.title).font(.headline)
                Text(route.homeSummary).font(.subheadline).foregroundStyle(.secondary)
                if route.demo == true && !route.title.contains("演示") {
                    Text(L10n.ui("示意线路")).font(.caption).foregroundStyle(HikingHomeColor.ochre)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

}

extension HikingPublishedRoute {
    var homeSummary: String {
        difficultyTitle + " · " + distanceAndAscent
    }

    private var distanceAndAscent: String {
        var parts = [homeMapLabel]
        if let ascent = ascentM { parts.append(L10n.ui("爬升 {1} m", "\(ascent.formatted(.number.precision(.fractionLength(0))))")) }
        return parts.joined(separator: " · ")
    }

    var homeMetrics: String {
        difficultyTitle + " · " + searchMetrics
    }

    var searchMetrics: String {
        var parts = [distanceAndAscent]
        if let seconds = estimatedDurationS, seconds > 0 {
            parts.append(L10n.ui("预计 ") + Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))
        }
        return parts.joined(separator: " · ")
    }
}

struct HikingHomeGeometrySample: View {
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
