import SwiftUI
import UIKit

enum HikingDiscoveryStyle {
    static let paper = Color(uiColor: UIColor { @Sendable traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.075, green: 0.105, blue: 0.086, alpha: 1)
            : UIColor(red: 0.972, green: 0.958, blue: 0.923, alpha: 1)
    })
    static let card = Color(uiColor: UIColor { @Sendable traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.122, green: 0.165, blue: 0.136, alpha: 1)
            : UIColor(red: 1.0, green: 0.992, blue: 0.966, alpha: 1)
    })
    static let forest = Color(uiColor: UIColor { @Sendable traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.74, green: 0.86, blue: 0.76, alpha: 1)
            : UIColor(red: 0.12, green: 0.28, blue: 0.19, alpha: 1)
    })
    static let action = Color(red: 0.12, green: 0.28, blue: 0.19)
    static let muted = Color(uiColor: UIColor { @Sendable traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.19, green: 0.26, blue: 0.21, alpha: 1)
            : UIColor(red: 0.902, green: 0.932, blue: 0.884, alpha: 1)
    })
}

struct HikingDiscoveryDestinationRow: View {
    let destination: HikingDestination
    let region: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "mountain.2")
                .font(.title3.weight(.medium))
                .foregroundStyle(HikingDiscoveryStyle.forest)
                .frame(width: 46, height: 46)
                .background(HikingDiscoveryStyle.muted, in: .rect(cornerRadius: 13))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(destination.name).font(.headline)
                Text("\(region) · \(destination.publishedRouteCount) 条线路")
                    .font(.subheadline).foregroundStyle(.secondary)
                if let summary = destination.summary, !summary.isEmpty {
                    Text(summary).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

struct HikingDiscoveryRouteFilters: Equatable {
    var difficulty = ""
    var distance = 0
    var duration = 0
    var ascent = 0

    var count: Int {
        [!difficulty.isEmpty, distance > 0, duration > 0, ascent > 0].filter { $0 }.count
    }

    var summary: String {
        var labels: [String] = []
        if let difficulty = HikingRouteDifficulty(rawValue: difficulty) { labels.append(difficulty.title) }
        if distance > 0 { labels.append("≤ \(distance / 1000) km") }
        if ascent > 0 { labels.append("↑ ≤ \(ascent) m") }
        if duration > 0 { labels.append("≤ \(duration / 3600) 小时") }
        return labels.isEmpty ? "全部难度与距离" : labels.joined(separator: " · ")
    }
}

struct HikingDiscoveryFilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: HikingDiscoveryRouteFilters
    let apply: (HikingDiscoveryRouteFilters) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("线路条件") {
                    Picker("难度", selection: $draft.difficulty) {
                        Text("全部难度").tag("")
                        ForEach(HikingRouteDifficulty.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    Picker("最长距离", selection: $draft.distance) {
                        Text("不限").tag(0)
                        ForEach([5, 10, 15, 25], id: \.self) { Text("\($0) km").tag($0 * 1000) }
                    }
                    Picker("最多爬升", selection: $draft.ascent) {
                        Text("不限").tag(0)
                        ForEach([300, 600, 1000, 1500], id: \.self) { Text("\($0) m").tag($0) }
                    }
                    Picker("最长用时", selection: $draft.duration) {
                        Text("不限").tag(0)
                        ForEach([2, 4, 6, 8], id: \.self) { Text("\($0) 小时").tag($0 * 3600) }
                    }
                }
                Button("重置筛选") { draft = HikingDiscoveryRouteFilters() }.disabled(draft.count == 0)
            }
            .scrollContentBackground(.hidden)
            .background(HikingDiscoveryStyle.paper)
            .navigationTitle("筛选线路")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") { apply(draft); dismiss() }.fontWeight(.semibold)
                }
            }
        }
        .tint(HikingDiscoveryStyle.forest)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct HikingDiscoveryMetricGrid: View {
    let route: HikingPublishedRoute

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 8)], spacing: 8) {
            metric("距离", String(format: "%.1f km", route.distanceM / 1000), icon: "point.topleft.down.to.point.bottomright.curvepath")
            metric("累计爬升", route.ascentM.map { "\(Int($0.rounded())) m" } ?? "—", icon: "arrow.up.right")
            metric("预计用时", duration, icon: "clock")
        }
    }

    private var duration: String {
        guard let seconds = route.estimatedDurationS else { return "—" }
        return Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }

    private func metric(_ label: String, _ value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Image(systemName: icon).font(.subheadline).foregroundStyle(HikingDiscoveryStyle.forest)
                .accessibilityHidden(true)
            Text(value).font(.headline.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
        .padding(.horizontal, 12)
        .background(HikingDiscoveryStyle.muted, in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}
