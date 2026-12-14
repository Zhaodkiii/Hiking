import SwiftUI

/// A nil selection represents the whole destination, distinct from the scroll view's
/// transient nil position while UIKit installs or removes a scroll target.
struct HikingLiveRouteCards: View {
    let routes: [HikingPublishedRoute]
    @Binding var selectedID: String?
    let peopleCount: Int?
    let onOpen: (HikingPublishedRoute) -> Void
    var destination: HikingDestination? = nil
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position: String?
    @State private var isScrolling = false

    private let overview = "live-map-overview"
    private var target: String { selectedID ?? overview }

    var body: some View {
        GeometryReader { proxy in
            let width = min(460, max(1, proxy.size.width - (routes.isEmpty ? 32 : 54)))
            let inset = max(16, (proxy.size.width - width) / 2)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 10) {
                    summary.frame(width: width).id(overview)
                    ForEach(Array(routes.enumerated()), id: \.element.versionId) { index, route in
                        Button {
                            if selectedID == route.versionId { onOpen(route) }
                            else { selectedID = route.versionId }
                        } label: {
                            card(route, index: index)
                        }
                        .buttonStyle(.plain)
                        .frame(width: width)
                        .id(route.versionId)
                        .accessibilityIdentifier("live.route.\(index)")
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, inset, for: .scrollContent)
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne, anchor: .center))
            .scrollPosition(id: $position, anchor: .center)
            .scrollDisabled(routes.isEmpty)
            .onScrollPhaseChange { _, phase in
                isScrolling = phase != .idle
                guard phase == .idle, let position, position != target else { return }
                if position == overview { selectedID = nil }
                else if routes.contains(where: { $0.versionId == position }) { selectedID = position }
            }
            .onChange(of: target, initial: true) { previous, next in
                guard position != next else { return }
                withAnimation(previous == next || reduceMotion ? nil : .snappy) { position = next }
            }
            .onChange(of: routes.map(\.versionId)) {
                if let selectedID, !routes.contains(where: { $0.versionId == selectedID }) {
                    self.selectedID = nil
                } else if !isScrolling {
                    position = target
                }
            }
            .sensoryFeedback(.selection, trigger: selectedID)
        }
        .frame(height: 116)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityIdentifier("live.routes")
    }

    private var summary: some View {
        HStack(spacing: 14) {
            Image(systemName: routes.isEmpty ? "map" : "point.bottomleft.forward.to.point.topright.scurvepath.fill")
                .font(.largeTitle).foregroundStyle(Color.outingGreen)
                .frame(width: 80, height: 84)
                .background(Color(red: 0.86, green: 0.94, blue: 0.85), in: .rect(cornerRadius: 16))
            VStack(alignment: .leading, spacing: 6) {
                Text(routes.isEmpty ? "暂无公开线路" : "全部线路").font(.title3.bold())
                Text(routes.isEmpty ? "仍可浏览地图" : "\(routes.count) 条线路" + (peopleCount.map { " · \($0) 人共享位置" } ?? ""))
                    .font(.subheadline).foregroundStyle(.secondary)
                if !routes.isEmpty {
                    Label("横滑选择线路", systemImage: "hand.draw").font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }.lineLimit(1).minimumScaleFactor(0.75)
            Spacer(minLength: 0)
        }
        .liveCardSurface()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("live.overview")
    }

    private func card(_ route: HikingPublishedRoute, index: Int) -> some View {
        HStack(spacing: 12) {
            cover(route, index: index)
                .frame(width: 84, height: 88)
                .clipShape(.rect(cornerRadius: 14))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(route.title).font(.headline)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                }
                Text(metrics(route)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Text(route.difficultyTitle)
                        .font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 3)
                        .foregroundStyle(.white).background(Color.outingGreen, in: .capsule)
                    if route.demo == true {
                        Text("示意线路").font(.caption).foregroundStyle(.secondary)
                    } else if route.coverage != "complete" {
                        Text("部分线路").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Text("\(index + 1) / \(routes.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }.lineLimit(1).minimumScaleFactor(0.70)
        }
        .liveCardSurface()
        .accessibilityElement(children: .combine)
        .accessibilityHint("打开线路详情")
    }

    @ViewBuilder private func cover(_ route: HikingPublishedRoute, index: Int) -> some View {
        if let id = route.photos?.first?.thumbnailFileId {
            HikingRoutePublicThumbnail(api: runtime.destinationAPI, route: route, fileID: id,
                                       width: 84, height: 88, showsLoadingStatus: false)
        } else if let guide = destination?.guide,
                  let url = (guide.sights.filter { $0.routeIds.contains(route.id) }.compactMap(\.photoUrl)
                             + Array(guide.photos.dropFirst(index)) + guide.photos)
                    .compactMap({ URL(string: $0) }).first(where: { $0.scheme == "https" }) {
            DestinationPhotoImage(url: url) { phase in
                if let image = phase.image { image.resizable().scaledToFill() }
                else { thumbnail(route, index: index) }
            }
        } else { thumbnail(route, index: index) }
    }

    private func thumbnail(_ route: HikingPublishedRoute, index: Int) -> some View {
        HikingTrailThumbnail(geometry: route.geometry, color: HikingTrailPalette.color(at: index),
                             size: .init(width: 84, height: 88))
    }

    private func metrics(_ route: HikingPublishedRoute) -> String {
        let distance = String(format: "%.1f km", route.distanceM / 1000)
        let ascent = route.ascentM.map { "↑\(Int($0.rounded())) m" }
        let duration = route.estimatedDurationS.map {
            Duration.seconds($0).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 2))
        }
        return [duration, distance, ascent].compactMap { $0 }.joined(separator: " · ")
    }
}

private extension View {
    func liveCardSurface() -> some View {
        padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 108, maxHeight: 108)
            .background(Color(uiColor: .systemBackground).opacity(0.96), in: .rect(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(.primary.opacity(0.07), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
            .contentShape(.rect)
    }
}
