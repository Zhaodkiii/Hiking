import CoreLocation
import SwiftUI

struct HikingElevationChart: View {
    let profile: HikingElevationProfile
    var compact = false

    var body: some View {
        let samples = profile.samples
        let minimum = samples.lazy.map(\.altitude).min()
        let maximum = samples.lazy.map(\.altitude).max()
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                ZStack {
                    Canvas { context, size in
                        guard let minimum, let maximum else { return }
                        var path = Path()
                        for sample in samples {
                            let x = sample.distance / max(profile.distance, 1) * size.width
                            let y = maximum == minimum ? size.height / 2 :
                                2 + (maximum - sample.altitude) / (maximum - minimum) * (size.height - 4)
                            let point = CGPoint(x: x, y: y)
                            if sample.startsLine {
                                path.move(to: point)
                                context.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)), with: .color(.green))
                            } else {
                                path.addLine(to: point)
                            }
                        }
                        context.stroke(path, with: .color(Color(red: 0.2, green: 0.49, blue: 0.21)), lineWidth: 2)
                    }
                    if samples.isEmpty {
                        Text(L10n.ui("暂无海拔数据")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !compact, let minimum, let maximum {
                    VStack(alignment: .trailing) {
                        Text("\(Int(maximum.rounded())) m")
                        Spacer()
                        Text("\(Int(minimum.rounded())) m")
                    }.font(.caption2)
                }
            }.frame(height: compact ? 50 : 68)
            if !compact {
                Divider()
                HStack {
                    Text("0 km")
                    Spacer()
                    if profile.distance > 0 {
                        Text(String(format: "%.2f km", profile.distance / 2000))
                        Spacer()
                        Text(String(format: "%.2f km", profile.distance / 1000))
                    }
                }.font(.caption2)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.ui("海拔剖面"))
        .accessibilityValue(minimum.flatMap { low in maximum.map { high in L10n.ui("{1} 至 {2} 米", "\(Int(low.rounded()))", "\(Int(high.rounded()))") } } ?? L10n.ui("暂无海拔数据"))
    }
}

// Approximate apparent sunset at sea level. Terrain and local obstructions can hide the sun earlier.
enum HikingDaylight {
    static func sunset(near coordinate: CLLocationCoordinate2D, on date: Date) -> Date? {
        let degrees = Double.pi / 180
        let longitudeSeconds = coordinate.longitude * 240
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let solarDate = date.addingTimeInterval(longitudeSeconds)
        guard let day = utc.ordinality(of: .day, in: .year, for: solarDate),
              let days = utc.range(of: .day, in: .year, for: solarDate)?.count else { return nil }
        let gamma = 2 * Double.pi * Double(day - 1) / Double(days)
        let equation = 229.18 * (0.000075 + 0.001868 * cos(gamma) - 0.032077 * sin(gamma)
                                 - 0.014615 * cos(2 * gamma) - 0.040849 * sin(2 * gamma))
        let declination = 0.006918 - 0.399912 * cos(gamma) + 0.070257 * sin(gamma)
            - 0.006758 * cos(2 * gamma) + 0.000907 * sin(2 * gamma)
            - 0.002697 * cos(3 * gamma) + 0.00148 * sin(3 * gamma)
        let latitude = coordinate.latitude * degrees
        let cosine = (cos(90.833 * degrees) - sin(latitude) * sin(declination)) / (cos(latitude) * cos(declination))
        guard (-1...1).contains(cosine) else { return nil }
        let minutes = 720 - 4 * coordinate.longitude - equation + 4 * acos(cosine) / degrees
        return utc.startOfDay(for: solarDate).addingTimeInterval(minutes * 60)
    }
}
