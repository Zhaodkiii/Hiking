import AVFoundation
import SwiftUI
import UIKit

/// Only confirmed, flattened images cross this boundary. No library writes or message sends.
@MainActor
enum ChatCameraBridge {
    typealias Images = @MainActor ([UIImage]) -> Void
    typealias Album = @MainActor (Int, @escaping Images) -> Void
    private static var sourceKey: UInt8 = 0

    static func source(of image: UIImage) -> UIImage? {
        let source = objc_getAssociatedObject(image, &sourceKey) as? UIImage
        // Identity is consumed once when committing the batch. Never retain originals on drafts.
        objc_setAssociatedObject(image, &sourceKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return source
    }

    static func link(_ image: UIImage, to source: UIImage) {
        guard image !== source else { return }
        objc_setAssociatedObject(image, &sourceKey, source, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    static func camera(limit: Int, feedback: AppFeedback, requestAlbum: @escaping Album, completion: @escaping Images) -> UIViewController {
        let session = ChatCameraSession(limit: limit, requestAlbum: requestAlbum, completion: completion)
        let host = CustomCameraHostViewController(
            chatSession: session, feedback: feedback,
            onMediaBatchCaptured: { _ in assertionFailure("Unexpected standalone callback") },
            onImageCaptured: { _ in assertionFailure("Unexpected single capture") },
            onVideoCaptured: { _, _ in assertionFailure("Video disabled in chat") },
            onClose: { session.finish([]) }
        )
        host.modalPresentationStyle = .fullScreen
        host.isModalInPresentation = true
        session.host = host
        return host
    }

    static func editor(image: UIImage, feedback: AppFeedback, completion: @escaping @MainActor (UIImage?) -> Void) -> UIViewController {
        let host = ChatEditorHost(image: image, feedback: feedback, completion: completion)
        host.modalPresentationStyle = .fullScreen
        host.isModalInPresentation = true
        return host
    }
}

@MainActor
final class ChatCameraSession {
    let limit: Int
    weak var host: UIViewController?
    weak var manager: CustomCameraManager?
    private let requestAlbum: ChatCameraBridge.Album
    private var completion: ChatCameraBridge.Images?
    private var transaction: UUID?
    var active: Bool { completion != nil }
    var isPicking: Bool { transaction != nil }

    init(limit: Int, requestAlbum: @escaping ChatCameraBridge.Album, completion: @escaping ChatCameraBridge.Images) {
        self.limit = min(9, max(0, limit))
        self.requestAlbum = requestAlbum
        self.completion = completion
    }

    func addFromAlbum() {
        guard active, !isPicking, let manager else { return }
        let store = manager.attributes.multiCaptureStore
        let remaining = store.remainingCapacity
        guard remaining > 0 else { return }
        let token = UUID()
        transaction = token
        manager.pauseChatPreview()
        requestAlbum(remaining) { [weak self, weak manager] images in
            guard let self, self.active, self.transaction == token, let manager else { return }
            self.transaction = nil
            if !images.isEmpty, images.count <= store.remainingCapacity {
                manager.presentPickedMedia(images.map { .image($0, assetIdentifier: nil) })
            } else if manager.attributes.capturedMedia == nil {
                manager.resumeChatPreview()
            }
        }
    }

    func finish(_ images: [UIImage]) {
        guard let completion, !isPicking, images.count <= limit else { return }
        self.completion = nil
        manager?.endChatCamera()
        host?.dismiss(animated: true) { completion(images) }
    }

    func invalidate() {
        guard active else { return }
        completion = nil
        transaction = nil
        manager?.endChatCamera()
    }
}

/// UIKit owns only a display surface. Capture hardware and its lifetime stay on the
/// session queue, including the last release when the album goes away mid-start.
@MainActor
final class ChatCameraTileView: UIView {
    private let capture: ChatTileCapture
    private var frames: ChatTileFrames?
    private var display: AVSampleBufferDisplayLayer?
    private var wantsPreview = false
    private var startup: Task<Void, Never>?
    private(set) var hasLiveImage = false
    var onLiveImage: ((Bool) -> Void)?

    override convenience init(frame: CGRect) {
        self.init(frame: frame, capture: .shared)
    }

    init(frame: CGRect, capture: ChatTileCapture) {
        self.capture = capture
        super.init(frame: frame)
        clipsToBounds = true
        isUserInteractionEnabled = false
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(refresh), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(suspend), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(discardIdle), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        startup?.cancel()
        if let frames { capture.stop(frames) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        display?.frame = bounds
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refresh()
    }

    func setActive(_ active: Bool) {
        wantsPreview = active
        refresh()
    }

    private var canPreview: Bool {
        wantsPreview && window != nil && UIApplication.shared.applicationState == .active &&
            AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    }

    @objc private func refresh() {
        guard canPreview else { stop(); return }
        guard frames == nil, startup == nil else { return }
        startup = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
            guard let self else { return }
            startup = nil
            guard canPreview else { return }
            startTile()
        }
    }

    private func startTile() {
        let surface = AVSampleBufferDisplayLayer()
        surface.videoGravity = .resizeAspectFill
        surface.frame = bounds
        surface.opacity = 0
        let target = ChatTileFrames(surface.sampleBufferRenderer)
        frames = target
        display = surface
        layer.addSublayer(surface)
        // AVSampleBufferDisplayLayer publishes readiness via notification, not KVO.
        NotificationCenter.default.addObserver(self, selector: #selector(displayChanged),
            name: .AVSampleBufferDisplayLayerReadyForDisplayDidChange, object: surface)
        capture.start(target)
    }

    @objc nonisolated private func displayChanged() {
        Task { @MainActor [weak self] in
            guard let self, let frames = self.frames, !frames.isCancelled,
                  let display = self.display, display.isReadyForDisplay != self.hasLiveImage else { return }
            self.hasLiveImage = display.isReadyForDisplay
            CATransaction.begin()
            CATransaction.setAnimationDuration(UIAccessibility.isReduceMotionEnabled ? 0 : 0.16)
            display.opacity = self.hasLiveImage ? 1 : 0
            CATransaction.commit()
            self.onLiveImage?(self.hasLiveImage)
        }
    }

    @objc private func discardIdle() { capture.discardIdle() }

    @objc private func suspend() {
        stop()
        discardIdle()
    }

    private func stop() {
        startup?.cancel()
        startup = nil
        guard let frames else { return }
        self.frames = nil
        capture.stop(frames)
        NotificationCenter.default.removeObserver(self,
            name: .AVSampleBufferDisplayLayerReadyForDisplayDidChange, object: display)
        display?.removeFromSuperlayer()
        display = nil
        hasLiveImage = false
        onLiveImage?(false)
    }
}

private final class ChatEditorHost: UIViewController {
    private let image: UIImage
    private let feedback: AppFeedback
    private var completion: (@MainActor (UIImage?) -> Void)?

    init(image: UIImage, feedback: AppFeedback, completion: @escaping @MainActor (UIImage?) -> Void) {
        self.image = image
        self.feedback = feedback
        self.completion = completion
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let child = UIHostingController(rootView: ChatCameraEditor(image: image) { [weak self] result in
            guard let self, let completion = self.completion else { return }
            self.completion = nil
            self.dismiss(animated: true) { completion(result) }
        }.environment(\.appFeedback, feedback))
        addChild(child)
        child.view.frame = view.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(child.view)
        child.didMove(toParent: self)
    }
}

/// A new working model on each entry prevents Cancel from mutating the last committed version.
struct ChatCameraEditor: View {
    let image: UIImage
    let completion: @MainActor (UIImage?) -> Void
    @State private var model: SecondCameraImageEditorModel?
    @State private var failed = false

    var body: some View {
        Group {
            if let model {
                DefaultCustomCapturedMediaScreen.SecondCameraStandaloneImageEditorRepresentable(
                    model: model,
                    onDismiss: { completion(nil) },
                    onChatResult: { result in
                        switch result {
                        case .completed(let image): completion(image)
                        case .cancelled: completion(nil)
                        case .failed: failed = true
                        }
                    }
                ).ignoresSafeArea()
            } else {
                Color.black.ignoresSafeArea().onAppear {
                    SecondCameraEditorAppContextImplBootstrap.bootstrapIfNeeded()
                    do {
                        let session = try SecondCameraEditorAttachmentFactory.makeSecondCameraImageEditingSession(from: image)
                        session.model.requiresCompleteRender = true
                        model = session.model
                    } catch {
                        failed = true
                    }
                }
            }
        }
        .interactiveDismissDisabled()
        .alert(L10n.ui("图片编辑失败"), isPresented: $failed) {
            if model != nil {
                Button(L10n.ui("继续编辑"), role: .cancel) {}
            }
            Button(L10n.ui("放弃本次编辑"), role: .destructive) { completion(nil) }
        } message: {
            Text(L10n.ui("未替换上次确认的照片。请重试或放弃本次编辑。"))
        }
    }
}
