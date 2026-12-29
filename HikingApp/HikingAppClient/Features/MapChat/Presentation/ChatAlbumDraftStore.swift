import UIKit
@preconcurrency import Photos

nonisolated struct ChatAlbumSnapshot: Codable, Sendable {
    struct Item: Codable, Sendable {
        let id: String
        let fromLibrary: Bool
        let edited: Bool
        let acceptsStill: Bool
        let file: UUID?
    }

    let items: [Item]
    let caption: String
    let baseCaption: String
    let original: Bool
    let grouped: Bool
    let album: String
    let offset: Double
    let expanded: Bool

    @concurrent static func write(_ data: Data, root: URL, id: UUID) async throws {
        try Task.checkCancellation()
        try HikingFiles.prepare(root)
        try HikingFiles.write(data, to: root.appending(path: id.uuidString))
    }

    @concurrent static func read(_ id: UUID, root: URL) async throws -> UIImage {
        let data = try HikingFiles.read(root.appending(path: id.uuidString))
        guard let image = UIImage(data: data) else { throw ChatAlbumFailure.unavailable }
        return image
    }

    @concurrent static func remove(_ ids: [UUID], root: URL) async {
        for id in ids { try? FileManager.default.removeItem(at: root.appending(path: id.uuidString)) }
    }

    @concurrent static func sweep(root: URL) async {
        guard let files = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for file in files {
            guard UUID(uuidString: file.lastPathComponent) != nil,
                  let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  date.timeIntervalSinceNow < -900 else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }
}

extension ChatAlbumController {
    func restoreSelectionIfNeeded() {
        guard isViewLoaded, view.window != nil, !stopped, !appending, !didRestore, session.limit > 0,
              !config.roomID.isEmpty else { return }
        if config.restorePending?(self) == true { didRestore = true; return }
        guard let store = config.draftStore else { return }
        didRestore = true
        let room = config.roomID
        restoreWork = Task { [weak self] in
            defer { self?.restoreWork = nil }
            await ChatAlbumSnapshot.sweep(root: store.selectionDirectory)
            guard let data = try? await store.restoreAlbum(room),
                  let saved = try? JSONDecoder().decode(ChatAlbumSnapshot.self, from: data),
                  saved.items.count <= 9,
                  let self, !Task.isCancelled, !self.stopped, self.config.roomID == room else { return }
            draftFiles = saved.items.compactMap(\.file)
            var items: [ChatAlbumItem] = []
            for row in saved.items {
                let photo: PHAsset? = row.fromLibrary && source.allowed
                    ? PHAsset.fetchAssets(withLocalIdentifiers: [row.id], options: nil).firstObject : nil
                var processed: UIImage?
                if let file = row.file, !row.fromLibrary || photo != nil {
                    processed = try? await ChatAlbumSnapshot.read(file, root: store.selectionDirectory)
                }
                guard !Task.isCancelled else { return }
                items.append(ChatAlbumItem(restoring: row, asset: photo, rendered: processed))
            }
            guard session.selected.isEmpty, presentedViewController == nil, !stopped,
                  session.caption == config.caption, !Task.isCancelled, config.roomID == room else { return }
            session.selected = items
            let inputChanged = saved.baseCaption != config.caption
            session.caption = inputChanged ? config.caption : saved.caption
            session.original = saved.original
            session.grouped = saved.grouped
            expanded = saved.expanded
            if source.allowed, !saved.album.isEmpty {
                source.collection = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [saved.album], options: nil).firstObject
            }
            source.offsets[source.key] = max(0, saved.offset)
            refreshLibrary(switched: true)
            refreshSelection()
            if session.selected.contains(where: \.unavailable) {
                discardSelectionSnapshot()
                config.feedback.warning(L10n.ui("有照片无法恢复，请在预览中移除后再发送"), source: "chat.album")
            } else if items.count > min(config.limit, session.limit) {
                config.feedback.warning(L10n.ui("当前会话可发送的照片数量已变化，请在预览中移除多余照片"), source: "chat.album")
            } else if inputChanged && saved.caption != saved.baseCaption && saved.caption != config.caption {
                albumAlert(L10n.ui("已保留当前文字草稿，可复制之前的照片配文"), action: L10n.ui("复制配文")) {
                    UIPasteboard.general.setItems([["public.utf8-plain-text": saved.caption]], options: [
                        .localOnly: true, .expirationDate: Date().addingTimeInterval(120)
                    ])
                }
            } else if items.contains(where: \.edited) {
                config.feedback.warning(L10n.ui("已恢复上次确认的编辑成片，之前的撤销记录不可用"), source: "chat.album")
            } else {
                UIAccessibility.post(notification: .announcement, argument: L10n.ui("已恢复未发送的照片"))
            }
        }
    }

    @objc func saveSelectionOnBackground() {
        guard !stopped, !handedOff, !appending, export == nil, !config.roomID.isEmpty, let store = config.draftStore else { return }
        if session.selected.isEmpty && session.caption == config.caption {
            if didRestore && restoreWork == nil { discardSelectionSnapshot() }
            return
        }
        guard !session.selected.contains(where: \.unavailable) else { discardSelectionSnapshot(); return }
        let room = config.roomID
        let previous = draftWork
        let items = session.selected
        let snapshot = ChatAlbumSnapshot(items: items.map {
            ChatAlbumSnapshot.Item(id: $0.id, fromLibrary: $0.asset != nil, edited: $0.edited,
                                   acceptsStill: $0.acceptsStill, file: $0.rendered == nil ? nil : UUID())
        }, caption: session.caption, baseCaption: config.caption, original: session.original, grouped: session.grouped,
        album: source.key, offset: grid.contentOffset.y, expanded: expanded)
        let taskID = UIApplication.shared.beginBackgroundTask(withName: "Save album selection") { [weak self] in self?.draftWork?.cancel() }
        draftWork = Task { [weak self] in
            defer { if taskID != .invalid { UIApplication.shared.endBackgroundTask(taskID) } }
            await previous?.value
            do {
                for (row, item) in zip(snapshot.items, items) {
                    try Task.checkCancellation()
                    guard let file = row.file, let image = item.rendered else { continue }
                    // Never substitute an unedited Photos asset when saving fails.
                    let data = try await ChatAlbumMedia.encode(image, original: true)
                    try await ChatAlbumSnapshot.write(data, root: store.selectionDirectory, id: file)
                }
                try Task.checkCancellation()
                try await store.saveAlbum(JSONEncoder().encode(snapshot), room: room)
                let previousFiles = self?.draftFiles ?? []
                self?.draftFiles = snapshot.items.compactMap(\.file)
                await ChatAlbumSnapshot.remove(previousFiles, root: store.selectionDirectory)
            } catch {
                await ChatAlbumSnapshot.remove(snapshot.items.compactMap(\.file), root: store.selectionDirectory)
            }
        }
    }

    func discardSelectionSnapshot() {
        guard !appending, let store = config.draftStore, !config.roomID.isEmpty else { return }
        restoreWork?.cancel()
        let room = config.roomID
        let previous = draftWork
        previous?.cancel()
        let files = draftFiles
        draftFiles.removeAll()
        draftWork = Task {
            await previous?.value
            try? await store.saveAlbum(nil, room: room)
            await ChatAlbumSnapshot.remove(files, root: store.selectionDirectory)
        }
    }
}
