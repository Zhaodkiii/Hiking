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

    func destination(start: CGFloat, release: CGFloat, projected: CGFloat, velocity: CGFloat = 0) -> CGFloat {
        // A deliberate flick can cross the middle stop, but a tiny pull at
        // the end of a long list scroll should not collapse the whole panel.
        if velocity >= 1_400, start - release >= 24 { return 0 }
        if velocity <= -1_400, release - start >= 24 { return list }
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
    var displayedTravel: CGFloat?
    weak var scrollView: UIScrollView?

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

/// Locate only the browse list, never a horizontal carousel in a result row.
/// Keep the native scroll delegate and deceleration. The panel owns top overscroll.
private struct HomeListAnchor: UIViewRepresentable {
    let motion: HomeListMotion

    final class Anchor: UIView {
        weak var motion: HomeListMotion?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var ancestor = superview
            while let view = ancestor {
                if let scroll = view as? UIScrollView {
                    motion?.scrollView = scroll
                    scroll.bouncesVertically = false
                    break
                }
                ancestor = view.superview
            }
        }
    }

    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.motion = motion
        anchor.isUserInteractionEnabled = false
        return anchor
    }

    func updateUIView(_ view: Anchor, context: Context) {}
}

/// Measure in window coordinates so moving the panel does not change the
/// distance travelled by the finger. Only the portion past the top is ours.
struct HomeListHandoff {
    let initialOffset: CGFloat
    private(set) var tookOver = false

    mutating func translation(_ distance: CGFloat) -> CGFloat? {
        let remaining = distance - max(0, initialOffset)
        guard tookOver || remaining > 0 else { return nil }
        tookOver = true
        return remaining
    }
}

struct HomePanelPan: UIGestureRecognizerRepresentable {
    var list: HomeListMotion?
    let start: () -> HomePanelStart
    let move: (CGFloat) -> Void
    let finish: (CGFloat, CGFloat) -> Void

    final class Delegate: NSObject, UIGestureRecognizerDelegate {
        var snapshot: (() -> HomePanelStart)?
        var initial: HomePanelStart?
        weak var list: HomeListMotion?
        weak var observedScroll: UIScrollView?
        var handoff: HomeListHandoff?

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            initial = snapshot?()
            observedScroll = nil
            handoff = nil
            if initial?.stop == .list, let scroll = list?.scrollView {
                let inset = scroll.adjustedContentInset
                if scroll.contentSize.height + inset.top + inset.bottom > scroll.bounds.height {
                    observedScroll = scroll
                    handoff = HomeListHandoff(initialOffset: scroll.contentOffset.y + inset.top)
                }
            }
            return true
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return false }
            let delta = pan.translation(in: nil)
            let direction = delta == .zero ? pan.velocity(in: nil) : delta
            if handoff != nil { return abs(direction.y) > abs(direction.x) }
            return initial?.movesPanel(x: direction.x, y: direction.y) == true
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            other === observedScroll?.panGestureRecognizer
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard let scroll = other.view as? UIScrollView, scroll !== observedScroll else { return false }
            return other === scroll.panGestureRecognizer
        }

        func panelTranslation(_ distance: CGFloat) -> CGFloat? {
            guard handoff != nil else { return distance }
            let wasScrolling = handoff?.tookOver == false
            guard let remainder = handoff?.translation(distance) else { return nil }
            if wasScrolling, let scroll = observedScroll {
                // End just this native pan. Otherwise reversing direction would
                // move both the rows and the drawer before it reaches full height.
                let pan = scroll.panGestureRecognizer
                pan.isEnabled = false
                pan.isEnabled = true
                scroll.stopScrollingAndZooming()
                scroll.contentOffset.y = -scroll.adjustedContentInset.top
                list?.offset = 0
            }
            return remainder
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Delegate { Delegate() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        context.coordinator.list = list
        context.coordinator.snapshot = start
        context.coordinator.initial = start()
        pan.delegate = context.coordinator
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.list = list
        context.coordinator.snapshot = start
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let translation = pan.translation(in: nil).y
        switch pan.state {
        case .began, .changed:
            if let distance = context.coordinator.panelTranslation(translation) { move(distance) }
        case .ended:
            if let distance = context.coordinator.panelTranslation(translation) {
                move(distance)
                finish(distance, pan.velocity(in: nil).y)
            }
        case .cancelled, .failed: finish(translation, 0)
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
    var routePreview = false
    var browsingChanged: (Bool) -> Void = { _ in }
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
                search: search, hidden: hidden, routePreview: routePreview, browsingChanged: browsingChanged,
                results: (hasOpened || stop != .map) ? results() : nil
            )
        }
    }

    private var panelHeader: some View {
        VStack(spacing: 0) {
            Capsule().fill(.tertiary).frame(width: 36, height: 5)
                .frame(maxWidth: .infinity, minHeight: 26)
                .accessibilityElement()
                .accessibilityLabel(L10n.ui("线路面板"))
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

struct HomePanelDrag {
    let start: CGFloat
    let initialOffset: CGFloat
    let scrolls: Bool

    func resolve(translation: CGFloat, limit: CGFloat) -> (travel: CGFloat, offset: CGFloat) {
        // Undo resistance when taking over a spring below the collapsed edge.
        let raw = (start < 0 ? start / 0.4 : start) - translation
        // Spend the drag on opening the drawer first, then scroll the remaining distance.
        let offset = initialOffset + (scrolls ? max(0, raw - limit) : 0)
        let travel = raw < 0 ? -min(52, -raw * 0.4) : min(limit, raw)
        return (travel, offset)
    }

    static func springVelocity(speed: CGFloat, remaining: CGFloat) -> CGFloat {
        guard abs(remaining) > 1 else { return 0 }
        return max(-4, min(4, speed / remaining))
    }
}

/// Sample the interpolated value without publishing another state change.
/// The map and the drawer use the same frame, including during interrupted springs.
private struct HomePanelPresentation<Content: View>: View, Animatable {
    var travel: CGFloat
    let motion: HomeListMotion
    @ViewBuilder let content: (CGFloat) -> Content

    nonisolated var animatableData: CGFloat {
        get { travel }
        set { travel = newValue }
    }

    var body: some View {
        let _ = motion.displayedTravel = travel
        content(travel)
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
    let routePreview: Bool
    let browsingChanged: (Bool) -> Void
    let results: Results?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = HomeListMotion()
    @State private var position = ScrollPosition()
    @State private var drag: CGFloat?
    @State private var gesture: HomePanelDrag?
    @State private var scrolling = false

    var body: some View {
        GeometryReader { proxy in
            let active = search?.session.stop ?? stop
            HomePanelPresentation(travel: drag ?? stops.y(active), motion: motion) { travel in
                surface(proxy, travel: min(stops.list, travel))
            }
            .transaction(value: active) { transaction in
                if reduceMotion { transaction.animation = nil }
                else if transaction.animation == nil && drag == nil { transaction.animation = .snappy }
            }
            .animation(reduceMotion || drag != nil || search != nil || stop != .map ? nil : .snappy, value: browseHeight)
            .onChange(of: search != nil) { resetDrag() }
            .onChange(of: hidden) { resetDrag() }
            .onChange(of: !hidden && search == nil && (drag != nil || scrolling)) { _, busy in
                browsingChanged(busy)
            }
            .onDisappear { browsingChanged(false) }
        }
    }

    private func surface(_ proxy: GeometryProxy, travel: CGFloat) -> some View {
        let height = proxy.size.height
        let searching = search != nil
        let top = max(0, stops.list - travel)
        return ZStack(alignment: .bottom) {
            map
                .environment(\.homeMapVisibleHeight, hidden ? height : top)
                .frame(width: proxy.size.width, height: height)
                .accessibilityHidden(!hidden && top < 1)

            VStack(spacing: 0) {
                header
                    .contentShape(.rect)
                    .gesture(panelPan(from: .header))
                ScrollView(.vertical) {
                    results
                        .environment(\.homeStatsViewport, proxy.frame(in: .global))
                        .padding(.bottom, 76)
                        .background { HomeListAnchor(motion: motion) }
                }
                .scrollPosition($position)
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentOffset.y + geometry.contentInsets.top
                } action: { _, offset in
                    motion.offset = offset
                }
                .onScrollPhaseChange { _, phase in
                    scrolling = phase == .interacting || phase == .decelerating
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
                    .fill(routePreview ? HikingDiscoveryStyle.card : Color(uiColor: .systemBackground))
                    .ignoresSafeArea(.container, edges: .bottom)
            }
            .contentShape(.rect)
            .offset(y: hidden ? height + proxy.safeAreaInsets.bottom : top)
            .opacity(hidden ? 0 : 1)
            .allowsHitTesting(!hidden)
            .accessibilityHidden(hidden)
            .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: hidden)
            .animation(reduceMotion ? nil : .snappy, value: searching)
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
                .offset(y: -proxy.safeAreaInsets.top).opacity(!hidden && top < 1 ? 1 : 0)
                .allowsHitTesting(false)
        }
    }

    private func resetDrag() {
        gesture = nil
        drag = nil
    }

    private func settle(from start: CGFloat, velocity: CGFloat) {
        let release = drag ?? start
        let target = stops.destination(start: start, release: release, projected: release - velocity * 0.18,
                                       velocity: velocity)
        let speed = HomePanelDrag.springVelocity(speed: -velocity, remaining: target - release)
        let spring = Animation.interpolatingSpring(mass: 1, stiffness: 340, damping: 34, initialVelocity: speed)
        withAnimation(reduceMotion ? nil : spring) {
            resetDrag()
            if let session = search?.session {
                session.stop = stops.nearest(target)
            } else {
                stop = stops.nearest(target)
            }
        }
    }

    private func panelPan(from origin: HomePanelStart.Origin) -> HomePanelPan {
        HomePanelPan(list: search == nil && origin == .content ? motion : nil) {
            if let session = search?.session { return session.start(from: origin) }
            let moving = abs((motion.displayedTravel ?? stops.y(stop)) - stops.y(stop)) > 1
            return HomePanelStart(origin: origin, stop: moving ? .preview : stop, canPull: motion.offset <= 0.5)
        } move: { translation in
            if origin == .header, search?.session.focused == true { search?.session.focused = false }
            let active = search?.session.stop ?? stop
            let current = gesture ?? HomePanelDrag(
                start: motion.displayedTravel ?? stops.y(active),
                initialOffset: max(0, motion.offset),
                scrolls: search == nil && origin == .content
            )
            if gesture == nil {
                if search == nil { motion.scrollView?.stopScrollingAndZooming() }
                gesture = current
            }
            let value = current.resolve(translation: translation, limit: stops.list)
            if current.scrolls && (value.offset > current.initialOffset || drag == stops.list) {
                if let scroll = motion.scrollView {
                    let inset = scroll.adjustedContentInset
                    let bottom = scroll.contentSize.height + inset.bottom - scroll.bounds.height
                    scroll.contentOffset.y = max(-inset.top, min(bottom, value.offset - inset.top))
                } else {
                    position.scrollTo(y: value.offset)
                }
            }
            drag = value.travel
            if search == nil && value.travel > 0 && !hasOpened { hasOpened = true }
        } finish: { translation, velocity in
            guard let gesture else { return }
            let release = gesture.resolve(translation: translation, limit: stops.list)
            settle(from: gesture.start, velocity: velocity)
            // This pan started on the drawer, so UIScrollView has no release velocity.
            if gesture.scrolls, release.travel >= stops.list, velocity < -80, !reduceMotion {
                withAnimation(.timingCurve(0.2, 0.6, 0.4, 1, duration: 0.42)) {
                    position.scrollTo(y: release.offset - velocity * 0.14)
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
