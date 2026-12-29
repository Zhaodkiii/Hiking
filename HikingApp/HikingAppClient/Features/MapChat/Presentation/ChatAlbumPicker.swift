import PhotosUI
import SwiftUI
import UIKit
@preconcurrency import Photos
import AVFoundation

struct ChatAlbumPicker {
    let roomType: String
    let limit: Int
    let caption: String
    let categories: [String]
    let onSend: ([Data], String, Bool, Bool, [String]) async throws -> Void
    let onCancel: () -> Void
    var roomTitle: String = ""
    var feedback = AppFeedback()
    var draftStore: ChatStore? = nil
    var roomID: String = ""
    var timingID: String = ""

    var page: ((String) -> AnyView)?
    var initial: String?
    var handoff: ((ChatAlbumController) -> Void)?
    var restorePending: ((ChatAlbumController) -> Bool)?
}

extension UIButton {
    static func albumButton(_ title: String, _ action: @escaping @MainActor () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        if !title.isEmpty { button.setTitle(title, for: .normal) }
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        button.titleLabel?.font = .preferredFont(forTextStyle: .body)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        return button
    }
}

extension UIViewController {
    func albumAlert(_ text: String, action: String, perform: @escaping () -> Void) {
        guard presentedViewController == nil, viewIfLoaded?.window != nil else { return }
        let alert = UIAlertController(title: text, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.ui("取消"), style: .cancel))
        alert.addAction(UIAlertAction(title: action, style: .default) { _ in perform() })
        present(alert, animated: true)
    }
}

final class ChatAlbumController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, UIGestureRecognizerDelegate, UIPopoverPresentationControllerDelegate {
    var config: ChatAlbumPicker
    let session: ChatAlbumSession
    let source = ChatAlbumSource()
    let tabs = AttachmentTabs()
    let backdrop = UIControl()
    let backgroundMaterial = UIVisualEffectView()
    private(set) var conserveResources = false
    private var suppressPreview = false
    let panel = UIView()

    func updateConfiguration(_ newValue: ChatAlbumPicker) {
        let changed = config.roomTitle != newValue.roomTitle
        config = newValue
        restoreSelectionIfNeeded()
        if changed && isViewLoaded { refreshSelection(); preview?.refreshRecipient() }
    }
    let header = UIView()
    let grip = UIView()
    let close = UIButton(type: .system)
    let titleButton = UIButton(type: .system)
    let grid = UICollectionView(frame: .zero, collectionViewLayout: ChatAlbumGrid())
    let status = UIStackView()
    let month = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
    let monthLabel = UILabel()
    let bar = UIVisualEffectView(effect: UIGlassEffect())
    let categories = UIScrollView()
    let actions = UIStackView()
    let recipient = UIButton(type: .system)
    let camera = ChatCameraTileView()
    private var albumVisible = false
    let cameraHint = UIImageView()
    lazy var merge = UIButton.albumButton("") { [weak self] in
        self?.session.grouped.toggle()
        self?.refreshSelection()
    }
    private var fade: Task<Void, Never>?
    private var load: Task<Void, Never>?
    var export: Task<Void, Never>?
    var stopped = false
    var handedOff = false
    var draftWork: Task<Void, Never>?
    var restoreWork: Task<Void, Never>?
    var didRestore = false
    var draftFiles: [UUID] = []
    private var privacyCurtain: UIView?
    private var observing = false
    private var lastAccess: PHAuthorizationStatus?
    var expanded = false
    var returningToCamera: (([ChatAlbumItem]) -> Void)?
    var appending: Bool { returningToCamera != nil }
    private var detent: CGFloat = 0
    private var dismissOffset: CGFloat = 0
    private var initialOffset: CGFloat = 0
    private var handoff = false
    private var overscroll: CGFloat = 0
    private var previousMonth: String?
    private var compact: Bool { view.bounds.height < 540 }
    private var top: CGFloat { max(view.window?.safeAreaInsets.top ?? 0, view.safeAreaInsets.top) + (view.safeAreaInsets.top > 0 ? 2 : 0) }
    private var distance: CGFloat { max(1, round(view.bounds.height / 3) - top) }
    private var pixelSize: CGSize {
        let edge = ceil((grid.bounds.width + 10) / 3 * max(1, traitCollection.displayScale))
        return CGSize(width: edge, height: edge)
    }
    private var readable: Bool { session.limit > 0 && source.allowed }
    var preview: ChatAlbumPreview? { presentedViewController as? ChatAlbumPreview }

    init(config: ChatAlbumPicker) {
        self.config = config
        session = ChatAlbumSession(limit: config.limit, caption: config.caption)
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        isModalInPresentation = true
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.accessibilityViewIsModal = true
        backdrop.backgroundColor = UIColor.black.withAlphaComponent(0.28)
        backdrop.frame = view.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backdrop.addAction(UIAction { [weak self] _ in self?.requestClose() }, for: .touchUpInside)
        backgroundMaterial.frame = view.bounds
        backgroundMaterial.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backgroundMaterial.isUserInteractionEnabled = false
        view.addSubview(backgroundMaterial)
        view.addSubview(backdrop)
        view.addSubview(panel)
        panel.accessibilityIdentifier = "chat.album.sheet"
        panel.backgroundColor = .secondarySystemGroupedBackground
        panel.clipsToBounds = true
        panel.layer.cornerCurve = .continuous
        panel.layer.cornerRadius = 40
        [header, grid, month, merge, recipient, bar].forEach(panel.addSubview)
        recipient.accessibilityIdentifier = "chat.album.recipient"
        recipient.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.config.feedback.info(L10n.ui("发送给 ") + self.config.roomTitle, source: "chat.album")
        }, for: .touchUpInside)
        [grip, close, titleButton].forEach(header.addSubview)
        grip.backgroundColor = .tertiarySystemFill
        grip.layer.cornerRadius = 2.5
        grip.isAccessibilityElement = true
        grip.accessibilityTraits = .button
        grip.accessibilityLabel = L10n.ui("调整相册高度")
        grip.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: L10n.ui("展开")) { [weak self] _ in self?.snap(true); return true },
            UIAccessibilityCustomAction(name: L10n.ui("收起")) { [weak self] _ in self?.snap(false); return true }
        ]
        close.configuration = .glass()
        close.configuration?.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium))
        close.tintColor = .label
        close.accessibilityLabel = L10n.ui("关闭")
        close.accessibilityIdentifier = "chat.album.close"
        close.addAction(UIAction { [weak self] _ in self?.requestClose() }, for: .touchUpInside)
        titleButton.addAction(UIAction { [weak self] _ in self?.openFolders() }, for: .touchUpInside)
        titleButton.accessibilityIdentifier = "chat.album.folders"
        grid.backgroundColor = .clear
        grid.dataSource = self
        grid.delegate = self
        grid.contentInsetAdjustmentBehavior = .never
        grid.alwaysBounceVertical = true
        grid.accessibilityIdentifier = "chat.album.grid"
        grid.register(ChatAlbumPhotoCell.self, forCellWithReuseIdentifier: "photo")
        grid.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "camera")
        let pan = UIPanGestureRecognizer(target: self, action: #selector(movePanel(_:)))
        pan.delegate = self
        panel.addGestureRecognizer(pan)
        grid.panGestureRecognizer.require(toFail: pan)
        status.axis = .vertical
        status.spacing = 10
        status.alignment = .center
        grid.addSubview(status)
        month.isUserInteractionEnabled = false
        month.alpha = 0
        month.clipsToBounds = true
        month.layer.cornerRadius = 16
        month.contentView.addSubview(monthLabel)
        monthLabel.textAlignment = .center
        monthLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        merge.configuration = .glass()
        bar.clipsToBounds = true
        bar.layer.cornerCurve = .continuous
        bar.backgroundColor = UIAccessibility.isReduceTransparencyEnabled ? .secondarySystemGroupedBackground : .clear
        categories.showsHorizontalScrollIndicator = false
        categories.contentInsetAdjustmentBehavior = .never
        actions.distribution = .fillEqually
        bar.contentView.addSubview(categories)
        bar.contentView.addSubview(actions)
        camera.onLiveImage = { [weak self] live in self?.cameraHint.isHidden = live }
        cameraHint.contentMode = .center
        cameraHint.tintColor = .secondaryLabel
        installTabs()
        buildCategories()
        refreshSelection()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(foreground), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(background), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(saveSelectionOnBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        for name in [ProcessInfo.thermalStateDidChangeNotification, .NSProcessInfoPowerStateDidChange,
                     UIAccessibility.reduceTransparencyStatusDidChangeNotification,
                     UIAccessibility.reduceMotionStatusDidChangeNotification] {
            center.addObserver(self, selector: #selector(resourcesChanged), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(lowMemory), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        resourcesChanged()
        source.changed = { [weak self] in
            if self?.presentedViewController is ChatAlbumFolderController { self?.dismiss(animated: false) }
            self?.refreshLibrary()
        }
        refreshLibrary()
        if let first = config.initial { chooseCategory(first) }
        else if session.limit == 0, let first = config.categories.first { chooseCategory(first) }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        albumVisible = true
        restoreSelectionIfNeeded()
        updateCamera()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        albumVisible = false
        camera.setActive(false)
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        tabs.retained.removeAll()
        tabs.queries.removeAll()
        restoreWork?.cancel()
        unmask()
        camera.setActive(false)
        source.purge()
        source.changed = nil
        load?.cancel()
        export?.cancel()
        fade?.cancel()
        if observing { PHPhotoLibrary.shared().unregisterChangeObserver(source) }
        NotificationCenter.default.removeObserver(self)
        preview?.cancel()
    }

    @objc private func foreground() {
        // Returning from an editor/alert with unchanged full access must not
        // reload the grid. PhotoKit delivers library changes independently.
        if source.access != .authorized || source.assets == nil || lastAccess != .authorized {
            refreshLibrary()
        }
        updateCamera()
        if !readable || source.access == .authorized { unmask() }
    }

    private func unmask() {
        privacyCurtain?.removeFromSuperview()
        privacyCurtain = nil
    }

    @objc private func background() {
        camera.setActive(false)
        guard privacyCurtain == nil else { return }
        var visible: UIViewController = self
        while let next = visible.presentedViewController { visible = next }
        guard let window = visible.viewIfLoaded?.window ?? viewIfLoaded?.window else { return }
        let curtain = UIView(frame: window.bounds)
        curtain.backgroundColor = .systemBackground
        curtain.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        curtain.accessibilityLabel = L10n.ui("照片已遮挡")
        window.addSubview(curtain)
        privacyCurtain = curtain
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        source.purge()
        tabs.retained.removeAll()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        let t = compact ? 1 : expanded ? 1 - min(1, overscroll / distance) : detent
        let inset = 5 * (1 - t)
        let width = min(620, bounds.width - inset * 2)
        let y = top + (1 - t) * distance + dismissOffset
        backdrop.backgroundColor = UIColor.black.withAlphaComponent((0.28 + 0.09 * t) * (1 - dismissOffset / 170))
        panel.frame = CGRect(x: (bounds.width - width) / 2, y: y, width: width, height: max(1, bounds.height - y - inset))
        let height = panel.bounds.height
        let extra = min(24, max(0, UIFont.preferredFont(forTextStyle: .body).pointSize - 17))
        let head = 66 + 2 * t + extra
        header.frame = CGRect(x: 0, y: 0, width: width, height: head)
        grip.frame = CGRect(x: width/2 - 18, y: 5, width: 36, height: 5)
        close.frame = CGRect(x: 15, y: head/2 - 18, width: 44, height: 44)
        titleButton.frame = CGRect(x: 63, y: 10, width: width - 126, height: head - 12)
        grid.frame = CGRect(x: 0, y: head, width: width, height: max(0, height - head))
        let step = (width + 1)/3
        status.frame = CGRect(x: step + 8, y: 8, width: step * 2 - 16, height: step * 2 - 16)
        status.distribution = .equalSpacing
        status.layoutMargins = .init(top: max(4, step - 62), left: 0, bottom: max(4, step - 62), right: 0)
        status.isLayoutMarginsRelativeArrangement = true
        month.frame = CGRect(x: width - 124, y: head + 9, width: 112, height: 32)
        monthLabel.frame = month.bounds
        let bottom = max(22, max(view.safeAreaInsets.bottom, view.window?.safeAreaInsets.bottom ?? 0) - 12) - inset
        let barHeight = 62 + extra
        bar.frame = CGRect(x: 22 - inset, y: height - bottom - barHeight, width: width - 2 * (22 - inset), height: barHeight)
        bar.layer.cornerRadius = barHeight/2
        categories.frame = bar.bounds
        actions.frame = bar.bounds.insetBy(dx: 7, dy: 6)
        var left: CGFloat = 7
        let buttons = categories.subviews.compactMap { $0 as? UIButton }
        for button in buttons {
            let w = max((bar.bounds.width - 14) / CGFloat(max(1, buttons.count)), 62 + extra, button.intrinsicContentSize.width)
            button.frame = CGRect(x: left, y: 4, width: w, height: barHeight - 8)
            button.layer.cornerRadius = (barHeight - 8) / 2
            left += w
        }
        categories.contentSize = CGSize(width: left + 7, height: barHeight)
        let sideWidth = min(140, bar.bounds.width * 0.46)
        let rowHeight = 44 + extra / 2
        merge.frame = CGRect(x: bar.frame.maxX - sideWidth, y: bar.frame.minY - rowHeight - 7, width: sideWidth, height: rowHeight)
        let available = merge.isHidden ? bar.bounds.width : max(0, bar.bounds.width - sideWidth - 6)
        recipient.frame = CGRect(x: bar.frame.minX, y: merge.frame.minY, width: min(available, recipient.intrinsicContentSize.width + 14), height: rowHeight)
        let pad = height - (merge.isHidden && recipient.isHidden ? bar.frame.minY : merge.frame.minY) + 12
        layoutTabs()
        if grid.contentInset.bottom != pad { grid.contentInset.bottom = pad }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let point = pan.location(in: panel)
        let v = pan.velocity(in: view)
        guard abs(v.y) > abs(v.x), !bar.frame.contains(point), merge.isHidden || !merge.frame.contains(point),
              recipient.isHidden || !recipient.frame.contains(point),
              !compact, export == nil else { return false }
        if !tabs.onAlbum && point.y > header.frame.maxY { return false }
        if expanded { return v.y > 0 && (point.y < grid.frame.minY || grid.contentOffset.y <= 0) }
        return true
    }

    @objc private func movePanel(_ pan: UIPanGestureRecognizer) {
        let dy = pan.translation(in: view).y
        let v = pan.velocity(in: view).y
        switch pan.state {
        case .began:
            overscroll = 0
            if tabs.search.isFirstResponder { tabs.search.resignFirstResponder() }
            initialOffset = expanded ? distance : 0
            if let live = panel.layer.presentation(), panel.layer.animationKeys()?.contains("position") == true {
                initialOffset = min(distance, max(0, distance + top - live.frame.minY))
                panel.layer.removeAnimation(forKey: "position")
                panel.layer.removeAnimation(forKey: "bounds")
            }
            handoff = false
            expanded = false
        case .changed:
            let position = initialOffset - dy
            detent = min(1, max(0, position / distance))
            dismissOffset = min(130, max(0, -position) * 0.4)
            view.setNeedsLayout()
            view.layoutIfNeeded()
            if tabs.onAlbum && (position > distance || handoff) {
                handoff = true
                grid.contentOffset.y = min(max(0, grid.contentSize.height + grid.contentInset.bottom - grid.bounds.height), max(0, position - distance))
            }
        case .ended:
            let closing = initialOffset == 0 && (dy > 92 || v > 850)
            if closing && !tabs.searching && session.selected.isEmpty && session.caption == config.caption {
                requestClose()
            } else {
                let target = !closing && (abs(v) > 650 ? v < 0 : detent >= 0.5)
                if target != (initialOffset >= distance / 2) { tabs.feedback.selectionChanged() }
                snap(target, velocity: v)
                if closing { requestClose() }
            }
        default: snap(initialOffset > 0)
        }
    }

    func snap(_ large: Bool, velocity: CGFloat = 0) {
        let remaining = abs((large ? top : top + distance) - panel.frame.minY)
        let speed = min(4, abs(velocity) / max(1, remaining))
        let duration = min(0.34, max(0.15, 0.18 + remaining / 1550 - speed * 0.02))
        expanded = large
        overscroll = 0
        detent = large ? 1 : 0
        dismissOffset = 0
        view.setNeedsLayout()
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : duration, delay: 0, usingSpringWithDamping: 0.94, initialSpringVelocity: speed, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.updateMaterial()
            self.view.layoutIfNeeded()
        }
    }

    func requestClose() {
        guard export == nil else { return }
        if tabs.searching { endSearch(); return }
        guard !session.selected.isEmpty || session.caption != config.caption else { cancel(); return }
        let alert = UIAlertController(title: L10n.ui("放弃已选择的照片？"), message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.ui("继续编辑"), style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.ui("放弃照片"), style: .destructive) { [weak self] _ in self?.cancel() })
        present(alert, animated: true)
    }

    func cancel() {
        if let returningToCamera { returningToCamera([]) }
        else { discardSelectionSnapshot(); config.onCancel() }
    }

    @objc private func lowMemory() {
        source.purge()
        // Keep selections, search text and the current child. Inactive hosts can be rebuilt.
        tabs.retained = tabs.retained.filter { $0.key == tabs.current }
    }

    @objc private func resourcesChanged() {
        let process = ProcessInfo.processInfo
        suppressPreview = process.thermalState == .serious || process.thermalState == .critical
        conserveResources = process.isLowPowerModeEnabled || suppressPreview || process.physicalMemory <= 4_294_967_296
        if conserveResources { source.purge() }
        bar.backgroundColor = UIAccessibility.isReduceTransparencyEnabled ? .secondarySystemGroupedBackground : .clear
        updateMaterial()
        updateCamera()
    }

    private func updateMaterial() {
        // Avoid offscreen blur passes during scrolling. Change the material only when settling.
        let blur = expanded && !conserveResources && !UIAccessibility.isReduceTransparencyEnabled
            && !UIAccessibility.isReduceMotionEnabled && view.isUserInteractionEnabled
        guard (backgroundMaterial.effect != nil) != blur else { return }
        backgroundMaterial.effect = blur ? UIBlurEffect(style: .systemUltraThinMaterial) : nil
    }

    func updateCamera() {
        let available = !suppressPreview && tabs.onAlbum && !appending && AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        cameraHint.image = UIImage(systemName: appending ? "arrow.uturn.backward.circle" : "camera", withConfiguration: UIImage.SymbolConfiguration(pointSize: 30))
        cameraHint.isHidden = available && camera.hasLiveImage
        camera.isHidden = appending
        // A deferred willDisplay or PhotoKit refresh can arrive after viewWillDisappear.
        camera.setActive(available && albumVisible && !stopped && view.isUserInteractionEnabled &&
            session.limit > 0 && camera.window != nil && presentedViewController == nil &&
            UIApplication.shared.applicationState == .active &&
            grid.indexPathsForVisibleItems.contains(IndexPath(item: 0, section: 0)))
    }

    private func buildCategories() {
        let icons = ["相册": "photo.on.rectangle.fill", "地点": "mappin.circle.fill", "提到地点": "at.circle.fill", "大致位置": "location.fill", "位置": "mappin.circle.fill", "路线": "point.topleft.down.to.point.bottomright.curvepath.fill", "行程": "calendar", "集合点": "flag.fill", "装备清单": "checkmark.square.fill", "重要通知": "megaphone.fill", "收藏": "star.fill"]
        let titles = (session.limit > 0 ? ["相册"] : []) + config.categories.filter { $0 != "相册" }
        for title in titles {
            let selected = title == "相册"
            let button = UIButton(type: .system)
            var cfg = UIButton.Configuration.plain()
            let symbol = icons[title] ?? "ellipsis.circle"
            let normal = symbol.hasSuffix(".fill") ? String(symbol.dropLast(5)) : symbol
            cfg.image = UIImage(systemName: normal) ?? UIImage(systemName: symbol) ?? UIImage(systemName: "map")
            cfg.preferredSymbolConfigurationForImage = .init(pointSize: 22, weight: .medium)
            cfg.imagePlacement = .top
            cfg.imagePadding = 2
            cfg.contentInsets = .init(top: 2, leading: 5, bottom: 2, trailing: 5)
            cfg.attributedTitle = AttributedString(L10n.ui(title), attributes: AttributeContainer([.font: UIFont.preferredFont(forTextStyle: .caption2)]))
            cfg.baseForegroundColor = selected ? .systemBlue : .label
            button.configuration = cfg
            button.configurationUpdateHandler = { button in
                let active = button.isSelected
                button.configuration?.image = UIImage(systemName: active ? symbol : normal) ?? UIImage(systemName: symbol)
                button.configuration?.baseForegroundColor = active ? .systemBlue : .label
            }
            button.isSelected = selected
            button.accessibilityTraits = selected ? [.button, .selected] : .button
            button.accessibilityLabel = L10n.ui(title)
            button.accessibilityIdentifier = "chat.album.category." + title
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                if selected && self.tabs.onAlbum { self.openFolders() } else { self.chooseCategory(title) }
            }, for: .touchUpInside)
            categories.addSubview(button)
        }
    }

    func refreshSelection() {
        let count = tabs.onAlbum ? session.selected.count : 0
        for case let cell as ChatAlbumPhotoCell in grid.visibleCells {
            guard let path = grid.indexPath(for: cell), let asset = asset(path), asset.localIdentifier == cell.id else { continue }
            cell.sync(asset, session: session)
        }
        recipient.isHidden = count == 0 || appending || config.roomTitle.isEmpty
        var destination = UIButton.Configuration.glass()
        destination.baseForegroundColor = .label
        destination.title = L10n.ui("发送给 ") + config.roomTitle
        destination.titleLineBreakMode = .byTruncatingMiddle
        destination.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var next = attributes
            next.font = .preferredFont(forTextStyle: .footnote)
            return next
        }
        recipient.configuration = destination
        recipient.accessibilityLabel = destination.title
        merge.isHidden = count < 2 || appending
        merge.configuration?.title = session.grouped ? L10n.ui("合并展示") : L10n.ui("逐张展示")
        merge.configuration?.image = UIImage(systemName: session.grouped ? "checkmark.circle.fill" : "circle")
        merge.configuration?.imagePadding = 5
        actions.arrangedSubviews.forEach { $0.removeFromSuperview() }
        categories.isHidden = count > 0 || appending
        actions.isHidden = count == 0 && !appending
        if !actions.isHidden {
            let see = UIButton.albumButton(L10n.ui("预览({1})", "\(count)")) { [weak self] in self?.openPreview(nil) }
            see.isEnabled = count > 0
            see.tintColor = .label
            actions.addArrangedSubview(see)
            if !appending {
                let quality = UIButton.albumButton(L10n.ui(" 原图")) { [weak self] in
                    self?.session.original.toggle()
                    self?.refreshSelection()
                }
                quality.setImage(UIImage(systemName: session.original ? "checkmark.circle.fill" : "circle"), for: .normal)
                quality.accessibilityValue = session.original ? L10n.ui("已开启") : L10n.ui("未开启")
                actions.addArrangedSubview(quality)
            }
            let submit = UIButton.albumButton("") { [weak self] in
                self?.recordSendTap()
                self?.commit()
            }
            submit.configuration = .prominentGlass()
            submit.configuration?.title = (appending ? L10n.ui("添加") : L10n.ui("发送")) + "(\(count))"
            submit.accessibilityIdentifier = "chat.album.send"
            submit.isEnabled = count > 0 && !session.selected.contains(where: \.unavailable)
            actions.addArrangedSubview(submit)
        }
        view.setNeedsLayout()
    }

    private func openFolders() {
        guard readable, presentedViewController == nil else { return }
        let folders = ChatAlbumFolderController(source: source)
        folders.popoverPresentationController?.sourceView = titleButton
        folders.popoverPresentationController?.sourceRect = titleButton.bounds
        folders.popoverPresentationController?.delegate = self
        folders.choose = { [weak self] folder in
            guard let self else { return }
            if let folder {
                source.offsets[source.key] = grid.contentOffset.y
                source.collection = folder.collection
                refreshLibrary(switched: true)
            } else { manageAccess() }
        }
        present(folders, animated: true)
    }

    func adaptivePresentationStyle(for controller: UIPresentationController) -> UIModalPresentationStyle { .none }

    func manageAccess() {
        switch source.access {
        case .notDetermined:
            Task { [weak self] in
                _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                self?.refreshLibrary()
            }
        case .limited:
            PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: self) { [weak self] _ in
                Task { @MainActor [weak self] in self?.refreshLibrary() }
            }
        case .denied: settings()
        default: break
        }
    }

    func settings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    private func statusMessage() {
        status.arrangedSubviews.forEach { $0.removeFromSuperview() }
        status.isHidden = (source.assets?.count ?? 0) > 0
        guard !status.isHidden else { return }
        let copy: (String, String?)
        if session.limit == 0 { copy = (L10n.ui("当前会话不能发送照片"), nil) }
        else {
            switch source.access {
            case .notDetermined: copy = (L10n.ui("访问照片，选择要发送的图片"), L10n.ui("允许访问"))
            case .denied: copy = (L10n.ui("未获照片访问权限"), L10n.ui("前往设置"))
            case .restricted: copy = (L10n.ui("此设备限制了照片访问"), nil)
            case .limited: copy = (L10n.ui("没有可访问的照片"), L10n.ui("管理可访问照片"))
            default: copy = (L10n.ui("这里还没有照片"), nil)
            }
        }
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.textAlignment = .center
        label.text = copy.0
        status.addArrangedSubview(label)
        if let title = copy.1 {
            let button = UIButton.albumButton(title) { [weak self] in self?.manageAccess() }
            button.configuration = .glass()
            button.configuration?.title = title
            status.addArrangedSubview(button)
        }
    }

    func refreshLibrary(switched: Bool = false) {
        guard !stopped else { return }
        if lastAccess != nil, source.access == .limited { revalidate() }
        lastAccess = source.access
        if readable && !observing {
            PHPhotoLibrary.shared().register(source)
            observing = true
        } else if !readable && observing {
            PHPhotoLibrary.shared().unregisterChangeObserver(source)
            observing = false
        }
        load?.cancel()
        let oldOffset = (switched || (appending && source.assets == nil)) ? (source.offsets[source.key] ?? 0) : grid.contentOffset.y
        let anchor = !switched ? grid.indexPathsForVisibleItems.filter { $0.item > 0 }.min() : nil
        let identity = anchor.flatMap { asset($0) }
        let delta = anchor.flatMap { grid.layoutAttributesForItem(at: $0)?.frame.minY }.map { oldOffset - $0 }
        var cfg = UIButton.Configuration.plain()
        cfg.title = source.collection?.localizedTitle ?? L10n.ui("最近")
        cfg.titleLineBreakMode = .byTruncatingTail
        cfg.baseForegroundColor = .label
        cfg.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))?.withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)
        cfg.imagePlacement = .trailing
        cfg.imagePadding = 6
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var next = attributes
            next.font = .preferredFont(forTextStyle: .headline)
            return next
        }
        titleButton.configuration = cfg
        titleButton.isEnabled = readable
        if !readable || source.access == .limited || switched {
            source.purge()
            source.assets = nil
            if !readable || source.access == .limited {
                for case let cell as ChatAlbumPhotoCell in grid.visibleCells { cell.thumbnail.reset() }
            }
            grid.reloadData()
        }
        if !readable {
            if UIApplication.shared.applicationState == .active { unmask() }
            if presentedViewController is ChatAlbumFolderController { dismiss(animated: false) }
            session.invalidateMissing([])
            preview?.libraryChanged(valid: [])
            if session.selected.contains(where: \.unavailable) { export?.cancel(); discardSelectionSnapshot() }
            refreshSelection()
            statusMessage()
            return
        }
        if source.assets == nil {
            status.arrangedSubviews.forEach { $0.removeFromSuperview() }
            let spinner = UIActivityIndicatorView(style: .medium)
            status.addArrangedSubview(spinner)
            status.isHidden = false
            spinner.startAnimating()
        }
        let folder = source.collection
        load = Task { [weak self] in
            let result = await ChatAlbumSource.fetch(folder)
            guard let self, !Task.isCancelled, self.readable else { return }
            revalidate()
            if UIApplication.shared.applicationState == .active { unmask() }
            source.purge()
            source.assets = result
            grid.reloadData()
            grid.layoutIfNeeded()
            var offset = oldOffset
            if let identity, let delta, oldOffset > 0 {
                let index = result.index(of: identity)
                if index != NSNotFound, let frame = grid.layoutAttributesForItem(at: IndexPath(item: index + 1, section: 0))?.frame {
                    offset = frame.minY + delta
                }
            }
            grid.contentOffset.y = max(0, min(offset, grid.contentSize.height + grid.contentInset.bottom - grid.bounds.height))
            statusMessage()
            refreshSelection()
            updateCamera()
        }
    }

    func revalidate() {
        var ids = session.selected.compactMap { $0.asset?.localIdentifier }
        if let current = preview?.current.asset { ids.append(current.localIdentifier) }
        guard !ids.isEmpty else { return }
        let found = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        let valid = Set((0..<found.count).map { found.object(at: $0).localIdentifier })
        session.invalidateMissing(valid)
        preview?.libraryChanged(valid: valid)
        if session.selected.contains(where: \.unavailable) {
            export?.cancel()
            discardSelectionSnapshot()
            refreshSelection()
        }
    }

    func asset(_ path: IndexPath) -> PHAsset? {
        guard let result = source.assets, path.item > 0, path.item <= result.count else { return nil }
        return result.object(at: path.item - 1)
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        1 + (source.assets?.count ?? 0)
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
        guard let asset = asset(path) else {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "camera", for: path)
            cell.backgroundColor = .secondarySystemFill
            cell.isAccessibilityElement = true
            cell.accessibilityTraits = .button
            cell.accessibilityLabel = appending ? L10n.ui("返回拍摄") : L10n.ui("拍摄")
            cell.accessibilityIdentifier = "chat.album.camera"
            for child in [camera as UIView, cameraHint] {
                child.isUserInteractionEnabled = false
                child.frame = cell.bounds
                child.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                cell.contentView.addSubview(child)
            }
            if appending {
                let label = UILabel(frame: CGRect(x: 0, y: cell.bounds.midY + 22, width: cell.bounds.width, height: 26))
                label.textAlignment = .center
                label.text = L10n.ui("返回拍摄")
                label.font = .preferredFont(forTextStyle: .footnote)
                label.tag = 510
                cell.contentView.viewWithTag(510)?.removeFromSuperview()
                cell.contentView.addSubview(label)
            }
            return cell
        }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "photo", for: path) as! ChatAlbumPhotoCell
        let id = asset.localIdentifier
        cell.id = id
        let item = session.index(id).map { session.selected[$0] } ?? ChatAlbumItem(asset: asset)
        cell.thumbnail.show(item, via: source.manager, size: pixelSize)
        cell.sync(asset, session: session)
        cell.onCheck = { [weak self] in self?.toggle(asset) }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt path: IndexPath) {
        if path.item == 0 { Task { [weak self] in self?.updateCamera() } }
        if let cell = cell as? ChatAlbumPhotoCell, let asset = asset(path),
           cell.thumbnail.request == nil, cell.thumbnail.image == nil {
            let item = session.index(asset.localIdentifier).map { session.selected[$0] } ?? ChatAlbumItem(asset: asset)
            cell.thumbnail.show(item, via: source.manager, size: pixelSize)
        }
    }

    func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt path: IndexPath) {
        if path.item == 0 { camera.setActive(false) }
        (cell as? ChatAlbumPhotoCell)?.thumbnail.reset()
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt path: IndexPath) {
        collectionView.deselectItem(at: path, animated: false)
        if path.item == 0 {
            if appending { requestClose() } else { openCamera() }
            return
        }
        guard let asset = asset(path) else { return }
        guard asset.mediaType == .image else { config.feedback.warning(L10n.ui("暂不支持发送视频"), source: "chat.album"); return }
        guard !session.excluded.contains(asset.localIdentifier) else { config.feedback.warning(L10n.ui("此照片已添加"), source: "chat.album"); return }
        openPreview(asset)
    }

    private func toggle(_ asset: PHAsset) {
        if let index = session.index(asset.localIdentifier) {
            session.selected.remove(at: index)
            if let path = grid.visibleCells.first(where: { ($0 as? ChatAlbumPhotoCell)?.id == asset.localIdentifier }).flatMap({ grid.indexPath(for: $0) }) {
                grid.reloadItems(at: [path])
            }
        } else {
            ChatPhotoTiming.mark("select", config.timingID)
            var selected = ChatAlbumItem(asset: asset)
            let cell = grid.visibleCells.compactMap { $0 as? ChatAlbumPhotoCell }.first { $0.id == selected.id }
            if let thumb = cell?.thumbnail.image, !thumb.isSymbolImage { selected.senderThumbnail = thumb }
            do { try session.append([selected]) }
            catch { config.feedback.warning(session.limit == 1 ? L10n.ui("当前只能发送单张照片") : L10n.ui("最多选择 {1} 张", "\(session.limit)"), source: "chat.album"); return }
        }
        tabs.feedback.selectionChanged()
        month.alpha = 0
        refreshSelection()
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard scrollView === grid, expanded, overscroll > 0 else { return }
        targetContentOffset.pointee.y = 0
        snap(overscroll < distance / 2 && velocity.y > -0.65)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === grid, tabs.onAlbum else { return }
        if expanded && !compact && grid.isDragging {
            let offset = max(0, -scrollView.contentOffset.y)
            if offset != overscroll {
                overscroll = offset
                view.setNeedsLayout()
            }
        }
        guard let result = source.assets else { return }
        let items = grid.indexPathsForVisibleItems.map(\.item).filter { $0 > 0 }
        guard let first = items.min(), let last = items.max(), last <= result.count else { return }
        let span = conserveResources ? 0 : last - first + 1
        source.warm(max(0, first - 1 - span)..<min(result.count, last + span), pixelSize: pixelSize)
        guard expanded || detent >= 1 || compact,
              let date = result.object(at: first - 1).creationDate else { month.alpha = 0; return }
        let label = date.formatted(.dateTime.year().month(.wide))
        if label != previousMonth { monthLabel.text = label; previousMonth = label }
        month.alpha = 1
        fade?.cancel()
        fade = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
            UIView.animate(withDuration: 0.2) { self?.month.alpha = 0 }
        }
    }
}
