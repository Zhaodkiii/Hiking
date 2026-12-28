import SwiftUI
import UIKit.UIGestureRecognizerSubclass

enum ChatPhotoLayout {
    static let stack: CGFloat = 150
    static func size(width: CGFloat, height: CGFloat) -> CGSize {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else {
            return CGSize(width: 156, height: 156)
        }
        // Grow continuously from a square to a 200 pt long edge. Only extreme
        // panoramas and long captures need a crop to keep a usable touch target.
        let ratio = max(width, height) / min(width, height)
        let long = min(200, 156 + 132 * (ratio - 1)).rounded()
        let short = max(80, (long / ratio).rounded())
        return width >= height ? CGSize(width: long, height: short) : CGSize(width: short, height: long)
    }
}

struct ChatPhotoTouch {
    private let start: CGPoint
    private let time: TimeInterval
    private(set) var eligible: Bool

    init(start: CGPoint, time: TimeInterval, scrolling: Bool) {
        self.start = start
        self.time = time
        eligible = !scrolling
    }

    mutating func track(_ point: CGPoint, at timestamp: TimeInterval, scrolling: Bool) {
        let delta = timestamp - time
        eligible = eligible && !scrolling && delta >= 0 && delta <= 0.32 &&
            hypot(point.x - start.x, point.y - start.y) <= 7
    }
}

protocol ChatPhotoScrollState: AnyObject {
    var suppressPhotoTap: Bool { get }
}

private final class ChatPhotoTap: UIGestureRecognizer {
    private var contact: ChatPhotoTouch?
    private weak var scroll: UIScrollView?
    private var scrolling: Bool {
        guard let scroll else { return false }
        return scroll.isDragging || scroll.isDecelerating ||
            (scroll as? ChatPhotoScrollState)?.suppressPhotoTap == true
    }

    override func shouldRequireFailure(of other: UIGestureRecognizer) -> Bool {
        if let container = other.view as? UIScrollView, other === container.panGestureRecognizer,
           view?.isDescendant(of: container) == true { return true }
        return false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard contact == nil, touches.count == 1, let touch = touches.first else { state = .failed; return }
        var parent = view?.superview
        while let current = parent, !(current is UIScrollView) { parent = current.superview }
        scroll = parent as? UIScrollView
        contact = ChatPhotoTouch(start: touch.location(in: nil), time: touch.timestamp, scrolling: scrolling)
        if contact?.eligible != true { state = .failed }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first else { state = .failed; return }
        for point in event.coalescedTouches(for: touch) ?? [touch] {
            contact?.track(point.location(in: nil), at: point.timestamp, scrolling: scrolling)
            if contact?.eligible != true { state = .failed; return }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first, let view, view.bounds.contains(touch.location(in: view)) else {
            state = .failed
            return
        }
        contact?.track(touch.location(in: nil), at: touch.timestamp, scrolling: scrolling)
        state = contact?.eligible == true ? .recognized : .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
    override func reset() {
        super.reset()
        contact = nil
        scroll = nil
    }
}

final class ChatPhotoView: UIImageView {
    private var action: ((ChatPhotoView) -> Void)?
    private(set) var identity: String?
    private lazy var tap = ChatPhotoTap(target: self, action: #selector(openPhoto))

    init() {
        super.init(frame: .zero)
        contentMode = .scaleAspectFill
        clipsToBounds = true
        isAccessibilityElement = true
        tap.cancelsTouchesInView = false
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }

    func bind(_ frame: UIImage?, identity: String, action: ((ChatPhotoView) -> Void)?) {
        if self.identity != identity {
            tap.isEnabled = false
            self.identity = identity
        }
        self.action = action
        tap.isEnabled = action != nil
        isUserInteractionEnabled = action != nil
        accessibilityIdentifier = action != nil ? "chat.thumbnail" : "chat.senderPreview"
        accessibilityLabel = action != nil ? L10n.ui("查看图片") : L10n.ui("图片")
        accessibilityTraits = action != nil ? [.button, .image] : .image
        if image !== frame { UIView.performWithoutAnimation { self.image = frame } }
    }

    @objc private func openPhoto() { action?(self) }
    override func accessibilityActivate() -> Bool {
        guard let action else { return false }
        action(self)
        return true
    }
}

struct ChatTimelinePhoto: UIViewRepresentable {
    let image: UIImage
    let identity: String
    var open: ((ChatPhotoView) -> Void)? = nil

    func makeUIView(context: Context) -> ChatPhotoView { ChatPhotoView() }
    func updateUIView(_ view: ChatPhotoView, context: Context) {
        view.bind(image, identity: identity, action: open)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ChatPhotoView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
    static func dismantleUIView(_ view: ChatPhotoView, coordinator: ()) {
        view.bind(nil, identity: "", action: nil)
    }
}

/// Reject non-horizontal gestures before they compete with the collection's pan.
struct ChatReplyPan: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let change: (CGFloat) -> Void
    let finish: (Bool) -> Void

    static func accepts(_ velocity: CGPoint, startX: CGFloat) -> Bool {
        startX > 30 && -velocity.x > abs(velocity.y) * 1.5
    }

    final class Direction: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            return ChatReplyPan.accepts(pan.velocity(in: nil),
                startX: pan.location(in: nil).x - pan.translation(in: nil).x)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Direction { Direction() }
    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        pan.isEnabled = enabled
        return pan
    }
    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
        pan.isEnabled = enabled
    }
    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let delta = pan.translation(in: nil)
        let distance = -delta.x > abs(delta.y) * 1.5 ? min(82, -delta.x) : 0
        switch pan.state {
        case .began, .changed: change(distance)
        case .ended: finish(distance >= 60)
        case .cancelled, .failed: finish(false)
        default: break
        }
    }
}
