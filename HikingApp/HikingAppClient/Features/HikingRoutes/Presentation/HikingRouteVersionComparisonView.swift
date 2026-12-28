import SwiftUI

struct HikingRouteVersionComparisonView: View {
    let api: DestinationAPI
    let route: HikingPublishedRoute
    var other: HikingPublishedRoute?
    var downloaded: HikingDownloadedRoute?

    @State private var loaded: HikingPublishedRoute?
    @State private var errorMessage: String?
    @State private var visible: Visible = .both

    private enum Visible: String, CaseIterable, Identifiable {
        case both = "两版轨迹", earlier = "仅旧版", later = "仅新版"
        var id: Self { self }
    }

    var body: some View {
        List {
            if let other = other ?? loaded {
                let versions = [route, other].sorted { $0.versionNo < $1.versionNo }
                if versions[0].id == versions[1].id, versions[0].versionId != versions[1].versionId {
                    comparison(earlier: versions[0], later: versions[1])
                } else {
                    Label(L10n.ui("没有可对比的线路版本。"), systemImage: "info.circle")
                }
            } else if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle")
                Button(L10n.ui("重新加载版本")) { Task { await load() } }
            } else {
                ProgressView(L10n.ui("正在读取线路版本…"))
            }
        }
        .navigationTitle(L10n.ui("版本对比"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: downloaded?.id.versionID.uuidString ?? route.versionId) { await load() }
    }

    private func comparison(earlier: HikingPublishedRoute, later: HikingPublishedRoute) -> some View {
        Group {
            Section(L10n.ui("轨迹变化")) {
                Picker(L10n.ui("显示轨迹"), selection: $visible) {
                    ForEach(Visible.allCases) { Text(L10n.ui($0.rawValue)).tag($0) }
                }
                .pickerStyle(.segmented)
                if let oldLines = earlier.geometry?.lines, let newLines = later.geometry?.lines,
                   !oldLines.isEmpty, !newLines.isEmpty {
                    HikingRouteTrackDiagram(lines: newLines, comparisonLines: oldLines,
                                            showsPrimary: visible != .earlier, showsComparison: visible != .later)
                        .frame(height: 224)
                        .accessibilityLabel(L10n.ui("线路版本轨迹，旧版橙色虚线，新版蓝色实线"))
                } else {
                    Text(L10n.ui("有版本缺少轨迹，仍可查看下方资料。")).foregroundStyle(.secondary)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) { legend(earlier: earlier, later: later) }
                    VStack(alignment: .leading, spacing: 6) { legend(earlier: earlier, later: later) }
                }
                .font(.caption)
            }
            Section(L10n.ui("线路资料")) {
                metrics(earlier, title: L10n.ui("旧版"))
                metrics(later, title: L10n.ui("新版"))
            }
        }
    }

    @ViewBuilder
    private func legend(earlier: HikingPublishedRoute, later: HikingPublishedRoute) -> some View {
        Label(L10n.ui("第 {1} 版 · 虚线", "\(earlier.versionNo)"), systemImage: "line.3.horizontal.decrease")
            .foregroundStyle(.orange)
        Label(L10n.ui("第 {1} 版 · 实线", "\(later.versionNo)"), systemImage: "minus")
            .foregroundStyle(Color.accentColor)
    }

    private func metrics(_ route: HikingPublishedRoute, title: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(L10n.ui("{1} · 第 {2} 版", "\(title)", "\(route.versionNo)")).font(.headline)
            Text(route.title).foregroundStyle(.secondary)
            LabeledContent(L10n.ui("里程"), value: (route.distanceM / 1_000).formatted(.number.precision(.fractionLength(2))) + " km")
            LabeledContent(L10n.ui("累计爬升"), value: route.ascentM.map { $0.formatted(.number.precision(.fractionLength(0))) + " m" } ?? L10n.ui("未提供"))
            LabeledContent(L10n.ui("预计耗时"), value: route.estimatedDurationS.map { L10n.ui("{1} 分钟", "\($0 / 60)") } ?? L10n.ui("未提供"))
            LabeledContent(L10n.ui("难度"), value: route.difficultyTitle)
            if let waypoints = route.waypoints { LabeledContent(L10n.ui("点位"), value: L10n.ui("{1} 个", "\(waypoints.count)")) }
        }
        .font(.subheadline)
        .padding(.vertical, 6)
    }

    private func load() async {
        guard other == nil else { return }
        errorMessage = nil
        do {
            if let downloaded {
                let content = try await HikingOfflineRouteStore.shared.open(downloaded)
                loaded = content.route
            } else {
                loaded = try await api.routeVersion(routeID: route.id, number: route.versionNo - 1)
            }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }
}
