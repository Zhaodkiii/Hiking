import SwiftUI

enum HomePanelStop: Int, CaseIterable {
    case map, preview, list
}

/// Panel travel measured upward from the collapsed position.
struct HomePanelStops: Equatable {
    let preview: CGFloat
    let list: CGFloat

    init(height: CGFloat, header: CGFloat) {
        list = max(0, height - header)
        preview = max(0, list - height * 0.44)
    }

    func y(_ stop: HomePanelStop) -> CGFloat {
        switch stop {
        case .map: 0
        case .preview: preview
        case .list: list
        }
    }

    func nearest(_ value: CGFloat) -> HomePanelStop {
        if value >= (preview + list) / 2 { return .list }
        return value > preview / 2 ? .preview : .map
    }

    func destination(start: CGFloat, release: CGFloat, projected: CGFloat) -> CGFloat {
        if start < preview && release < preview { return min(preview, y(nearest(projected))) }
        if start > preview && release > preview { return max(preview, y(nearest(projected))) }
        return y(nearest(projected))
    }
}

/// Updated by the list without redrawing the map. Remember the state before
/// tracking because touching a decelerating list can stop it immediately.
final class HomeListMotion {
    var offset: CGFloat = 0
    private var phase: ScrollPhase = .idle
    private var startedAtRest = false

    // A completed bounce can report a small negative offset in its final
    // idle callback. Only positive offsets indicate content above the top.
    var canPull: Bool {
        switch phase {
        case .idle: offset <= 0.5
        case .tracking: startedAtRest
        default: false
        }
    }

    func update(_ next: ScrollPhase, offset: CGFloat) {
        if next == .tracking { startedAtRest = phase == .idle && offset <= 0.5 }
        panelTrace("phase \(next) at \(offset)")
        self.offset = offset
        phase = next
    }
}

struct HomePanelStart {
    enum Origin { case header, content }

    let origin: Origin
    let stop: HomePanelStop
    let canPull: Bool

    func movesPanel(x: CGFloat, y: CGFloat) -> Bool {
        guard abs(y) > abs(x) else { return false }
        return stop != .list || ((origin == .header || canPull) && y > 0)
    }
}

/// Decide once, before the native scroll pan begins. A rejected recognizer
/// cannot take over when the same touch subsequently bounces past the top.
struct HomePanelPan: UIGestureRecognizerRepresentable {
    let start: () -> HomePanelStart
    let move: (CGFloat) -> Void
    let finish: (CGFloat, CGFloat) -> Void

    final class Delegate: NSObject, UIGestureRecognizerDelegate {
        var snapshot: (() -> HomePanelStart)?
        var initial: HomePanelStart?

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            initial = snapshot?()
            return true
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return false }
            let delta = pan.translation(in: nil)
            let direction = delta == .zero ? pan.velocity(in: nil) : delta
            panelTrace("start \(String(describing: initial)) delta \(direction)")
            return initial?.movesPanel(x: direction.x, y: direction.y) == true
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard let scroll = other.view as? UIScrollView else { return false }
            return other === scroll.panGestureRecognizer
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Delegate { Delegate() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        context.coordinator.snapshot = start
        context.coordinator.initial = start()
        pan.delegate = context.coordinator
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.snapshot = start
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let translation = pan.translation(in: nil).y
        switch pan.state {
        case .began, .changed: move(translation)
        case .ended: finish(translation, pan.velocity(in: nil).y)
        case .cancelled, .failed: finish(0, 0)
        default: break
        }
    }
}

extension EnvironmentValues {
    // Height from the top safe area to the moving edge of the drawer.
    @Entry var homeMapVisibleHeight: CGFloat? = nil
}

struct HikingHomePanel<MapContent: View, Header: View, Results: View>: View {
    @Binding var stop: HomePanelStop
    var search: HomeSearchDrawer? = nil
    var hidden = false
    @ViewBuilder let map: (CGFloat) -> MapContent
    @ViewBuilder let header: () -> Header
    @ViewBuilder let results: () -> Results
    @State private var headerHeight: CGFloat = 128
    @State private var hasOpened = false

    var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            let active = search?.session.stop ?? stop
            let measured = search?.session.collapsedHeight ?? headerHeight
            let inset = active == .map ? measured : max(measured, height * 0.56)
            HomePanelSurface(
                stop: $stop, hasOpened: $hasOpened,
                stops: HomePanelStops(height: height, header: measured),
                browseHeight: max(0, height - headerHeight),
                map: map(min(height, inset)),
                header: panelHeader,
                search: search, hidden: hidden,
                results: (hasOpened || stop != .map) ? results() : nil
            )
        }
    }

    private var panelHeader: some View {
        VStack(spacing: 0) {
            Capsule().fill(.tertiary).frame(width: 36, height: 5)
                .frame(maxWidth: .infinity, minHeight: 26)
                .accessibilityElement()
                .accessibilityLabel("线路面板")
                .accessibilityAdjustableAction { direction in
                    if direction == .increment { stop = stop == .map ? .preview : .list }
                    if direction == .decrement { stop = stop == .list ? .preview : .map }
                }
            header()
        }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
    }
}

// Only this lightweight surface observes continuous panel movement. The
// parent builds the map, search controls and lazy list on discrete changes.
private struct HomePanelSurface<MapContent: View, Header: View, Results: View>: View {
    @Binding var stop: HomePanelStop
    @Binding var hasOpened: Bool
    let stops: HomePanelStops
    let browseHeight: CGFloat
    let map: MapContent
    let header: Header
    let search: HomeSearchDrawer?
    let hidden: Bool
    let results: Results?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = HomeListMotion()
    @State private var position = ScrollPosition()
    @State private var drag: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            let active = search?.session.stop ?? stop
            let travel = min(stops.list, max(0, stops.y(active) - (drag ?? 0)))
            let searching = search != nil
            let top = max(0, stops.list - travel)
            ZStack(alignment: .bottom) {
                map
                    .environment(\.homeMapVisibleHeight, top)
                    .frame(width: proxy.size.width, height: height)
                    .accessibilityHidden(top < 1)

                VStack(spacing: 0) {
                    header
                        .contentShape(.rect)
                        .gesture(panelPan(from: .header))
                    ScrollView(.vertical) {
                        results
                            .padding(.bottom, 76)
                    }
                    .scrollBounceBehavior(.always, axes: .vertical)
                    .scrollPosition($position)
                    .onScrollGeometryChange(for: CGFloat.self) { geometry in
                        geometry.contentOffset.y + geometry.contentInsets.top
                    } action: { _, offset in
                        motion.offset = offset
                    }
                    .onScrollPhaseChange { _, phase, context in
                        let geometry = context.geometry
                        motion.update(phase, offset: geometry.contentOffset.y + geometry.contentInsets.top)
                    }
                    .frame(height: browseHeight)
                    .gesture(panelPan(from: .content))
                    .opacity(travel > 0 ? 1 : 0)
                    .accessibilityHidden(travel <= 0)
                }
                // Move the surface as a unit without cross-fading the old rows over the new header.
                .animation(nil, value: stop)
                .frame(width: proxy.size.width, height: height, alignment: .top)
                .contentShape(.rect)
                // Keep the browse list mounted so closing search restores its scroll position.
                .opacity(searching ? 0 : 1)
                .accessibilityHidden(searching)
                .allowsHitTesting(!searching)
                .overlay(alignment: .top) {
                    if let search {
                        HikingHomeSearchView(drawer: search, headerPan: panelPan(from: .header),
                                             contentPan: panelPan(from: .content), travel: travel)
                    }
                }
                .background {
                    let radius = min(28, top)
                    UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius)
                        .fill(Color(uiColor: .systemBackground))
                        .ignoresSafeArea(.container, edges: .bottom)
                }
                .contentShape(.rect)
                .offset(y: hidden ? height + proxy.safeAreaInsets.bottom : top)
                .opacity(hidden ? 0 : 1)
                .allowsHitTesting(!hidden)
                .accessibilityHidden(hidden)
                .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: hidden)
                .animation(reduceMotion ? nil : .snappy, value: searching)
                .animation(reduceMotion || drag != nil ? nil : .snappy, value: active)
                .animation(reduceMotion || drag != nil || searching || stop != .map ? nil : .snappy, value: browseHeight)
                .onChange(of: stop, initial: true) { _, value in
                    if value != .map { hasOpened = true }
                    if value == .map { position.scrollTo(edge: .top) }
                }

                if !hidden && !searching && stop == .list && drag == nil {
                    HikingHomeMapButton { stop = .map }
                }
            }
            .overlay(alignment: .top) {
                Color(uiColor: .systemBackground).frame(height: proxy.safeAreaInsets.top)
                    .offset(y: -proxy.safeAreaInsets.top).opacity(top < 1 ? 1 : 0)
                    .allowsHitTesting(false)
            }
        }
    }

    private func panelPan(from origin: HomePanelStart.Origin) -> HomePanelPan {
        HomePanelPan {
            if let session = search?.session {
                return session.start(from: origin)
            }
            return HomePanelStart(origin: origin, stop: stop, canPull: motion.canPull)
        } move: { translation in
            if origin == .header, search?.session.focused == true { search?.session.focused = false }
            let value = stops.y(search?.session.stop ?? stop) - translation
            drag = translation
            if search == nil && value > 0 && !hasOpened { hasOpened = true }
        } finish: { translation, velocity in
            let start = stops.y(search?.session.stop ?? stop)
            let release = min(stops.list, max(0, start - translation))
            let target = stops.destination(start: start, release: release, projected: release - velocity * 0.18)
            panelTrace("end \(search?.session.stop ?? stop) dy \(translation) v \(velocity) to \(stops.nearest(target))")
            withAnimation(reduceMotion ? nil : .snappy) {
                drag = nil
                if let session = search?.session {
                    session.stop = stops.nearest(target)
                } else {
                    stop = stops.nearest(target)
                }
            }
        }
    }
}

private func panelTrace(_ message: @autoclosure () -> String) {
    #if DEBUG
    if ProcessInfo.processInfo.environment["HOME_PAN_TRACE"] == "1" { print("HOME_PAN", message()) }
    #endif
}
