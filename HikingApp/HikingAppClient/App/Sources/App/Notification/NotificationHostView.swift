import Combine
import SwiftUI
import UIKit

/// Attach once to the scene that actually contains this view, including when its
/// SwiftUI hierarchy is covered by a native sheet or a full-screen controller.
struct NotificationHostView<Content: View>: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let store: NotificationStore
    @State private var reservedTop: CGFloat = 0
    let content: Content

    init(store: NotificationStore, @ViewBuilder content: () -> Content) {
        self.store = store
        self.content = content()
    }

    var body: some View {
        content
            .onPreferenceChange(FeedbackTopBoundary.self) { reservedTop = $0 }
            .background {
                FeedbackSurface(store: store, resolving: NoticeHub.shared.current?.resolving == true,
                                active: phase == .active, voiceOver: voiceOver, reservedTop: reservedTop)
            }
            .onChange(of: phase, initial: true) { _, phase in
                if phase == .background { store.enterBackground() }
                else { store.setSceneActive(phase == .active) }
            }
            .onChange(of: voiceOver, initial: true) { _, value in store.setVoiceOverEnabled(value) }
    }
}

private struct FeedbackSurface: UIViewRepresentable {
    let store: NotificationStore
    let resolving: Bool
    let active: Bool
    let voiceOver: Bool
    let reservedTop: CGFloat

    func makeUIView(context: Context) -> FeedbackAnchor { FeedbackAnchor() }

    func updateUIView(_ view: FeedbackAnchor, context: Context) {
        view.configure(store: store, resolving: resolving, active: active, voiceOver: voiceOver, reservedTop: reservedTop)
    }

    static func dismantleUIView(_ view: FeedbackAnchor, coordinator: ()) { view.detach() }
}

/// Never make this window key. All points outside the interactive card, including
/// the entire surface of a passive toast, must reach the underlying controller.
final class FeedbackWindow: UIWindow {
    weak var target: UIView?
    override var canBecomeKey: Bool { false }
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, let target, target.isUserInteractionEnabled,
              target.bounds.contains(target.convert(point, from: self)) else { return nil }
        return super.hitTest(point, with: event)
    }
}

private final class FeedbackAnchor: UIView {
    private weak var source: UIWindow?
    private weak var store: NotificationStore?
    private var messages: AnyCancellable?
    private var sceneEvents: AnyCancellable?
    private var surface: FeedbackWindow?
    private var card: UIHostingController<FeedbackCard>?
    private weak var alert: UIAlertController?
    private var displayedID: UUID?
    private var resolving = false
    private var active = false
    private var voiceOver = false
    private var installedCheck = false
    private struct Measurement: Equatable {
        let width: CGFloat
        let heightLimit: CGFloat
        let textSize: UIContentSizeCategory
    }
    private var measured: Measurement?
    private var measuredSize: CGSize = .zero
    private var reservedTop: CGFloat = 0
    private var refresh: Task<Void, Never>?
    private var monitor: Task<Void, Never>?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // Full-screen presentations can temporarily detach the source view.
        guard let window else { return }
        if source !== window {
            removeSurface()
            source = window
            // Even when UIKit suspends the covered SwiftUI view, remove transient
            // information before the system captures the application switcher.
            if let scene = window.windowScene {
                let events = NotificationCenter.default
                sceneEvents = Publishers.Merge3(
                    events.publisher(for: UIScene.willDeactivateNotification, object: scene),
                    events.publisher(for: UIScene.didEnterBackgroundNotification, object: scene),
                    events.publisher(for: UIScene.didActivateNotification, object: scene)
                ).sink { [weak self] event in
                    guard let self else { return }
                    active = event.name == UIScene.didActivateNotification
                    if !active { removeSurface() }
                    if event.name == UIScene.didEnterBackgroundNotification { store?.enterBackground() }
                    else { store?.setSceneActive(active) }
                    schedule()
                }
            }
        }
        schedule()
    }

    func configure(store: NotificationStore, resolving: Bool, active: Bool, voiceOver: Bool, reservedTop: CGFloat) {
        self.reservedTop = reservedTop
        isUserInteractionEnabled = false
        // SwiftUI can suspend updates to the presenting tree during a full-screen cover.
        // Observe delivery directly for the entire lifetime of the scene anchor.
        if self.store !== store {
            self.store = store
            messages = store.$currentMessage.sink { [weak self] _ in self?.schedule() }
        }
        self.resolving = resolving
        self.active = active
        if self.voiceOver != voiceOver {
            self.voiceOver = voiceOver
            removeSurface()
        }
        schedule()
    }

    private func schedule() {
        refresh?.cancel()
        refresh = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            self?.render()
        }
    }

    func detach() {
        sceneEvents = nil
        messages = nil
        refresh?.cancel()
        monitor?.cancel()
        monitor = nil
        removeSurface()
        if installedCheck { store?.setPresentationBlockCheck(nil) }
        installedCheck = false
        store = nil
        source = nil
    }

    private func removeSurface() {
        if let alert, alert.presentingViewController != nil { alert.dismiss(animated: false) }
        alert = nil
        surface?.isHidden = true
        surface?.rootViewController = nil
        surface?.windowScene = nil
        surface = nil
        measured = nil
        card = nil
        displayedID = nil
    }

    private func checkAgain() {
        guard monitor == nil else { return }
        // UIKit exposes no general notification for dismissal of another
        // controller's alert. Observe only during transient feedback or a deferral.
        let delay = voiceOver ? 400 : 200
        monitor = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            self?.monitor = nil
            self?.render()
        }
    }

    private var shouldDefer: Bool {
        guard let source, !source.isHidden, var top = source.rootViewController else { return true }
        while let presented = top.presentedViewController { top = presented }
        return (top is UIAlertController && top !== alert) || top.isBeingDismissed
    }

    private func render() {
        guard active, let store, let source, let scene = source.windowScene,
              var top = source.rootViewController else {
            removeSurface()
            return
        }
        while let presented = top.presentedViewController { top = presented }
        if let alert, top === alert, displayedID == store.currentAlert?.id { return }
        if !installedCheck {
            installedCheck = true
            store.setPresentationBlockCheck { [weak self] in
                self?.shouldDefer ?? false
            }
        }
        if shouldDefer {
            if store.currentMessage != nil { store.coordinator?.startIfNeeded() }
            removeSurface()
            if resolving { checkAgain() }
            return
        }
        let message = store.currentMessage
        if displayedID != message?.id { removeSurface() }
        guard message != nil || resolving else { removeSurface(); return }
        if let message, message.presentation == .alert {
            guard alert == nil else { return }
            guard top.viewIfLoaded?.window != nil, !top.isBeingPresented else { checkAgain(); return }
            let dialog = UIAlertController(title: message.title ?? L10n.text("common.notice"),
                                           message: message.message, preferredStyle: .alert)
            dialog.addAction(UIAlertAction(title: L10n.text("common.ok"), style: .default) { [weak store] _ in
                store?.activate(id: message.id)
            })
            alert = dialog
            displayedID = message.id
            top.present(dialog, animated: !UIAccessibility.isReduceMotionEnabled)
            return
        }
        if surface == nil {
            let window = FeedbackWindow(windowScene: scene)
            window.windowLevel = .normal + 1
            window.backgroundColor = .clear
            window.accessibilityViewIsModal = false
            let root = UIViewController()
            root.view.backgroundColor = .clear
            window.rootViewController = root
            let item = FeedbackCard(message: message, store: store, voiceOver: voiceOver)
            let host = UIHostingController(rootView: item)
            host.safeAreaRegions = []
            host.view.backgroundColor = .clear
            host.view.isUserInteractionEnabled = item.interactive
            root.addChild(host)
            root.view.addSubview(host.view)
            host.didMove(toParent: root)
            window.target = host.view
            window.overrideUserInterfaceStyle = source.traitCollection.userInterfaceStyle
            surface = window
            card = host
            displayedID = message?.id
            window.isHidden = false
            if voiceOver {
                UIAccessibility.post(notification: .announcement, argument: item.announcement)
            }
        }
        layoutCard(in: source, top: top)
        checkAgain()
    }

    private func layoutCard(in source: UIWindow, top: UIViewController) {
        guard let surface, let card else { return }
        let safe = source.bounds.inset(by: source.safeAreaInsets)
        let maxWidth = min(520, max(1, safe.width - 24))
        let keyboardY = source.keyboardLayoutGuide.layoutFrame.minY
        let bottom = min(safe.maxY, keyboardY > 0 ? keyboardY : safe.maxY)
        let baseline = safe.minY + (safe.height > 400 ? 60 : 48)
        // A cover has its own toolbar. Do not reserve space for the hidden page.
        let boundary = top.presentingViewController == nil ? reservedTop : 0
        let topEdge = max(baseline, min(boundary, bottom - 68))
        let usable = max(44, bottom - topEdge - 12)
        let cap = min(usable, max(120, safe.height * 0.42))
        let traits = top.traitCollection
        if surface.overrideUserInterfaceStyle != traits.userInterfaceStyle {
            surface.overrideUserInterfaceStyle = traits.userInterfaceStyle
        }
        let key = Measurement(width: maxWidth, heightLimit: cap, textSize: traits.preferredContentSizeCategory)
        if measured != key {
            measured = key
            card.traitOverrides.preferredContentSizeCategory = key.textSize
            card.rootView.expanded = false
            card.updateTraitsIfNeeded()
            card.view.updateTraitsIfNeeded()
            card.view.layoutIfNeeded()
            // Measure the actual localized label, symbol and optional close control.
            // Keep the window hit target as narrow as the visible card.
            let ideal = card.sizeThatFits(in: CGSize(width: maxWidth, height: 10_000))
            let scrollable = ceil(ideal.height) > cap
            if scrollable {
                card.rootView.expanded = true
                card.view.isUserInteractionEnabled = true
            } else {
                card.view.isUserInteractionEnabled = card.rootView.interactive
            }
            measuredSize = CGSize(width: scrollable ? maxWidth : min(maxWidth, ceil(ideal.width)),
                                  height: scrollable ? cap : ceil(ideal.height))
        }
        let width = measuredSize.width
        let height = measuredSize.height
        var y = topEdge
        if let view = top.viewIfLoaded {
            let sheetY = view.convert(view.bounds, to: source).minY
            let bar = (top as? UINavigationController)?.navigationBar
            let controlsEnd = max(sheetY + 72, bar.map { $0.convert($0.bounds, to: source).maxY + 8 } ?? 0)
            if top.presentingViewController != nil, y < controlsEnd, y + height > sheetY - 8 {
                if controlsEnd + height <= bottom { y = controlsEnd }
                else if sheetY - height - 8 >= topEdge { y = sheetY - height - 8 }
            }
            if let field = view.feedbackInput {
                let rect = field.convert(field.bounds, to: source).insetBy(dx: 0, dy: -12)
                if y < rect.maxY, y + height > rect.minY {
                    if rect.maxY + height < bottom { y = rect.maxY }
                    else if rect.minY - height >= topEdge { y = rect.minY - height }
                }
            }
        }
        let frame = source.convert(CGRect(x: safe.midX - width / 2, y: y, width: width, height: height), to: surface)
        if card.view.frame != frame { card.view.frame = frame }
    }
}

private extension UIView {
    var feedbackInput: UIView? {
        if isFirstResponder && self is UITextInput { return self }
        for child in subviews where !child.isHidden {
            if let field = child.feedbackInput { return field }
        }
        return nil
    }
}
