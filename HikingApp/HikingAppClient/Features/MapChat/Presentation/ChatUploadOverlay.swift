import SwiftUI
import UIKit

/// A cover represents the whole album. Expanded tiles represent one transfer each.
enum ChatUploadDisplay: Equatable {
    case hidden, transferring(Double), offline, failed
}

struct ChatUploadIndicator: UIViewRepresentable {
    let message: ChatMessage
    let client: String
    let ordinal: Int?
    @Environment(ChatRuntime.self) private var runtime

    func makeUIView(context: Context) -> ChatUploadOverlay { ChatUploadOverlay() }

    func updateUIView(_ view: ChatUploadOverlay, context: Context) {
        let state = runtime.photoUploadDisplay(message, client: client, ordinal: ordinal)
        view.configure(key: client + "/" + (ordinal.map(String.init) ?? "cover"), state: state) {
            Task {
                do { try await runtime.retry(message) }
                catch {
                    if runtime.activeRoom?.id == message.roomId, runtime.pending[client] == "failed" {
                        runtime.lastError = L10n.ui("暂时无法重试，请稍后再试")
                    }
                }
            }
        }
    }

    static func dismantleUIView(_ view: ChatUploadOverlay, coordinator: ()) { view.reset() }
}

/// The mask and the two strokes live inside the existing thumbnail bounds.
/// Only the retry button participates in hit testing.
final class ChatUploadOverlay: UIView {
    private let track = CAShapeLayer()
    let arc = CAShapeLayer()
    private let dot = CALayer()
    private let retry = UIButton(type: .custom)
    private let offline = UIImageView(image: UIImage(systemName: "icloud.slash.fill"))
    private var action: (() -> Void)?
    private var identity: String?
    private(set) var display: ChatUploadDisplay = .hidden

    init() {
        super.init(frame: .zero)
        backgroundColor = UIColor(white: 0.13, alpha: 0.46)
        clipsToBounds = true
        alpha = 0
        accessibilityIdentifier = "chat.upload"
        for stroke in [track, arc] {
            stroke.fillColor = nil
            stroke.lineCap = .round
            layer.addSublayer(stroke)
        }
        track.strokeColor = UIColor.white.withAlphaComponent(0.5).cgColor
        arc.strokeColor = UIColor.white.cgColor
        dot.backgroundColor = UIColor.white.cgColor
        layer.addSublayer(dot)
        offline.tintColor = .white
        offline.contentMode = .scaleAspectFit
        addSubview(offline)
        var config = UIButton.Configuration.filled()
        config.image = UIImage(systemName: "arrow.clockwise", withConfiguration:
            UIImage.SymbolConfiguration(pointSize: 18, weight: .bold))
        config.cornerStyle = .capsule
        config.contentInsets = .zero
        config.baseBackgroundColor = .systemRed
        config.baseForegroundColor = .white
        retry.configuration = config
        retry.accessibilityIdentifier = "chat.upload.retry"
        retry.accessibilityLabel = L10n.ui("发送失败，轻点重试")
        retry.addAction(UIAction { [weak self] _ in self?.action?() }, for: .touchUpInside)
        addSubview(retry)
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = min(bounds.width, bounds.height)
        let diameter = min(40, max(22, side * 0.48))
        let line: CGFloat = diameter < 34 ? 3 : 3.5
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = (diameter - line) / 2
        let path = UIBezierPath(arcCenter: center, radius: radius,
                                startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: true)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for stroke in [track, arc] {
            stroke.frame = bounds
            stroke.lineWidth = line
            stroke.path = path.cgPath
        }
        dot.frame = CGRect(x: center.x - line / 2, y: center.y - diameter / 2, width: line, height: line)
        dot.cornerRadius = line / 2
        retry.frame = CGRect(x: center.x - 22, y: center.y - 22, width: 44, height: 44)
        offline.frame = CGRect(x: center.x - 12, y: center.y - 12, width: 24, height: 24)
        CATransaction.commit()
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        display == .failed && retry.frame.contains(point)
    }

    func reset() {
        layer.removeAllAnimations()
        arc.removeAllAnimations()
        action = nil
        identity = nil
        display = .hidden
        alpha = 0
        isAccessibilityElement = false
        retry.isHidden = true
    }

    func configure(key: String, state: ChatUploadDisplay, retryHandler: @escaping () -> Void) {
        if key != identity { reset(); identity = key }
        action = state == .failed ? retryHandler : nil
        guard display != state else { return }
        let old = display
        display = state
        let motion = window != nil && !UIAccessibility.isReduceMotionEnabled
        isAccessibilityElement = state != .hidden && state != .failed
        accessibilityValue = nil
        if state == .hidden {
            if case .transferring = old, motion {
                setProgress(1, animated: true)
                UIView.animate(withDuration: 0.15, delay: 0.10, options: [.beginFromCurrentState, .allowUserInteraction]) {
                    self.alpha = 0
                }
            } else { alpha = 0 }
            return
        }
        layer.removeAnimation(forKey: "opacity")
        alpha = 1
        retry.isHidden = state != .failed
        offline.isHidden = state != .offline
        let showsRing: Bool
        if case .transferring(let fraction) = state {
            showsRing = true
            accessibilityLabel = fraction == 1 ? L10n.ui("正在确认图片") : L10n.ui("正在发送图片")
            accessibilityValue = fraction.formatted(.percent.precision(.fractionLength(0)))
            var animate = false
            if case .transferring(let last) = old { animate = motion && fraction > last }
            setProgress(fraction, animated: animate)
        } else {
            showsRing = false
            accessibilityLabel = L10n.ui("等待网络恢复")
            arc.removeAllAnimations()
        }
        arc.isHidden = !showsRing
        track.isHidden = !showsRing
        dot.isHidden = !showsRing
    }

    private func setProgress(_ value: Double, animated: Bool) {
        let from = arc.presentation()?.strokeEnd ?? arc.strokeEnd
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arc.strokeEnd = CGFloat(value)
        CATransaction.commit()
        guard animated, from < arc.strokeEnd else { arc.removeAllAnimations(); return }
        let animation = CABasicAnimation(keyPath: "strokeEnd")
        animation.fromValue = from
        animation.toValue = arc.strokeEnd
        animation.duration = 0.12
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        arc.add(animation, forKey: "upload")
    }
}
