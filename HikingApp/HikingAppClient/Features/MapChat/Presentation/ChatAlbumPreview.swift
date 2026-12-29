import UIKit
@preconcurrency import Photos

final class ChatAlbumPreview: UIViewController, UIScrollViewDelegate, UITextFieldDelegate {
    weak var album: ChatAlbumController?
    private let session: ChatAlbumSession
    private let selectedOnly: Bool
    private let appending: Bool
    var current: ChatAlbumItem
    private let zoom = UIScrollView()
    private let image = UIImageView()
    private let rail = UIScrollView()
    private let progress = UIProgressView(progressViewStyle: .default)
    private let caption = UITextField()
    private let titleLabel = UILabel()
    private let recipient = UIButton(type: .system)
    private let tools = UIStackView()
    private var reading: Task<Void, Never>?
    private var dragIndex: Int?
    private var changing = false
    private var retry = false
    private var keyboardHeight: CGFloat = 0
    private lazy var check = UIButton.albumButton("") { [weak self] in self?.toggle() }
    private lazy var edit = UIButton.albumButton(L10n.ui("编辑")) { [weak self] in self?.editCurrent() }
    private lazy var back = UIButton.albumButton(L10n.ui("返回")) { [weak self] in self?.finish(false) }
    private lazy var confirm = UIButton.albumButton("") { [weak self] in self?.finish(true) }
    private lazy var transfer: UIButton = UIButton.albumButton(L10n.ui("取消下载")) { [weak self] in
        guard let self else { return }
        if self.retry { self.display() }
        else {
            self.cancel()
            self.retry = true
            self.transfer.setTitle(L10n.ui("重新下载"), for: .normal)
        }
    }

    init(album: ChatAlbumController, item: ChatAlbumItem, selectedOnly: Bool) {
        self.album = album
        self.current = item
        session = album.session
        appending = album.appending
        self.selectedOnly = selectedOnly
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        overrideUserInterfaceStyle = .dark
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.tintColor = .white
        zoom.maximumZoomScale = 6
        zoom.delegate = self
        zoom.contentInsetAdjustmentBehavior = .never
        image.contentMode = .scaleAspectFit
        zoom.addSubview(image)
        rail.showsHorizontalScrollIndicator = false
        rail.contentInsetAdjustmentBehavior = .never
        titleLabel.textAlignment = .center
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.textColor = .white
        recipient.accessibilityIdentifier = "chat.album.preview.recipient"
        recipient.titleLabel?.font = .preferredFont(forTextStyle: .footnote)
        recipient.titleLabel?.lineBreakMode = .byTruncatingMiddle
        recipient.titleLabel?.adjustsFontForContentSizeCategory = true
        recipient.addAction(UIAction { [weak self] _ in
            guard let self, let album = self.album else { return }
            album.config.feedback.info(L10n.ui("发送给 ") + album.config.roomTitle, source: "chat.album")
        }, for: .touchUpInside)
        refreshRecipient()
        caption.borderStyle = .roundedRect
        caption.placeholder = L10n.ui("添加配文")
        caption.text = session.caption
        caption.delegate = self
        caption.returnKeyType = .done
        caption.isHidden = appending
        caption.addAction(UIAction { [weak self] _ in
            guard let self, self.caption.markedTextRange == nil else { return }
            self.session.caption = self.caption.text ?? ""
        }, for: .editingChanged)
        confirm.configuration = .prominentGlass()
        confirm.tintColor = .systemBlue
        tools.distribution = .fillEqually
        [edit, confirm].forEach(tools.addArrangedSubview)
        [zoom, rail, caption, tools, titleLabel, recipient, back, check, progress, transfer].forEach(view.addSubview)
        let tap = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
        tap.numberOfTapsRequired = 2
        zoom.addGestureRecognizer(tap)
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swipe(_:)))
            swipe.direction = direction
            zoom.addGestureRecognizer(swipe)
        }
        let reorder = UILongPressGestureRecognizer(target: self, action: #selector(reorder(_:)))
        reorder.minimumPressDuration = 0.34
        rail.addGestureRecognizer(reorder)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboard(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        display()
    }

    func refreshRecipient() {
        let name = album?.config.roomTitle ?? ""
        recipient.isHidden = appending || name.isEmpty
        recipient.setTitle(L10n.ui("发送给 ") + name, for: .normal)
        viewIfLoaded?.setNeedsLayout()
    }

    @objc private func keyboard(_ note: Notification) {
        guard let rect = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect, let window = view.window else { return }
        let local = view.convert(rect, from: window.screen.coordinateSpace)
        keyboardHeight = local.maxY >= view.bounds.maxY ? max(0, view.bounds.maxY - local.minY) : 0
        view.setNeedsLayout()
        UIView.animate(withDuration: note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25) {
            self.view.layoutIfNeeded()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaInsets
        let width = view.bounds.width
        let left = max(14, safe.left)
        let inner = width - left * 2
        let short = view.bounds.height < 520
        let bottom = view.bounds.height - max(safe.bottom, keyboardHeight) - 5
        back.frame = CGRect(x: left, y: safe.top, width: 56, height: 44)
        titleLabel.frame = CGRect(x: left + 74, y: safe.top, width: inner - 148, height: 44)
        check.frame = CGRect(x: width - left - 76, y: safe.top, width: 76, height: 44)
        tools.frame = CGRect(x: left, y: bottom - 48, width: inner, height: 48)
        caption.frame = CGRect(x: left, y: tools.frame.minY - 48, width: inner, height: 40)
        recipient.frame = CGRect(x: left, y: caption.frame.minY - 40, width: inner, height: 40)
        let railBottom = appending ? tools.frame.minY : recipient.isHidden ? caption.frame.minY : recipient.frame.minY
        rail.frame = CGRect(x: left, y: railBottom - 62, width: inner, height: 58)
        rail.isHidden = session.selected.isEmpty || (keyboardHeight > 0 && short)
        let end = rail.isHidden ? railBottom : rail.frame.minY
        zoom.frame = CGRect(x: 0, y: back.frame.maxY, width: width, height: max(0, end - back.frame.maxY))
        if zoom.zoomScale == 1 {
            image.frame = CGRect(origin: .zero, size: zoom.bounds.size)
            zoom.contentSize = zoom.bounds.size
        }
        progress.frame = CGRect(x: left, y: zoom.frame.midY, width: inner, height: 4)
        transfer.frame = CGRect(x: left, y: zoom.frame.midY + 8, width: inner, height: 44)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { image }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool { textField.resignFirstResponder(); return true }

    @objc private func doubleTap(_ gesture: UITapGestureRecognizer) {
        if zoom.zoomScale > 1 { zoom.setZoomScale(1, animated: true); return }
        let p = gesture.location(in: image)
        let size = CGSize(width: zoom.bounds.width/3, height: zoom.bounds.height/3)
        zoom.zoom(to: CGRect(x: p.x - size.width/2, y: p.y - size.height/2, width: size.width, height: size.height), animated: true)
    }

    @objc private func swipe(_ gesture: UISwipeGestureRecognizer) {
        guard zoom.zoomScale == 1, !changing else { return }
        let delta = gesture.direction == .left ? 1 : -1
        if selectedOnly, let i = session.index(current.id) {
            if session.selected.indices.contains(i + delta) { current = session.selected[i + delta]; display() }
        } else if let asset = current.asset, let result = album?.source.assets {
            var index = result.index(of: asset)
            guard index != NSNotFound else { return }
            index += delta
            while index >= 0 && index < result.count {
                let next = result.object(at: index)
                if next.mediaType == .image && !session.excluded.contains(next.localIdentifier) {
                    current = session.index(next.localIdentifier).map { session.selected[$0] } ?? ChatAlbumItem(asset: next)
                    display()
                    return
                }
                index += delta
            }
        }
    }

    private func sync() {
        let index = session.index(current.id)
        titleLabel.text = index.map { "\($0 + 1) / \(session.selected.count)" } ?? L10n.ui("预览")
        check.setTitle(index == nil ? L10n.ui("选择") : L10n.ui("移除"), for: .normal)
        check.isEnabled = index != nil || (!current.unavailable && session.selected.count < session.limit)
        edit.isEnabled = !current.unavailable && image.image != nil && check.isEnabled
        confirm.configuration?.title = session.selected.isEmpty ? L10n.ui("完成") : (appending ? L10n.ui("添加") : L10n.ui("发送")) + "(\(session.selected.count))"
        confirm.isEnabled = !session.selected.contains(where: \.unavailable)
        rail.subviews.filter { $0 is UIButton }.forEach { $0.removeFromSuperview() }
        for (i, item) in session.selected.enumerated() {
            let button = UIButton.albumButton("") { [weak self] in
                guard let self, let idx = self.session.index(item.id) else { return }
                self.current = self.session.selected[idx]
                self.display()
            }
            button.frame = CGRect(x: CGFloat(i) * 59, y: 2, width: 53, height: 53)
            button.layer.cornerRadius = 7
            button.clipsToBounds = true
            button.tag = i
            button.layer.borderColor = UIColor.systemBlue.cgColor
            button.layer.borderWidth = item.id == current.id ? 3 : 0
            let thumbnail = ChatAlbumThumbnail(frame: button.bounds)
            if let manager = album?.source.manager { thumbnail.show(item, via: manager, size: CGSize(width: 160, height: 160)) }
            button.addSubview(thumbnail)
            button.accessibilityLabel = L10n.ui("第 {1} 张", "\(i + 1)") + (item.edited ? L10n.ui("，已编辑") : "") + (item.unavailable ? L10n.ui("，不可用") : "")
            button.accessibilityCustomActions = [(-1, L10n.ui("上移")), (1, L10n.ui("下移"))].compactMap { direction, name in
                guard session.selected.indices.contains(i + direction) else { return nil }
                return UIAccessibilityCustomAction(name: name) { [weak self] _ in
                    self?.session.move(from: i, to: i + direction)
                    self?.sync()
                    return true
                }
            }
            rail.addSubview(button)
        }
        rail.contentSize = CGSize(width: CGFloat(session.selected.count) * 59, height: 56)
        if let index { rail.scrollRectToVisible(CGRect(x: CGFloat(index) * 59, y: 0, width: 59, height: 56), animated: false) }
        view.setNeedsLayout()
    }

    @objc private func reorder(_ gesture: UILongPressGestureRecognizer) {
        let location = gesture.location(in: rail)
        let slot = Int(max(0, location.x) / 59)
        switch gesture.state {
        case .began:
            guard session.selected.indices.contains(slot) else { return }
            dragIndex = slot
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .changed:
            guard let dragIndex else { return }
            if location.x > rail.bounds.maxX - 18 { rail.contentOffset.x = max(0, min(rail.contentSize.width - rail.bounds.width, rail.contentOffset.x + 12)) }
            else if location.x < rail.bounds.minX + 18 { rail.contentOffset.x = max(0, rail.contentOffset.x - 12) }
            for case let button as UIButton in rail.subviews {
                if button.tag == dragIndex { rail.bringSubviewToFront(button); button.center.x = location.x; button.alpha = 0.8; break }
            }
        case .ended:
            if let dragIndex {
                ChatPhotoTiming.mark("reorder", album?.config.timingID ?? "")
                session.move(from: dragIndex, to: min(session.selected.count - 1, slot))
            }
            dragIndex = nil
            sync()
        default: dragIndex = nil; sync()
        }
    }

    func cancel() {
        reading?.cancel()
        reading = nil
        progress.isHidden = true
    }

    private func display() {
        cancel()
        zoom.setZoomScale(1, animated: false)
        image.image = nil
        sync()
        retry = false
        transfer.isHidden = current.unavailable
        transfer.setTitle(L10n.ui("取消下载"), for: .normal)
        progress.isHidden = current.unavailable
        progress.progress = 0
        if current.unavailable { titleLabel.text = L10n.ui("照片已失效，请移除"); return }
        let item = current
        reading = Task { [weak self] in
            do {
                let result = try await ChatAlbumMedia.image(item, edge: 2560) { [weak self] value in
                    if self?.current.id == item.id { self?.progress.progress = Float(value) }
                }
                guard let self, !Task.isCancelled, current.id == item.id else { return }
                image.image = result
                if !item.edited, item.asset != nil,
                   let frame = await result.byPreparingThumbnail(ofSize: CGSize(width: 480, height: 480)),
                   !Task.isCancelled, current.id == item.id, !current.edited {
                    current.senderThumbnail = frame
                    if let i = session.index(item.id), !session.selected[i].edited {
                        session.selected[i].senderThumbnail = frame
                    }
                }
                guard !Task.isCancelled, current.id == item.id else { return }
                progress.isHidden = true
                transfer.isHidden = true
                edit.isEnabled = check.isEnabled
            } catch ChatAlbumFailure.animated {
                guard let self, !Task.isCancelled else { return }
                cancel()
                retry = true
                transfer.setTitle(L10n.ui("使用静态画面"), for: .normal)
                current.acceptsStill = true
                titleLabel.text = L10n.ui("动图只发送静帧")
            } catch {
                guard let self, !Task.isCancelled else { return }
                cancel()
                retry = true
                transfer.setTitle(L10n.ui("下载中断，点此重试"), for: .normal)
            }
        }
    }

    private func toggle() {
        ChatPhotoTiming.mark("select", album?.config.timingID ?? "")
        if let i = session.index(current.id) {
            session.selected.remove(at: i)
            if selectedOnly || current.asset == nil || current.edited || current.unavailable {
                guard !session.selected.isEmpty else { finish(false); return }
                current = session.selected[min(i, session.selected.count - 1)]
                display()
                return
            }
        } else {
            do { try session.append([current]) }
            catch { album?.config.feedback.error(error.localizedDescription, source: "chat.album"); return }
        }
        sync()
    }

    private func editCurrent() {
        ChatPhotoTiming.mark("edit", album?.config.timingID ?? "")
        guard !changing, let album, !album.stopped else { return }
        changing = true
        edit.isEnabled = false
        let item = current
        reading = Task { [weak self] in
            do {
                let result = try await ChatAlbumMedia.image(item, edge: 6000, progress: { _ in })
                guard let self, !Task.isCancelled, current.id == item.id else { return }
                let editor = ChatCameraBridge.editor(image: result, feedback: album.config.feedback) { [weak self] edited in
                    guard let self, self.current.id == item.id else { return }
                    self.changing = false
                    self.edit.isEnabled = true
                    guard let edited, !self.current.unavailable else { return }
                    self.current.rendered = edited
                    self.current.edited = true
                    if let i = self.session.index(item.id) { self.session.selected[i] = self.current }
                    else {
                        do { try self.session.append([self.current]) }
                        catch { self.album?.config.feedback.error(error.localizedDescription, source: "chat.album"); return }
                    }
                    self.display()
                }
                present(editor, animated: true)
            } catch {
                self?.changing = false
                self?.edit.isEnabled = true
                if !Task.isCancelled { self?.album?.config.feedback.error(error.localizedDescription, source: "chat.album") }
            }
        }
    }

    func libraryChanged(valid: Set<String>) {
        guard current.asset != nil && !valid.contains(current.id) else { sync(); return }
        current.unavailable = true
        current.rendered = nil
        image.image = nil
        cancel()
        if let presentedViewController {
            presentedViewController.dismiss(animated: false) { [weak self] in self?.finish(false) }
        } else { finish(false) }
    }

    private func finish(_ send: Bool) {
        guard caption.markedTextRange == nil else { return }
        if send && !appending && !session.selected.isEmpty { album?.recordSendTap() }
        session.caption = caption.text ?? ""
        cancel()
        dismiss(animated: true) { [weak album] in
            guard let album, !album.stopped else { return }
            album.grid.reloadItems(at: album.grid.indexPathsForVisibleItems.filter { $0.item > 0 })
            album.refreshSelection()
            album.updateCamera()
            if send { album.commit() }
        }
    }
}
