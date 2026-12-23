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

    static func camera(limit: Int, requestAlbum: @escaping Album, completion: @escaping Images) -> UIViewController {
        let session = ChatCameraSession(limit: limit, requestAlbum: requestAlbum, completion: completion)
        let host = CustomCameraHostViewController(
            chatSession: session,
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

    static func editor(image: UIImage, completion: @escaping @MainActor (UIImage?) -> Void) -> UIViewController {
        let host = ChatEditorHost(image: image, completion: completion)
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

/// Uses the same manager, capture inputs, preview layer and device queue as the full camera.
/// The grid never prompts for permission. Deactivation always enqueues stop before the next start.
@MainActor
final class ChatCameraTileView: UIView {
    private var manager: CustomCameraManager?
    private var wantsPreview = false
    private var startup: Task<Void, Never>?
    private var observation: NSKeyValueObservation?
    private(set) var hasLiveImage = false
    var onLiveImage: ((Bool) -> Void)?
    private var generation = UUID()

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isUserInteractionEnabled = false
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(refresh), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(stop), name: UIApplication.willResignActiveNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        manager?.cameraLayer.frame = bounds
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

    @objc private func refresh() {
        guard wantsPreview, window != nil, UIApplication.shared.applicationState == .active,
              AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            stop()
            return
        }
        guard manager == nil, startup == nil else { return }
        // Avoid acquiring hardware during a fling, a short tab visit or the opening frame.
        startup = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
            guard let self else { return }
            startup = nil
            guard wantsPreview, window != nil, UIApplication.shared.applicationState == .active,
                  AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
            startTile()
        }
    }

    private func startTile() {
        let camera = CustomCameraManager(captureSession: AVCaptureSession(), captureDeviceInputType: AVCaptureDeviceInput.self)
        guard camera.configureChatTile(in: self) else { return }
        manager = camera
        let token = generation
        camera.cameraLayer.opacity = 0
        observation = camera.cameraLayer.observe(\.isPreviewing, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.generation == token, let layer = self.manager?.cameraLayer else { return }
                self.hasLiveImage = layer.isPreviewing
                CATransaction.begin()
                CATransaction.setAnimationDuration(UIAccessibility.isReduceMotionEnabled ? 0 : 0.16)
                layer.opacity = self.hasLiveImage ? 1 : 0
                CATransaction.commit()
                self.onLiveImage?(self.hasLiveImage)
            }
        }
        setNeedsLayout()
    }

    @objc private func stop() {
        startup?.cancel()
        startup = nil
        guard manager != nil else { return }
        generation = UUID()
        observation = nil
        hasLiveImage = false
        onLiveImage?(false)
        manager?.stopChatTile()
        manager = nil
    }
}

private final class ChatEditorHost: UIViewController {
    private let image: UIImage
    private var completion: (@MainActor (UIImage?) -> Void)?

    init(image: UIImage, completion: @escaping @MainActor (UIImage?) -> Void) {
        self.image = image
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
        })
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
        .alert("图片编辑失败", isPresented: $failed) {
            if model != nil {
                Button("继续编辑", role: .cancel) {}
            }
            Button("放弃本次编辑", role: .destructive) { completion(nil) }
        } message: {
            Text("未替换上次确认的照片。请重试或放弃本次编辑。")
        }
    }
}
