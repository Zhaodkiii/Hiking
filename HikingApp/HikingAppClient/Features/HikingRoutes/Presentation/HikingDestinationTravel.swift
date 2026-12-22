import SwiftUI

struct HikingDestinationTravel: View {
    let destination: HikingDestination
    let api: DestinationAPI
    @Environment(\.scenePhase) private var phase
    @State private var forecast: [HikingForecastDay] = []
    @State private var expanded = false
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        let months = destination.guide?.bestMonths ?? []
        let season = destination.guide?.season
        VStack(alignment: .leading, spacing: 16) {
            if season != nil || !months.isEmpty {
                Text("什么时候去").font(.title2.bold())
                if let season { Text(season).lineSpacing(4) }
                if !months.isEmpty {
                    HStack(alignment: .bottom, spacing: 5) {
                        ForEach(1...12, id: \.self) { month in
                            let selected = months.contains(month)
                            VStack {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(selected ? Color.teal : Color(uiColor: .systemGray4))
                                    .frame(height: selected ? 34 : 10)
                                Text(String(month)).font(.caption2).minimumScaleFactor(0.6).lineLimit(1)
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(month) 月" + (selected ? "，推荐" : ""))
                        }
                    }
                    Text("高柱表示推荐月份").font(.caption).foregroundStyle(.secondary)
                }
                if destination.forecastAvailable == true { Divider() }
            }
            if destination.forecastAvailable == true {
                HStack {
                    Text("近期天气").font(.title2.bold())
                    Spacer()
                    if forecast.count > 5 {
                        Button(expanded ? "收起" : "7 天预报 ›") { expanded.toggle() }
                    }
                }
                if failed {
                    Button("预报暂不可用，点此重试") { attempt += 1 }
                } else if let first = forecast.first {
                    Text("地点中心附近 · 当地时间 · 山顶天气可能不同").font(.footnote).foregroundStyle(.secondary)
                    ScrollView(.horizontal) {
                        HStack(spacing: 0) {
                            ForEach(forecast.prefix(expanded ? 7 : 5)) { day in
                                VStack(spacing: 8) {
                                    Text(day.date.suffix(5).replacingOccurrences(of: "-", with: "/")).font(.footnote)
                                    Image(systemName: day.condition.0).symbolRenderingMode(.hierarchical)
                                        .foregroundStyle(day.code == 0 ? Color.orange : Color.primary.opacity(0.72))
                                        .font(.title2).frame(height: 28).accessibilityLabel(day.condition.1)
                                    Text("\(day.high)°").font(.headline)
                                    Text("\(day.low)°").font(.subheadline).foregroundStyle(.secondary)
                                }.containerRelativeFrame(.horizontal) { length, _ in
                                    max(48, length / (expanded ? 7 : 5))
                                }
                            }
                        }
                    }
                    if let rise = first.sunrise, let set = first.sunset {
                        HStack {
                            Label("日出 \(rise)", systemImage: "sunrise")
                            Spacer()
                            Label("日落 \(set)", systemImage: "sunset")
                        }.font(.subheadline)
                    }
                    Link("天气数据由 Open-Meteo 提供", destination: URL(string: "https://open-meteo.com/")!).font(.caption)
                } else { ProgressView() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(20)
        .onDisappear { forecast = [] }
        .task(id: "\(phase)-\(destination.id)-\(destination.forecastAvailable == true)-\(attempt)") {
            forecast = []
            guard phase == .active, destination.forecastAvailable == true else { return }
            failed = false
            let days = try? await api.forecast(destination.id)
            guard !Task.isCancelled else { return }
            forecast = days ?? []
            failed = forecast.isEmpty
        }
    }
}

private extension HikingForecastDay {
    var condition: (String, String) {
        switch code {
        case 0: ("sun.max.fill", "晴")
        case 1, 2: ("cloud.sun.fill", "多云")
        case 3: ("cloud.fill", "阴")
        case 45, 48: ("cloud.fog.fill", "雾")
        case 51...57: ("cloud.drizzle.fill", "毛毛雨")
        case 66, 67: ("cloud.sleet.fill", "冻雨")
        case 61...65, 80...82: ("cloud.rain.fill", "雨")
        case 71...77, 85, 86: ("cloud.snow.fill", "雪")
        case 95...99: ("cloud.bolt.rain.fill", "雷雨")
        default: ("questionmark", "天气未知")
        }
    }
}
