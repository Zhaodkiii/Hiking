import Observation
import UIKit
import AVFoundation
@preconcurrency import Photos

extension ChatAlbumController {
    func openCamera() {
        guard !stopped, presentedViewController == nil else { return }
        let remaining = session.limit - session.selected.count
        guard remaining > 0 else { config.feedback.warning(L10n.ui("已达到本次选择上限"), source: "chat.album"); return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined:
            Task { [weak self] in
                _ = await AVCaptureDevice.requestAccess(for: .video)
                self?.openCamera()
            }
            return
        case .restricted: config.feedback.warning(L10n.ui("此设备限制了相机访问"), source: "chat.album"); return
        case .authorized: break
        default:
            albumAlert(L10n.ui("未获相机访问权限"), action: L10n.ui("前往设置")) { [weak self] in self?.settings() }
            return
        }
        guard AVCaptureDevice.default(for: .video) != nil else { config.feedback.warning(L10n.ui("当前设备没有可用相机"), source: "chat.album"); return }
        camera.setActive(false)
        // Weakly track photos while the camera owns them. Removing a photo
        // from the in-camera rail releases its reservation for the next append.
        let additions = NSMapTable<UIImage, ChatAlbumOrigin>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
        var completed = false
        ChatPhotoTiming.mark("camera", config.timingID)
        let screen = ChatCameraBridge.camera(limit: remaining, feedback: config.feedback) { [weak self] available, reply in
            guard let self, !self.stopped, available > 0, var host = self.presentedViewController else { reply([]); return }
            while let child = host.presentedViewController, !child.isBeingDismissed, !(child is UIAlertController) {
                host = child
            }
            let append = ChatAlbumController(config: ChatAlbumPicker(roomType: self.config.roomType, limit: available, caption: "", categories: [], onSend: { _,_,_,_,_ in throw ChatAlbumFailure.unavailable }, onCancel: {}, feedback: self.config.feedback))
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
            } catch { self.config.feedback.error(error.localizedDescription, source: "chat.album") }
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

    func recordSendTap() {
        guard !appending else { return }
        ChatPhotoTiming.mark("send_tap", config.timingID, n: session.selected.count)
    }

    func commit() {
        guard !stopped, !handedOff, export == nil, !session.selected.isEmpty else { return }
        revalidate()
        guard session.selected.count <= config.limit else { config.feedback.warning(L10n.ui("会话图片权限已改变，请重新选择"), source: "chat.album"); return }
        guard !session.selected.contains(where: \.unavailable) else { config.feedback.warning(ChatAlbumFailure.permission.localizedDescription, source: "chat.album"); return }
        if !appending, let handoff = config.handoff {
            handoff(self)
            return
        }
        let overlay = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        overlay.frame = view.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let title = UILabel()
        title.font = .preferredFont(forTextStyle: .headline)
        title.textAlignment = .center
        let progress = UIProgressView(progressViewStyle: .default)
        let cancel = UIButton.albumButton(L10n.ui("取消")) { [weak self] in self?.export?.cancel() }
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
                    title.text = L10n.ui("正在准备照片  {1} / {2}", "\(i + 1)", "\(items.count)")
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
                    title.text = L10n.ui("正在保存待发照片")
                    try await config.onSend(payload, session.caption, session.original, session.grouped, items.map { $0.asset == nil ? "camera" : "album" })
                    discardSelectionSnapshot()
                }
            } catch is CancellationError {
                return
            } catch ChatAlbumFailure.animated {
                albumAlert(ChatAlbumFailure.animated.localizedDescription, action: L10n.ui("使用静态画面")) { [weak self] in
                    self?.session.selected[index].acceptsStill = true
                    self?.commit()
                }
            } catch {
                albumAlert(ChatAttachmentError.message(error), action: L10n.ui("重试")) { [weak self] in self?.commit() }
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

/// The composer, not the transient photo sheet, owns a confirmed selection.
/// No network request is made before the local message transaction succeeds.
@MainActor @Observable
final class ChatAlbumPreparation {
    private(set) var progress: Double = 0
    private(set) var label = ""
    private(set) var committing = false
    private(set) var failure: String?
    private(set) var task: Task<Void, Never>?
    private var recovery: ChatAlbumSession?
    private var animatedID: String?
    private var recoveryFiles = [UUID]()
    private var roomID = ""
    private var epoch: UUID?
    private var origin: ChatRoom?

    func belongs(to room: ChatRoom, epoch: UUID) -> Bool {
        self.epoch == epoch && roomID == room.id && room.visibilityRevision == origin?.visibilityRevision
            && room.team?.membershipEpoch == origin?.team?.membershipEpoch
    }

    func cancel() {
        if !committing { task?.cancel() }
    }

    func clear() {
        cancel()
        recovery = nil
        recoveryFiles = []
        failure = nil
        epoch = nil
        origin = nil
    }

    @discardableResult
    func start(_ picker: ChatAlbumController, room: ChatRoom, epoch: UUID,
               runtime: ChatRuntime? = nil, metadata: ChatSend? = nil,
               validate: @escaping () -> Bool,
               submit: @escaping ([Data], String, Bool, Bool, [String]) async throws -> Void) -> Bool {
        guard task == nil, !picker.handedOff, !picker.appending, !picker.stopped, validate(),
              picker.config.roomID == room.id, !picker.session.selected.isEmpty,
              picker.session.selected.count <= room.chatImageLimit else { return false }
        let session = ChatAlbumSession(limit: picker.session.limit, caption: picker.session.caption)
        session.selected = picker.session.selected
        session.original = picker.session.original
        session.grouped = picker.session.grouped
        let client = metadata?.clientMessageId.lowercased()
        var requests: [PHImageRequestID] = []
        if let runtime, let metadata, let client {
            let items = session.selected
            let caption = session.caption.trimmingCharacters(in: .whitespacesAndNewlines)
            let kind = items.count > 1 ? "album" : (caption.isEmpty ? "image" : "image_text")
            let date = Date().ISO8601Format()
            var row = ChatMessage(id: client, roomId: room.id, version: 0, publishSeq: "0",
                                  mine: true, clientMessageId: client, kind: kind, schemaVersion: 1,
                                  body: caption.isEmpty ? nil : caption, identity: metadata.presenceSnapshot?.identity,
                                  submittedAt: date, publishedAt: date, expiresAt: Date.distantFuture.ISO8601Format())
            if items.count > 1 {
                row.presentation = session.grouped ? (items.count == 4 ? "grid" : "stack") : "rows"
            }
            if let target = metadata.replyToId {
                let original = runtime.messages.first { $0.id == target }
                row.replyTo = ChatReply(id: target, available: original != nil, excerpt: original?.body.map { String($0.prefix(64)) })
            }
            row.topic = room.places?.first(where: { $0.id == metadata.topicPlaceId }).map { ChatTopic(id: $0.id, name: $0.name) }
            row.attachments = items.enumerated().map { i, item in
                let size = item.rendered?.size
                return ChatAttachment(id: client + "/" + String(i), source: item.asset == nil ? "camera" : "album",
                                      width: size.map { max(1, Int($0.width)) } ?? item.asset?.pixelWidth ?? 1,
                                      height: size.map { max(1, Int($0.height)) } ?? item.asset?.pixelHeight ?? 1,
                                      ordinal: i)
            }
            let frames = items.map { $0.rendered ?? $0.senderThumbnail }
            runtime.stagePhotos(row, previews: frames) { [weak self] in self?.cancel() }
            // Offscreen restored selections may not have a grid cell. Never block on iCloud here.
            for (i, item) in items.enumerated() where frames[i] == nil && !item.edited {
                guard let asset = item.asset else { continue }
                let options = PHImageRequestOptions()
                options.deliveryMode = .fastFormat
                options.isNetworkAccessAllowed = false
                requests.append(PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 480, height: 480),
                    contentMode: .aspectFit, options: options) { [weak runtime] image, _ in
                    guard let image else { return }
                    Task { @MainActor in
                        guard let runtime, runtime.generation == epoch, runtime.activeRoom?.id == room.id,
                              runtime.imagePreviews[i == 0 ? client : client + "/" + String(i)] == nil else { return }
                        runtime.stageThumbnail(image, client: client, index: i)
                    }
                })
            }
        }
        picker.restoreWork?.cancel()
        picker.saveSelectionOnBackground()
        ChatPhotoTiming.mark("snapshot_wait", picker.config.timingID)
        let snapshot = picker.draftWork
        picker.handedOff = true
        picker.view.isUserInteractionEnabled = false
        roomID = room.id
        origin = room
        self.epoch = epoch
        progress = 0
        committing = false
        failure = nil
        animatedID = nil
        label = L10n.ui("正在准备照片")
        let background = UIApplication.shared.beginBackgroundTask(withName: "Prepare chat photos") { [weak self] in
            self?.cancel()
        }
        task = Task { [self] in
            defer {
                for id in requests { PHImageManager.default().cancelImageRequest(id) }
                if let client { runtime?.discardStagedPhotos(client) }
                if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
                committing = false
                task = nil
            }
            // A late snapshot write must never resurrect an already enqueued album.
            await snapshot?.value
            ChatPhotoTiming.mark("snapshot_done", picker.config.timingID)
            let files = picker.draftFiles
            var index = 0
            do {
                var payload: [Data] = []
                let count = session.selected.count
                for (i, item) in session.selected.enumerated() {
                    index = i
                    try Task.checkCancellation()
                    guard validate() else { throw ChatFailure.stale }
                    label = L10n.ui("正在准备照片 {1}/{2}", "\(i + 1)", "\(count)")
                    ChatPhotoTiming.mark("read_begin", picker.config.timingID, n: i)
                    let image = try await ChatAlbumMedia.image(item, edge: session.original ? nil : 2048) { [weak self] value in
                        guard let self, self.task != nil, !self.committing else { return }
                        self.progress = max(self.progress, (Double(i) + value) / Double(count))
                    }
                    ChatPhotoTiming.mark("encode_begin", picker.config.timingID, n: i)
                    payload.append(try await ChatAlbumMedia.encode(image, original: session.original))
                    ChatPhotoTiming.mark("encode_done", picker.config.timingID, n: payload.last?.count ?? 0)
                    if let runtime, let client, let encoded = payload.last,
                       let thumb = await HikingImageDecoder.shared.image(encoded, pixels: 480), validate() {
                        runtime.stageThumbnail(thumb, client: client, index: i)
                    }
                    progress = Double(i + 1) / Double(count)
                }
                try Task.checkCancellation()
                let ids = session.selected.compactMap { $0.asset?.localIdentifier }
                if !ids.isEmpty, PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).count != ids.count {
                    throw ChatAlbumFailure.permission
                }
                guard validate() else { throw ChatFailure.stale }
                committing = true
                if let client { runtime?.cancelPreparation[client] = nil }
                label = L10n.ui("正在保存待发照片")
                try await submit(payload, session.caption, session.original, session.grouped,
                                 session.selected.map { $0.asset == nil ? "camera" : "album" })
                // ChatStore.enqueue removes the sealed draft in the outbox transaction.
                if let store = picker.config.draftStore {
                    await ChatAlbumSnapshot.remove(files, root: store.selectionDirectory)
                }
            } catch {
                guard belongs(to: room, epoch: epoch), validate() else { return }
                ChatPhotoTiming.mark("prepare_failed", picker.config.timingID)
                if case ChatAlbumFailure.animated = error { animatedID = session.selected[index].id }
                recovery = session
                recoveryFiles = files
                failure = error is CancellationError ? L10n.ui("已暂停发送，照片已保留") : ChatAttachmentError.message(error)
            }
        }
        return true
    }

    func restore(_ picker: ChatAlbumController, room: ChatRoom, epoch: UUID) -> Bool {
        guard belongs(to: room, epoch: epoch), let recovery, picker.config.roomID == room.id,
              picker.session.selected.isEmpty else { return false }
        picker.session.selected = recovery.selected
        picker.session.caption = recovery.caption
        picker.session.original = recovery.original
        picker.session.grouped = recovery.grouped
        picker.draftFiles = recoveryFiles
        picker.revalidate()
        picker.refreshSelection()
        let animated = animatedID
        clear()
        if let animated {
            picker.albumAlert(ChatAlbumFailure.animated.localizedDescription, action: L10n.ui("使用静态画面")) { [weak picker] in
                guard let picker, let index = picker.session.index(animated) else { return }
                picker.session.selected[index].acceptsStill = true
                picker.commit()
            }
        }
        return true
    }
}
