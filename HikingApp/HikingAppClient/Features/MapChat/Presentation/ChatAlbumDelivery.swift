import UIKit
import AVFoundation
@preconcurrency import Photos

extension ChatAlbumController {
    func openCamera() {
        guard !stopped, presentedViewController == nil else { return }
        let remaining = session.limit - session.selected.count
        guard remaining > 0 else { albumAlert("已达到本次选择上限"); return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined:
            Task { [weak self] in
                _ = await AVCaptureDevice.requestAccess(for: .video)
                self?.openCamera()
            }
            return
        case .restricted: albumAlert("此设备限制了相机访问"); return
        case .authorized: break
        default:
            albumAlert("未获相机访问权限", action: "前往设置") { [weak self] in self?.settings() }
            return
        }
        guard AVCaptureDevice.default(for: .video) != nil else { albumAlert("当前设备没有可用相机"); return }
        camera.setActive(false)
        // Weakly track photos while the camera owns them. Removing a photo
        // from the in-camera rail releases its reservation for the next append.
        let additions = NSMapTable<UIImage, ChatAlbumOrigin>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
        var completed = false
        let screen = ChatCameraBridge.camera(limit: remaining) { [weak self] available, reply in
            guard let self, !self.stopped, available > 0, var host = self.presentedViewController else { reply([]); return }
            while let child = host.presentedViewController, !child.isBeingDismissed, !(child is UIAlertController) {
                host = child
            }
            let append = ChatAlbumController(config: ChatAlbumPicker(roomType: self.config.roomType, limit: available, caption: "", categories: [], onCategory: { _ in }, onSend: { _,_,_,_,_ in throw ChatAlbumFailure.unavailable }, onCancel: {}))
            append.session.excluded = Set(self.session.selected.map(\.id) + (additions.objectEnumerator()?.allObjects as? [ChatAlbumOrigin] ?? []).map { $0.item.id })
            append.expanded = self.expanded
            append.source.collection = self.source.collection
            append.source.offsets = self.source.offsets
            append.source.offsets[self.source.key] = self.grid.contentOffset.y
            append.returningToCamera = { [weak append] items in
                guard let append, !append.stopped else { return }
                let photos = items.compactMap { item -> UIImage? in
                    guard let image = item.rendered else { return nil }
                    additions.setObject(ChatAlbumOrigin(item), forKey: image)
                    return image
                }
                append.stop()
                append.dismiss(animated: true) { reply(photos) }
            }
            // Confirmation menus dismiss asynchronously. Wait for the presenter
            // to be free instead of presenting from a disappearing alert.
            Task { @MainActor [weak host, weak self] in
                for _ in 0..<60 {
                    guard let host, let self, !self.stopped, !host.isBeingDismissed else { reply([]); return }
                    if host.presentedViewController == nil, host.viewIfLoaded?.window != nil {
                        host.present(append, animated: true)
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(20))
                }
                reply([])
            }
        } completion: { [weak self] photos in
            guard let self, !completed, !self.stopped else { return }
            completed = true
            self.updateCamera()
            guard !photos.isEmpty else { return }
            let items = photos.map { image -> ChatAlbumItem in
                let identity = ChatCameraBridge.source(of: image) ?? image
                if var item = additions.object(forKey: identity)?.item {
                    item.edited = item.edited || identity !== image
                    item.rendered = item.edited ? image : nil
                    return item
                }
                return ChatAlbumItem(capture: image)
            }
            do {
                try self.session.append(items)
                self.revalidate()
                self.refreshSelection()
                self.openPreview(nil, at: items.first)
            } catch { self.albumAlert(error.localizedDescription) }
        }
        present(screen, animated: true)
    }

    func openPreview(_ asset: PHAsset?, at item: ChatAlbumItem? = nil) {
        guard presentedViewController == nil else { return }
        let start = asset.map { asset in
            session.index(asset.localIdentifier).map { session.selected[$0] } ?? ChatAlbumItem(asset: asset)
        } ?? item ?? session.selected.first
        guard let start else { return }
        camera.setActive(false)
        present(ChatAlbumPreview(album: self, item: start, selectedOnly: asset == nil), animated: true)
    }

    func commit() {
        guard !stopped, export == nil, !session.selected.isEmpty else { return }
        revalidate()
        guard session.selected.count <= config.limit else { albumAlert("会话图片权限已改变，请重新选择"); return }
        guard !session.selected.contains(where: \.unavailable) else { albumAlert(ChatAlbumFailure.permission.localizedDescription); return }
        let overlay = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        overlay.frame = view.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let title = UILabel()
        title.font = .preferredFont(forTextStyle: .headline)
        title.textAlignment = .center
        let progress = UIProgressView(progressViewStyle: .default)
        let cancel = UIButton.albumButton("取消") { [weak self] in self?.export?.cancel() }
        let box = UIStackView(arrangedSubviews: [title, progress, cancel])
        box.axis = .vertical
        box.spacing = 20
        box.translatesAutoresizingMaskIntoConstraints = false
        overlay.contentView.addSubview(box)
        NSLayoutConstraint.activate([
            box.centerYAnchor.constraint(equalTo: overlay.contentView.centerYAnchor),
            box.centerXAnchor.constraint(equalTo: overlay.contentView.centerXAnchor),
            box.widthAnchor.constraint(equalTo: overlay.contentView.widthAnchor, multiplier: 0.66)
        ])
        view.addSubview(overlay)
        export = Task { [weak self] in
            guard let self else { return }
            defer {
                overlay.removeFromSuperview()
                export = nil
            }
            var index = 0
            do {
                var payload: [Data] = []
                var items = session.selected
                for i in items.indices {
                    index = i
                    try Task.checkCancellation()
                    title.text = "正在准备照片  \(i + 1) / \(items.count)"
                    progress.progress = 0
                    let image = try await ChatAlbumMedia.image(items[i], edge: appending ? 6000 : session.original ? nil : 2048) { value in
                        progress.progress = Float(value)
                    }
                    if appending { items[i].rendered = image }
                    else { payload.append(try await ChatAlbumMedia.encode(image, original: session.original)) }
                    progress.progress = 1
                }
                revalidate()
                try Task.checkCancellation()
                guard !stopped, !session.selected.contains(where: \.unavailable) else { throw ChatAlbumFailure.permission }
                cancel.isHidden = true
                if let returningToCamera { returningToCamera(items) }
                else {
                    title.text = "正在保存待发照片"
                    try await config.onSend(payload, session.caption, session.original, session.grouped, items.map { $0.asset == nil ? "camera" : "album" })
                    discardSelectionSnapshot()
                }
            } catch is CancellationError {
                return
            } catch ChatAlbumFailure.tooLarge {
                albumAlert(ChatAlbumFailure.tooLarge.localizedDescription, action: "改用标准质量") { [weak self] in
                    self?.session.original = false
                    self?.refreshSelection()
                    self?.commit()
                }
            } catch ChatAlbumFailure.animated {
                albumAlert(ChatAlbumFailure.animated.localizedDescription, action: "使用静态画面") { [weak self] in
                    self?.session.selected[index].acceptsStill = true
                    self?.commit()
                }
            } catch {
                albumAlert(error.localizedDescription, action: "重试") { [weak self] in self?.commit() }
            }
        }
    }
}

private final class ChatAlbumOrigin {
    let item: ChatAlbumItem

    init(_ item: ChatAlbumItem) {
        var metadata = item
        metadata.rendered = nil
        self.item = metadata
    }
}
