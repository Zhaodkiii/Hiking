import MapKit
import SwiftUI

/// A nil selection represents the whole destination, distinct from the scroll view's
/// transient nil position while UIKit installs or removes a scroll target.
struct HikingLiveRouteCards: View {
    let routes: [HikingPublishedRoute]
    @Binding var selectedID: String?
    let onOpen: (HikingPublishedRoute) -> Void
    var destination: HikingDestination? = nil
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingList = false
    @State private var position: String?
    @State private var isScrolling = false
    @State private var userScroll = false
    @State private var publishedTarget: String?

    private func publish(_ id: String) {
        guard id != target, id == overview || routes.contains(where: { $0.versionId == id }) else { return }
        publishedTarget = id
        selectedID = id == overview ? nil : id
    }

    private func centeredID(_ geometry: ScrollGeometry, stride: CGFloat) -> String {
        let offset = geometry.contentOffset.x + geometry.contentInsets.leading
        let index = LiveCardPaging.centeredIndex(offset: offset, stride: stride, last: routes.count)
        return index == 0 ? overview : routes[index - 1].versionId
    }

    private let overview = "live-map-overview"
    private var target: String { selectedID ?? overview }

    private var page: Int {
        selectedID.flatMap { id in routes.firstIndex { $0.versionId == id } }.map { $0 + 1 } ?? 0
    }

    var body: some View {
        GeometryReader { proxy in
            let width = min(460, max(1, proxy.size.width - (routes.isEmpty ? 32 : 54)))
            let inset = max(16, (proxy.size.width - width) / 2)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 10) {
                    summary.frame(width: width).id(overview)
                    ForEach(Array(routes.enumerated()), id: \.element.versionId) { index, route in
                        card(route, index: index)
                            .frame(width: width)
                            .id(route.versionId)
                            .accessibilityAddTraits(selectedID == route.versionId ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction { activate(route) }
                            .accessibilityIdentifier("live.route.\(index)")
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, inset, for: .scrollContent)
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(LiveCardPaging(current: page, last: routes.count, stride: width + 10))
            .scrollPosition(id: $position, anchor: .center)
            .scrollDisabled(routes.isEmpty)
            // Recognize a single tap at the viewport, not on each moving
            // button. A drag in either axis fails the native tap recognizer.
            .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                guard !isScrolling, !userScroll else { return }
                let delta = tap.location.x < inset ? -1 : tap.location.x > inset + width ? 1 : 0
                let index = page + delta
                if index == 0 {
                    if page == 0 && !routes.isEmpty { showingList = true }
                    else { selectedID = nil }
                }
                else if routes.indices.contains(index - 1) { activate(routes[index - 1]) }
            })
            .onScrollPhaseChange { _, phase, context in
                isScrolling = phase != .idle && phase != .tracking
                if phase == .interacting { userScroll = true }
                // Keep the map fixed during tracking, dragging and interrupted deceleration.
                guard userScroll, phase == .idle else { return }
                userScroll = false
                publish(centeredID(context.geometry, stride: width + 10))
            }
            .onChange(of: target, initial: true) { previous, next in
                // Never drive the scroll position back from a selection produced by this scroll.
                defer { publishedTarget = nil }
                guard publishedTarget != next, !userScroll, position != next else { return }
                withAnimation(previous == next || reduceMotion ? nil : .snappy) { position = next }
            }
            .onChange(of: routes.map(\.versionId)) {
                if let selectedID, !routes.contains(where: { $0.versionId == selectedID }) {
                    self.selectedID = nil
                } else if !isScrolling && !userScroll {
                    position = target
                }
            }
            .sensoryFeedback(.selection, trigger: selectedID)
        }
        .frame(height: 116)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityIdentifier("live.routes")
        .overlay(alignment: .top) {
            if !routes.isEmpty {
                Button {
                    showingList = true
                } label: {
                    Capsule().fill(.secondary.opacity(0.45)).frame(width: 36, height: 5)
                        .frame(width: 76, height: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .offset(y: -11)
                .accessibilityLabel(L10n.ui("线路列表"))
                .accessibilityIdentifier("live.expandRoutes")
            }
        }
        .simultaneousGesture(DragGesture(minimumDistance: 16).onEnded { gesture in
            let delta = gesture.translation
            guard !routes.isEmpty, -delta.height > 34, -delta.height > abs(delta.width) * 1.5 else { return }
            showingList = true
        })
        .sheet(isPresented: $showingList) {
            routeList
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationContentInteraction(.scrolls)
        }
    }

    private var routeList: some View {
        VStack(spacing: 0) {
            HStack {
                if let destination {
                    Text(destination.name).font(.title2.bold()).lineLimit(1)
                    HikingDestinationDetailBookmark(api: runtime.destinationAPI, destination: destination)
                        .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                }
                Spacer()
                Button(L10n.ui("关闭"), systemImage: "xmark") { showingList = false }
                    .labelStyle(.iconOnly).buttonStyle(.glass).buttonBorderShape(.circle)
            }
            .padding(.horizontal).padding(.top, 16)
            List {
                Button {
                    selectedID = nil
                    showingList = false
                } label: {
                    HStack {
                        Label(L10n.ui("全部线路"), systemImage: "map")
                        Text(L10n.ui("{1} 条线路", "\(routes.count)")).foregroundStyle(.secondary)
                        Spacer()
                        if selectedID == nil { Image(systemName: "checkmark") }
                    }.frame(minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain).foregroundStyle(Color.outingGreen)
                .accessibilityIdentifier("live.list.overview")
                ForEach(Array(routes.enumerated()), id: \.element.versionId) { index, route in
                    HStack {
                        Button {
                            selectedID = route.versionId
                            showingList = false
                        } label: {
                            HStack {
                                HikingHomeRouteRow(route: route, index: index)
                                if selectedID == route.versionId {
                                    Image(systemName: "checkmark").foregroundStyle(Color.outingGreen)
                                }
                            }.contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("live.list.route.\(index)")
                        HikingRouteFavoriteButton(api: runtime.destinationAPI, routeID: route.id)
                            .buttonStyle(.borderless).controlSize(.large)
                    }
                }
            }.listStyle(.plain)
        }
        .tint(Color.outingGreen)
    }

    private func activate(_ route: HikingPublishedRoute) {
        if selectedID == route.versionId { onOpen(route) }
        else { selectedID = route.versionId }
    }

    private var summary: some View {
        HStack(spacing: 14) {
            Image(systemName: routes.isEmpty ? "map" : "point.bottomleft.forward.to.point.topright.scurvepath.fill")
                .font(.largeTitle).foregroundStyle(Color.outingGreen)
                .frame(width: 80, height: 84)
                .background(Color(red: 0.86, green: 0.94, blue: 0.85), in: .rect(cornerRadius: 16))
            VStack(alignment: .leading, spacing: 6) {
                Text(routes.isEmpty ? L10n.ui("暂无公开线路") : L10n.ui("全部线路")).font(.title3.bold())
                Text(routes.isEmpty ? L10n.ui("仍可浏览地图") : L10n.ui("{1} 条线路", "\(routes.count)"))
                    .font(.subheadline).foregroundStyle(.secondary)
                if !routes.isEmpty {
                    Label(L10n.ui("横滑选择线路"), systemImage: "hand.draw").font(.caption.weight(.medium))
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
                        Text(L10n.ui("示意线路")).font(.caption).foregroundStyle(.secondary)
                    } else if route.coverage != "complete" {
                        Text(L10n.ui("部分线路")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Text("\(index + 1) / \(routes.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }.lineLimit(1).minimumScaleFactor(0.70)
        }
        .liveCardSurface()
        .accessibilityElement(children: .combine)
        .accessibilityHint(L10n.ui("打开线路详情"))
    }

    @ViewBuilder private func cover(_ route: HikingPublishedRoute, index: Int) -> some View {
        if let id = route.photos?.first?.thumbnailFileId ?? route.waypoints?.lazy.compactMap({ $0.photos.first?.thumbnailFileId }).first {
            HikingRoutePublicThumbnail(api: runtime.destinationAPI, route: route, fileID: id,
                                       width: 84, height: 88, showsLoadingStatus: false)
                .background { thumbnail(route, index: index) }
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
        LiveTrackPreview(route: route, index: index)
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

struct LiveCardPaging: ScrollTargetBehavior {
    let current: Int
    let last: Int
    let stride: CGFloat

    // Use the system's projected destination, not the last selected card, for long flings.
    nonisolated func snapIndex(projected: CGFloat) -> Int {
        guard stride > 0, projected.isFinite, last > 0 else { return 0 }
        let delta = projected / stride - CGFloat(current)
        if abs(delta) < 1 {
            guard abs(delta) >= 0.36 else { return current }
            return min(last, max(0, current + (delta > 0 ? 1 : -1)))
        }
        return Self.centeredIndex(offset: projected, stride: stride, last: last)
    }

    nonisolated func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard stride > 0 else { return }
        target.rect.origin.x = CGFloat(snapIndex(projected: target.rect.minX)) * stride
    }

    nonisolated static func centeredIndex(offset: CGFloat, stride: CGFloat, last: Int) -> Int {
        guard stride > 0, offset.isFinite, last > 0 else { return 0 }
        return Int(min(CGFloat(last), max(0, (offset / stride).rounded())))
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

/// Use a static snapshot, never another scrollable map in a paging cell.
private struct LiveTrackPreview: View {
    let route: HikingPublishedRoute
    let index: Int
    @State private var image: UIImage?
    @Environment(\.colorScheme) private var scheme
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 40
        return cache
    }()
    private let size = CGSize(width: 84, height: 88)

    var body: some View {
        let key = "\(route.versionId)-\(index)-\(scheme)-\(route.geometry != nil)"
        let color = HikingTrailPalette.color(at: index)
        Group {
            if let image { Image(uiImage: image).resizable() }
            else { HikingTrailThumbnail(geometry: route.geometry, color: color, size: size) }
        }
        .task(id: key) {
            image = Self.cache.object(forKey: key as NSString)
            guard image == nil, let geometry = route.geometry else { return }
            let lines = HikingCoordinates.project(geometry.lines)
            let rect = lines.joined().reduce(MKMapRect.null) {
                $0.union(.init(origin: MKMapPoint($1), size: .init(width: 1, height: 1)))
            }
            guard !rect.isNull else { return }
            let side = max(100, max(rect.width, rect.height) * 1.4)
            let options = MKMapSnapshotter.Options()
            options.size = size
            options.mapRect = .init(x: rect.midX - side/2, y: rect.midY - side/2, width: side, height: side)
            options.traitCollection = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
            options.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
            let snapshotter = MKMapSnapshotter(options: options)
            defer { snapshotter.cancel() }
            guard let snapshot = try? await snapshotter.start(), !Task.isCancelled else { return }
            let rendered = UIGraphicsImageRenderer(size: size).image { _ in
                snapshot.image.draw(in: CGRect(origin: .zero, size: size))
                let path = UIBezierPath()
                path.lineJoinStyle = .round
                path.lineCapStyle = .round
                for line in lines {
                    guard let start = line.first else { continue }
                    path.move(to: snapshot.point(for: start))
                    for point in line.dropFirst() { path.addLine(to: snapshot.point(for: point)) }
                }
                UIColor.white.setStroke()
                path.lineWidth = 4
                path.stroke()
                UIColor(color).setStroke()
                path.lineWidth = 2.4
                path.stroke()
            }
            Self.cache.setObject(rendered, forKey: key as NSString)
            image = rendered
        }
    }
}
