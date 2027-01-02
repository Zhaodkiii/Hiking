import MapKit
import SwiftUI
import WeatherKit

@MainActor @Observable
final class HikingRouteWeather {
    struct Report {
        let current: CurrentWeather
        let days: [DayWeather]
        let hours: [HourWeather]
        let attribution: WeatherAttribution
        let zone: TimeZone
    }

    private(set) var report: Report?
    private(set) var failed = false
    var retry = 0
    var selected: Int?
    private var lastLocation: CLLocation?
    private var updated: Date?

    static func forecastWeek<T>(_ values: [T], date: KeyPath<T, Date>, now: Date, zone: TimeZone) -> [T] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let today = calendar.startOfDay(for: now)
        guard let end = calendar.date(byAdding: .day, value: 7, to: today) else { return [] }
        return values.filter { (today..<end).contains($0[keyPath: date]) }
    }

    func load(_ point: CLLocationCoordinate2D?) async {
        guard let point, CLLocationCoordinate2DIsValid(point) else {
            report = nil
            selected = nil
            return
        }
        let location = CLLocation(latitude: point.latitude, longitude: point.longitude)
        if let lastLocation, lastLocation.distance(from: location) < 1, let updated,
           let report, Date.now.timeIntervalSince(updated) < 900 {
            var calendar = Calendar.current
            calendar.timeZone = report.zone
            if calendar.isDateInToday(updated) { return }
        }
        failed = false
        report = nil
        selected = nil
        do {
            let service = WeatherService.shared
            async let attribution = service.attribution
            async let forecast = service.weather(for: location, including: .current, .daily, .hourly)
            let items = try? await MKReverseGeocodingRequest(location: location)?.mapItems
            let zone = items?.first?.timeZone ?? .current
            let (current, daily, hourly) = try await forecast
            let source = try await attribution
            try Task.checkCancellation()
            let days = Self.forecastWeek(Array(daily), date: \.date, now: .now, zone: zone)
            guard !days.isEmpty else { failed = true; return }
            report = Report(current: current, days: days, hours: Array(hourly), attribution: source, zone: zone)
            updated = .now
            lastLocation = location
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

struct HikingRouteWeatherCard: View {
    @Bindable var weather: HikingRouteWeather
    var compact = false
    var expanded = false
    var atPlace = false
    private var weeklyLayout: Bool { atPlace || inlineWeek }
    var inlineWeek = false
    var samplePlace = false
    @State private var dayIndex = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if expanded {
            detail(weather.selected ?? 0)
        } else if samplePlace {
            placeWeek(nil)
            Text(L10n.ui("演示数据 · 线路与天气仅供预览")).font(.caption2).foregroundStyle(.secondary)
                .frame(maxWidth:.infinity,alignment:.trailing).padding(.top,6)
        } else if let report = weather.report {
            VStack(spacing: weeklyLayout ? 18 : 6) {
                if atPlace || inlineWeek { placeWeek(report) } else if compact {
                    Button { weather.selected = 0 } label: {
                        HStack {
                            icon(report.current.symbolName).font(.title)
                            Text(temp(report.current.temperature)).font(.title.bold())
                            Text(report.current.condition.description)
                            Spacer()
                            Text(L10n.ui("起点天气")).font(.subheadline)
                            Image(systemName: "chevron.right").font(.caption.bold())
                        }.padding(14).background(sky)
                    }.buttonStyle(.plain)
                } else {
                    week(report)
                }
                credit(report.attribution)
            }
        } else if !compact {
            if weather.failed {
                HStack {
                    Label(atPlace ? L10n.ui("地点天气暂不可用") : L10n.ui("起点天气暂不可用"), systemImage: "cloud")
                    Spacer()
                    Button(L10n.ui("重试")) { weather.retry += 1 }.frame(minHeight: 44)
                }.font(.subheadline)
            } else {
                ProgressView(atPlace ? L10n.ui("正在获取地点天气") : L10n.ui("正在获取起点天气")).frame(maxWidth: .infinity).padding()
            }
        }
    }

    private var sky: some View {
        RoundedRectangle(cornerRadius: 16)
            .fill(LinearGradient(colors: scheme == .dark ? [.blue.opacity(0.45), .indigo.opacity(0.35)] :
                [Color(red: 0.53, green: 0.78, blue: 1), Color(red: 0.83, green: 0.92, blue: 1)],
                startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).symbolRenderingMode(.multicolor)
    }

    private func temp(_ value: Measurement<UnitTemperature>) -> String {
        value.converted(to: .celsius).value.formatted(.number.precision(.fractionLength(0))) + "°"
    }

    @ViewBuilder private func week(_ report: HikingRouteWeather.Report) -> some View {
        ViewThatFits(in: .horizontal) {
            days(report)
            ScrollView(.horizontal) { days(report) }.scrollIndicators(.hidden)
        }
        .padding(5).background(sky)
        .environment(\.timeZone, report.zone)
    }

    private struct DaySummary {
        let date: Date
        let degrees, symbol, description, range, wind: String
        let dawn, dusk: Date?
    }

    private func summary(_ report:HikingRouteWeather.Report?) -> [DaySummary] {
        if let report {
            return report.days.map { day in
                let now = isToday(day.date,zone:report.zone)
                let wind = (now ? report.current.wind : day.wind).speed.converted(to:.metersPerSecond)
                return DaySummary(date:day.date,
                    degrees:temp(now ? report.current.temperature : day.highTemperature),
                    symbol:now ? report.current.symbolName : day.symbolName,
                    description:now ? report.current.condition.description : day.condition.description,
                    range:temp(day.lowTemperature)+" – "+temp(day.highTemperature),
                    wind:wind.value.formatted(.number.precision(.fractionLength(0...1)))+" m/s",
                    dawn:day.sun.sunrise,dusk:day.sun.sunset)
            }
        }
        #if DEBUG
        if samplePlace {
            return (0..<7).map { i in
                let date = OutingClock.add(i,to:OutingClock.today)
                let sunny = i%3 != 1
                return DaySummary(date:date,degrees:"\(22+i%4)°",symbol:sunny ? "sun.max.fill" : "cloud.sun.fill",
                    description:sunny ? L10n.ui("晴") : L10n.ui("多云"),range:"\(15+i%3)° – \(26+i%3)°",wind:"\(3+i%2) m/s",
                    dawn:date.addingTimeInterval(Double(372+i)*60),dusk:date.addingTimeInterval(Double(1068-i)*60))
            }
        }
        #endif
        return []
    }

    @ViewBuilder private func placeWeek(_ report:HikingRouteWeather.Report?) -> some View {
        let days = summary(report)
        let index = min(dayIndex,days.count-1)
        if days.indices.contains(index) {
            let day = days[index]
            VStack(spacing: weeklyLayout ? 30 : 26) {
                HStack(spacing:0) {
                    ForEach(days.indices,id:\.self) { i in
                        let date = days[i].date
                        Button { dayIndex = i } label: {
                            VStack(spacing:4) {
                                if weeklyLayout {
                                    Text(date, format: .verbatim("\(day: .twoDigits)", timeZone: report?.zone ?? OutingClock.calendar.timeZone, calendar: OutingClock.calendar))
                                        .font(.callout.weight(.semibold)).monospacedDigit()
                                } else {
                                    Text(date,format:.dateTime.day(.twoDigits)).font(.headline)
                                }
                                Text(date,format:.dateTime.weekday(.narrow)).font(weeklyLayout ? .caption : .subheadline)
                            }.padding(.vertical,7).frame(minWidth: weeklyLayout ? 36 : 40)
                                .foregroundStyle(index == i ? Color(uiColor:.systemBackground) : .primary)
                                .background(index == i ? Color.primary : .clear,in:.rect(cornerRadius:15))
                                .frame(maxWidth:.infinity).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("place.day.\(i)")
                            .accessibilityAddTraits(index == i ? .isSelected : [])
                    }
                }
                Button { if report != nil { weather.selected = index } } label: {
                    ViewThatFits(in:.horizontal) {
                        HStack { temperature(day); Spacer(minLength: weeklyLayout ? 24 : 12); conditions(day) }
                        VStack(alignment:.leading,spacing: weeklyLayout ? 18 : 10) { temperature(day); conditions(day) }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("place.weather")
            }
            .environment(\.timeZone,report?.zone ?? OutingClock.calendar.timeZone)
        }
    }

    private func temperature(_ day:DaySummary) -> some View {
        VStack(alignment:.leading,spacing: weeklyLayout ? 6 : 2) {
            HStack(spacing: weeklyLayout ? 10 : 5) {
                Text(day.degrees).font(.system(size: weeklyLayout ? 52 : 66,weight:.bold)).monospacedDigit()
                icon(day.symbol).font(.system(size: weeklyLayout ? 36 : 46))
            }
            Text(day.description+"  "+day.range).font(weeklyLayout ? .subheadline : .headline.weight(.regular)).foregroundStyle(.secondary)
        }.fixedSize(horizontal:true,vertical:false)
    }

    private func conditions(_ day:DaySummary) -> some View {
        VStack(alignment:.leading,spacing: weeklyLayout ? 14 : 11) {
            Label(day.wind,systemImage:"wind")
            if let dawn = day.dawn { Label { Text(dawn,format:.dateTime.hour(.twoDigits(amPM:.omitted)).minute()) } icon: { Image(systemName:"sunrise") } }
            if let dusk = day.dusk { Label { Text(dusk,format:.dateTime.hour(.twoDigits(amPM:.omitted)).minute()) } icon: { Image(systemName:"sunset") } }
        }.font((weeklyLayout ? Font.subheadline : .callout).monospacedDigit()).fixedSize()
    }

    private func isToday(_ date: Date, zone: TimeZone) -> Bool {
        var calendar = Calendar.current
        calendar.timeZone = zone
        return calendar.isDateInToday(date)
    }

    private func days(_ report: HikingRouteWeather.Report) -> some View {
        HStack(spacing: 0) {
            ForEach(report.days.indices, id: \.self) { i in
                let day = report.days[i]
                let active = (weather.selected ?? 0) == i
                Button { weather.selected = i } label: {
                    VStack(spacing: 5) {
                        if isToday(day.date, zone: report.zone) { Text(L10n.ui("今天")) } else { Text(day.date, format: .dateTime.weekday(.abbreviated)) }
                        icon(day.symbolName).font(.body)
                        Text(temp(day.highTemperature)).font(.subheadline.bold())
                    }
                    .font(.caption.weight(.semibold)).fixedSize()
                    .foregroundStyle(active ? Color.white : .primary)
                    .frame(minWidth: typeSize.isAccessibilitySize ? 72 : 44, maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(active ? Color.black.opacity(0.86) : .clear, in: .capsule)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(L10n.ui("{1}，{2}，最高{3}，最低{4}", (day.date).formatted(.dateTime.month().day()), "\(day.condition.description)", "\(temp(day.highTemperature))", "\(temp(day.lowTemperature))")))
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }

    private func credit(_ source: WeatherAttribution) -> some View {
        Link(destination: source.legalPageURL) {
            HStack(spacing: 6) {
                AsyncImage(url: scheme == .dark ? source.combinedMarkLightURL : source.combinedMarkDarkURL) { image in
                    image.resizable().scaledToFit().frame(height: 15)
                } placeholder: { Text("Apple Weather") }
                Text(L10n.ui("数据来源 ↗"))
            }.font(.caption2).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func detail(_ index: Int) -> some View {
        NavigationStack {
            ScrollView {
                if let r = weather.report, r.days.indices.contains(index) {
                    let day = r.days[index]
                    var calendar: Calendar {
                        var c = Calendar.current
                        c.timeZone = r.zone
                        return c
                    }
                    let hours = r.hours.filter { calendar.isDate($0.date, inSameDayAs: day.date) && $0.date.timeIntervalSinceNow > -3600 }
                    VStack(spacing: 18) {
                        week(r)
                        Text(day.date, format: .dateTime.month().day().weekday(.wide))
                        HStack {
                            icon(day.symbolName)
                            Text(day.condition.description)
                        }.font(.largeTitle.bold())
                        Text(L10n.ui("最高 {1}  ·  最低 {2}", "\(temp(day.highTemperature))", "\(temp(day.lowTemperature))"))
                        if !hours.isEmpty {
                            ScrollView(.horizontal) {
                                HStack(spacing: 18) {
                                    ForEach(hours, id: \.date) { hour in
                                        VStack(spacing: 10) {
                                            Text(hour.date, format: .dateTime.hour().minute())
                                            icon(hour.symbolName)
                                            Text(temp(hour.temperature)).bold()
                                        }
                                    }
                                }.padding()
                            }.background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18))
                        }
                        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 16) {
                            GridRow { Text(L10n.ui("降水概率")); Text(day.precipitationChance, format: .percent.precision(.fractionLength(0))) }
                            GridRow { Text(L10n.ui("风速")); Text(day.wind.speed.converted(to: .kilometersPerHour), format: .measurement(width: .abbreviated, usage: .asProvided)) }
                            GridRow { Text(L10n.ui("紫外线指数")); Text("\(day.uvIndex.value)") }
                            if let sunset = day.sun.sunset {
                                GridRow { Text(L10n.ui("日落")); Text(sunset, format: .dateTime.hour().minute()) }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18))
                        credit(r.attribution)
                    }.padding().environment(\.timeZone, r.zone)
                        .frame(maxWidth: 620)

                }
            }
            .background {
                LinearGradient(colors: [.blue.opacity(0.26), .cyan.opacity(0.10), .clear],
                               startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            }
            .navigationTitle(atPlace ? L10n.ui("地点天气") : L10n.ui("线路起点 · 7 天天气"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(L10n.ui("完成")) { weather.selected = nil } }
        }
    }
}
