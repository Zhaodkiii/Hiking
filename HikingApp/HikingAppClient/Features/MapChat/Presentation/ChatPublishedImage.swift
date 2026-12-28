import SwiftUI
import OSLog

extension EnvironmentValues {
    // A map thumbnail is behind the interactive sheet. Let the sheet own its cover.
    @Entry var recordingPhotoPreview: Binding<ChatPreviewSelection?>? = nil
    @Entry var captureChatImagePosition: ChatPreviewCapture? = nil
    @Entry var chatImageSession: ConversationSession? = nil
    @Entry var chatImageRecording: HikingRecordingSession? = nil
    @Entry var chatImageSharing: ChatPublicShare? = nil
}

enum ChatPublishedImage {
    private static let performance = OSSignposter(subsystem: "cn.zhaodk.DreamHua", category: "MapChat")

    private static func attachmentVersion(id: String, runtime: ChatRuntime) -> Int? {
        for message in runtime.messages where message.roomId == runtime.activeRoom?.id {
            if let photo = message.attachments?.first(where: { $0.id == id }) { return photo.version }
        }
        return nil
    }

    nonisolated static func permits(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased(), host.hasSuffix(".aliyuncs.com"),
              host.contains(".oss-") || host.contains(".oss."), url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return false }
        return true
    }

    static func load(_ variant: String, id: String, runtime: ChatRuntime, reveal: Bool = false,
                     checkedLocal: Bool = false) async throws -> Data {
        let epoch = runtime.generation
        guard let active = runtime.activeRoom, ["thumb", "display", "high"].contains(variant) else { throw ChatFailure.stale }
        let room = active.id
        let version = attachmentVersion(id: id, runtime: runtime)
        let key = [room, String(active.visibilityRevision), variant, id, String(version ?? -1), reveal ? "explicit" : "normal"].joined(separator: "/")
        let data = try await runtime.mediaData(key: key) {
            try await download(variant, id: id, runtime: runtime, room: room, epoch: epoch, reveal: reveal,
                               checkedLocal: checkedLocal)
        }
        try Task.checkCancellation()
        guard epoch == runtime.generation, room == runtime.activeRoom?.id,
              active.visibilityRevision == runtime.activeRoom?.visibilityRevision,
              version == attachmentVersion(id: id, runtime: runtime) else { throw ChatFailure.stale }
        return data
    }

    private static func download(_ variant: String, id: String, runtime: ChatRuntime, room: String, epoch: UUID, reveal: Bool,
                                 checkedLocal: Bool) async throws -> Data {
        guard let active = runtime.activeRoom, active.id == room else { throw ChatFailure.stale }
        let message = runtime.messages.first { $0.roomId == room && $0.attachments?.contains(where: { $0.id == id }) == true }
        let version = message?.attachments?.first(where: { $0.id == id })?.version
        let cacheable = !reveal && message != nil && (runtime.activeRoom?.peer?.foldMedia != true || message?.mine == true)
        if !checkedLocal, cacheable, let hit = try? await runtime.store().media(id, variant: variant, room: room, version: version) {
            if (try? await HikingImageDecoder.shared.validate(hit)) != nil { return hit }
            try Task.checkCancellation()
        }
        if !checkedLocal, !reveal, HikingCacheConfiguration.uploadReuseEnabled,
           message == nil || message?.mine == true,
           let projected = try? await runtime.store().senderRendition(id: id, room: active, variant: variant) {
            try Task.checkCancellation()
            return projected
        }
        guard !runtime.imageOffline else { throw URLError(.notConnectedToInternet) }
        for attempt in 0...1 {
            try Task.checkCancellation()
            guard epoch == runtime.generation, room == runtime.activeRoom?.id else { throw ChatFailure.stale }
            let link: ChatLink
            if variant == "thumb" {
                link = try await runtime.thumbnails.link(for: id, api: runtime.api)
            } else {
                link = try await runtime.api.post("media/\(id)/access/", body: ChatGetLinkBody(variant: variant, reveal: reveal ? true : nil))
            }
            try Task.checkCancellation()
            guard epoch == runtime.generation, room == runtime.activeRoom?.id else { throw ChatFailure.stale }
            guard link.available, link.mediaId == id, link.variant == variant,
                  let raw = link.url, let url = URL(string: raw), permits(url) else { throw ChatFailure.permission }
            guard version == nil || link.resourceRev == nil || link.resourceRev == version else { throw ChatFailure.stale }
            try Task.checkCancellation()
            ChatPhotoTiming.mark("get_begin", id)
            let response = try await object(url, high: variant == "high", runtime: runtime)
            ChatPhotoTiming.mark("get_done", id, n: response.bytes.count)
            let bytes = response.bytes
            try Task.checkCancellation()
            guard epoch == runtime.generation, room == runtime.activeRoom?.id else { throw ChatFailure.stale }
            let status = response.http.statusCode
            if status == 401 || status == 403 {
                if attempt == 0 { continue }
                throw ChatFailure.permission
            }
            guard status == 200 else { throw ChatFailure.image }
            _ = try await HikingImageDecoder.shared.validate(bytes, mime: response.http.mimeType)
            try Task.checkCancellation()
            guard runtime.generation == epoch, runtime.activeRoom?.id == room,
                  runtime.activeRoom?.visibilityRevision == active.visibilityRevision,
                  version == attachmentVersion(id: id, runtime: runtime) else { throw ChatFailure.stale }
            let control = response.http.value(forHTTPHeaderField: "Cache-Control")?.lowercased() ?? ""
            if cacheable, !control.contains("no-store"), !control.contains("no-cache"),
               let message, runtime.messages.contains(where: { $0.id == message.id && $0.attachments?.contains(where: { $0.id == id }) == true }) {
                do {
                    try await runtime.store().saveMedia(bytes, link: link, room: room, messageID: message.id,
                                                        expected: active, messageVersion: message.version)
                                                        ChatPhotoTiming.mark("cache_saved", id)
                } catch is CancellationError { throw CancellationError() }
                catch ChatFailure.stale { throw ChatFailure.stale }
                catch { performance.emitEvent("media_cache_write_failed") }
            }
            return bytes
        }
        throw ChatFailure.permission
    }

    private static func object(_ url: URL, high: Bool, runtime: ChatRuntime) async throws -> HikingImageTransfer.Response {
        let interval = performance.beginInterval("media_oss_get", id: performance.makeSignpostID())
        defer { performance.endInterval("media_oss_get", interval) }
        runtime.thumbnails.recordRequest()
        let response = try await HikingImageTransfer.get(URLRequest(url: url, timeoutInterval: high ? 90 : 20),
                                                       limit: high ? 96 * 1024 * 1024 : 8 * 1024 * 1024)
        runtime.thumbnails.recordBody(response.bytes.count)
        return response
    }
}

struct ChatImage: View {
    let attachment: ChatAttachment
    let hiddenInitially: Bool
    var message: ChatMessage?
    var compact = false
    var tile: CGFloat?
    var archivedID: String?
    var uploadCover = false
    @Environment(\.chatImageSession) private var session
    @Environment(\.captureChatImagePosition) private var capturePosition
    @Environment(\.recordingPhotoPreview) private var recordingPreview
    @Environment(ChatRuntime.self) private var runtime
    private var pixels: Int { compact ? 320 : 640 }
    private var instantImage: UIImage? {
        guard !hiddenInitially, let message, message.publishSeq != "0",
              message.roomId == runtime.activeRoom?.id else { return nil }
        return runtime.cachedThumbnail(attachment, pixels: pixels)
    }

    private var displayScope: String {
        [runtime.generation.uuidString, runtime.activeRoom?.id ?? "",
         String(runtime.activeRoom?.visibilityRevision ?? -1), attachment.id, String(attachment.version ?? -1),
         String(runtime.thumbnailRevision(for: attachment)), String(pixels),
         message?.publishSeq == "0" ? "pending" : "published",
         hiddenInitially ? "hidden" : "visible", archivedID == nil ? "" : String(runtime.archiveRevision)].joined(separator: "/")
    }
    @State private var revealedID: String?
    @State private var shownID: String?
    @Namespace private var photoTransition
    @State private var preview: ChatPreviewSelection?
    @State private var intent: ChatPreviewSelection?
    @State private var failed = false
    @State private var image: UIImage?
    @State private var attempt = 0
    @State private var spinnerScope: String?

    var body: some View {
        if attachment.visibility == "folded" {
            Button(L10n.ui("查看陌生人图片"), systemImage: "eye.slash") { revealedID = displayScope }
                .fullScreenCover(isPresented: Binding(get: { revealedID == displayScope }, set: { if !$0 { revealedID = nil } })) {
                    ChatFoldedPreview(messageID: message?.id ?? archivedID, timeline: message != nil)
                }
        } else if hiddenInitially && revealedID != displayScope {
            Button(L10n.ui("查看陌生人图片"), systemImage: "eye.slash") { revealedID = displayScope }
        } else {
            Group {
                if let tile { thumbnail.frame(width: tile, height: tile) }
                else if compact {
                    thumbnail.frame(width: 76, height: 56)
                } else {
                    let size = ChatPhotoLayout.size(width: CGFloat(attachment.width), height: CGFloat(attachment.height))
                    thumbnail.frame(width: size.width, height: size.height)
                }
            }
            .overlay {
                if let message, message.mine, let client = message.clientMessageId {
                    ChatUploadIndicator(message: message, client: client,
                                        ordinal: uploadCover || compact ? nil : attachment.ordinal)
                        .allowsHitTesting(message.publishSeq == "0" && runtime.pending[client] == "failed")
                }
            }
            .clipShape(.rect(cornerRadius: 7))
            .contentShape(.rect(cornerRadius: 7))
            .matchedTransitionSource(id: attachment.id, in: photoTransition)
            .task(id: "\(displayScope)-\(attempt)") {
                let scope = displayScope
                guard image == nil || shownID != scope else { return }
                failed = false
                if let hit = instantImage {
                    shownID = scope
                    image = hit
                    clearSenderPreview()
                    return
                }
                image = nil
                if let message, message.publishSeq == "0" {
                    // Never send a provisional media ID to the thumbnail endpoint.
                    guard message.mine, let client = message.clientMessageId, runtime.pending[client] != nil,
                          runtime.activeRoom?.id == message.roomId, let ordinal = attachment.ordinal,
                          runtime.imagePreviews[attachment.localPreviewKey(client)] == nil else { return }
                    if let bytes = try? await runtime.store().transferBytes(client, ordinal: ordinal),
                       let thumb = await HikingImageDecoder.shared.image(bytes, pixels: 320),
                       !Task.isCancelled, scope == displayScope, runtime.pending[client] != nil {
                        runtime.imagePreviews[attachment.localPreviewKey(client)] = thumb
                    }
                    return
                }
                do {
                    let thumbnail: UIImage
                    if !hiddenInitially, message != nil {
                        thumbnail = try await runtime.thumbnail(attachment, pixels: pixels)
                    } else {
                        let data = try await ChatPublishedImage.load("thumb", id: attachment.id, runtime: runtime)
                        guard let decoded = await HikingImageDecoder.shared.image(data, pixels: pixels)
                        else { throw ChatFailure.image }
                        thumbnail = decoded
                    }
                    try Task.checkCancellation()
                    guard scope == displayScope else { return }
                    image = thumbnail
                    shownID = scope
                    clearSenderPreview()
                }
                catch { if !Task.isCancelled, scope == displayScope { failed = true } }
            }
            .task(id: intent?.id) {
                guard let pending = intent else { return }
                let local = try? await runtime.localViewerImage(pending.attachment)
                guard !Task.isCancelled, intent?.id == pending.id else { return }
                intent = nil
                present(pending, prepared: local)
            }
            .onDisappear { intent = nil }
            .imagePreviewPresentation(item: $preview, sourceID: \.attachment.id, in: photoTransition,
                                      onDismiss: { session?.viewingImage = false }) { selection in
                ChatPhotoPreview(selection: selection)
            }
        }
    }

    private func clearSenderPreview() {
        if let message, message.mine, let client = message.clientMessageId,
           runtime.imagePreviews[attachment.localPreviewKey(client)] != nil {
            runtime.imagePreviews[attachment.localPreviewKey(client)] = nil
        }
    }

    private func open(_ frame: UIImage, scope: String, source: ChatPhotoView) {
        guard scope == displayScope, let room = runtime.activeRoom, preview == nil, intent == nil,
              session?.viewingImage != true else { return }
        let selection = ChatPreviewSelection(
            attachment: attachment, message: message, room: room.id,
            visibility: room.visibilityRevision, archive: runtime.archiveRevision,
            generation: runtime.generation, thumbnail: frame,
            mediaRevision: runtime.thumbnailRevision(for: attachment), source: source, sourceIdentity: scope
        )
        guard selection.isValid(in: runtime) else { return }
        // The recording gallery can show the thumbnail while it resolves the full frame.
        if message == nil { present(selection, prepared: nil) }
        else if let ready = runtime.cachedViewerImage(attachment) { present(selection, prepared: ready) }
        else if recordingPreview != nil { present(selection, prepared: nil) }
        else { intent = selection }
    }

    private func present(_ request: ChatPreviewSelection, prepared: UIImage?) {
        guard request.attachment == attachment, request.isValid(in: runtime),
              session?.viewingImage != true, preview == nil else { return }
        var selection = request
        selection.prepared = prepared
        if let message { capturePosition?(message.liveKey) }
        session?.viewingImage = true
        if let recordingPreview {
            recordingPreview.wrappedValue = selection
        } else {
            preview = selection
        }
    }

    private var thumbnail: some View {
        let scope = displayScope
        let current = (shownID == scope ? image : nil) ?? instantImage
        return Color(uiColor: .tertiarySystemFill).overlay {
            if let current {
                ChatTimelinePhoto(image: current, identity: scope) { open(current, scope: scope, source: $0) }
                    .onAppear {
                        ChatPhotoTiming.mark(message?.mine == true ? "sender_image" : "receiver_image", attachment.id, link: message?.id ?? "")
                    }
            } else if !failed, let message, message.mine, runtime.activeRoom?.id == message.roomId,
                      let client = message.clientMessageId,
                      message.publishSeq == "0" || attachment.senderPreview != nil,
                      let pending = runtime.imagePreviews[attachment.localPreviewKey(client)] {
                ChatTimelinePhoto(image: pending, identity: scope)
                    .onAppear { ChatPhotoTiming.mark("bubble", client) }
            } else if message?.publishSeq == "0" {
                Image(systemName: "photo").foregroundStyle(.tertiary)
            } else if failed {
                Button { attempt += 1 } label: {
                    Text(L10n.ui("图片加载失败，重试")).font(.caption).multilineTextAlignment(.center)
                        .frame(minHeight: 44)
                }.foregroundStyle(ChatConversationPalette.ink)
            } else {
                Group {
                    if spinnerScope == scope { ProgressView().tint(ChatConversationPalette.ink) }
                    else { Image(systemName: "photo").foregroundStyle(.tertiary) }
                }.task(id: scope) {
                    spinnerScope = nil
                    try? await Task.sleep(for: .milliseconds(350))
                    if !Task.isCancelled, scope == displayScope { spinnerScope = scope }
                }
            }
        }
    }
}

/// Pass a single immutable presentation value. A Boolean cover can capture the previous row state.
struct ChatPreviewSelection: Identifiable {
    let id = UUID()
    let attachment: ChatAttachment
    let message: ChatMessage?
    let room: String
    let visibility: Int
    let archive: Int
    let generation: UUID
    let thumbnail: UIImage
    var mediaRevision: Int? = nil
    var prepared: UIImage? = nil
    weak var source: ChatPhotoView? = nil
    var sourceIdentity: String? = nil

    @MainActor var zoomSource: UIView? {
        guard let source, source.identity == sourceIdentity, source.image != nil,
              source.window != nil, !source.bounds.isEmpty else { return nil }
        return source
    }

    func isValid(in runtime: ChatRuntime) -> Bool {
        guard let active = runtime.activeRoom, active.capabilities.contains("read") else { return false }
        if let mediaRevision, mediaRevision != runtime.thumbnailRevision(for: attachment) { return false }
        return isValid(roomID: active.id, revision: active.visibilityRevision, epoch: runtime.generation,
                       archiveRevision: runtime.archiveRevision, messages: runtime.messages)
    }

    func isValid(roomID: String, revision: Int, epoch: UUID, archiveRevision: Int, messages: [ChatMessage]) -> Bool {
        guard generation == epoch, roomID == room, revision == visibility else { return false }
        guard let message else { return archive == archiveRevision }
        return message.roomId == room && messages.contains {
            $0.roomId == room && $0.id == message.id && $0.attachments == message.attachments &&
                $0.attachments?.contains(where: {
                    $0.id == attachment.id && $0.version == attachment.version && $0.visibility != "folded"
                }) == true && $0.kind != "withdrawn" && $0.kind != "revoked"
        }
    }
}

struct ChatPhotoPreview: View {
    let selection: ChatPreviewSelection
    private var message: ChatMessage? { selection.message }
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss
    @Environment(\.chatImageRecording) private var recording
    @Environment(\.chatImageSharing) private var sharing
    @State private var unavailable = false

    private var valid: Bool { selection.isValid(in: runtime) }

    var body: some View {
        VStack(spacing: 0) {
            if let recording { RecordingLiveChatStatus(recording: recording, sharing: sharing) }
            if !valid {
                Color.black
            } else if unavailable {
                ContentUnavailableView(L10n.ui("图片已不可用"), systemImage: "photo.badge.exclamationmark")
                Button(L10n.ui("完成")) { dismiss() }
            } else {
                let images = message?.attachments ?? [selection.attachment]
                let index = images.firstIndex(of: selection.attachment) ?? 0
                ChatPhotoGallery(selection: selection, images: images, start: index, unavailable: $unavailable)
                if let caption = message?.body { Text(caption).lineLimit(4).padding() }
            }
        }
        .onChange(of: valid, initial: true) { if !valid { dismiss() } }
    }
}

private struct ChatFoldedPreview: View {
    let messageID: String?
    let timeline: Bool
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var image: UIImage?
    @State private var failed = false
    private var visible: Bool {
        !timeline || runtime.messages.contains { $0.id == messageID && $0.media?.visibility == "folded" }
    }
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image, visible { Image(uiImage: image).resizable().scaledToFit() }
            else if failed { Text(L10n.ui("图片不可用")) }
            else { ProgressView() }
        }
        .preferredColorScheme(.dark)
        .safeAreaInset(edge: .top, alignment: .leading) { Button(L10n.ui("关闭")) { dismiss() }.padding() }
        .onChange(of: visible) { if !visible { dismiss() } }
        .onChange(of: runtime.activeRoom?.id) { dismiss() }
        .onChange(of: runtime.archiveRevision) { dismiss() }
        .onChange(of: phase) { if phase != .active { image = nil; dismiss() } }
        .task {
            do {
                guard let messageID, let room = runtime.activeRoom else { throw ChatFailure.stale }
                let page: ChatContext = try await runtime.api.get("rooms/\(room.id)/messages/\(messageID)/context/",
                    query: ["reveal":"true", "before":"0", "after":"0"])
                guard room.id == runtime.activeRoom?.id, page.anchorId == messageID, page.visibilityRevision == room.visibilityRevision,
                      let item = page.items.first(where: { $0.id == messageID && $0.roomId == room.id }),
                      let photo = item.media, photo.visibility == "visible" else { throw ChatFailure.permission }
                let bytes = try await ChatPublishedImage.load("display", id: photo.id, runtime: runtime, reveal: true)
                let resolved = await HikingImageDecoder.shared.image(bytes, pixels: 2560)
                try Task.checkCancellation()
                image = resolved
                failed = resolved == nil
            } catch { failed = true }
        }
    }
}

/// Chat already owns authorized, decoded pixels. Hand them straight to the same zoom
/// viewport as file previews; never export another plaintext file or decode it twice.
private struct ChatPhotoGallery: View {
    let selection: ChatPreviewSelection
    let images: [ChatAttachment]
    let start: Int
    @Binding var unavailable: Bool
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss
    @State private var current: Int?
    @State private var loaded: (page: Int, image: UIImage)?
    @State private var failed = false
    @State private var attempt = 0

    private var page: Int { current ?? start }

    private func ready(_ index: Int) -> UIImage? {
        if loaded?.page == index { return loaded?.image }
        if index == start, let prepared = selection.prepared { return prepared }
        return selection.message == nil ? nil : runtime.cachedViewerImage(images[index])
    }

    private func thumbnail(_ index: Int) -> UIImage? {
        if index == start { return selection.thumbnail }
        return runtime.cachedThumbnail(images[index], pixels: 640)
    }

    var body: some View {
        SecondCameraPublicMediaPreview(
            items: Array(repeating: nil, count: images.count),
            index: Binding(get: { page }, set: { current = $0 }),
            initialFrame: (start, selection.thumbnail), resolvedImage: ready,
            thumbnail: { thumbnail($0) }, placeholder: { thumbnail($0) },
            failed: failed, retry: { attempt += 1 }, close: { dismiss() }
        )
        .task(id: [page, attempt]) {
            let target = page
            failed = false
            guard selection.isValid(in: runtime), images.indices.contains(target) else { return }
            if let ready = ready(target) {
                loaded = (target, ready)
                return
            }
            let photo = images[target]
            do {
                let frame: UIImage
                if selection.message != nil {
                    frame = try await runtime.viewerImage(photo)
                } else {
                    let bytes = try await ChatPublishedImage.load(photo.galleryVariant, id: photo.id, runtime: runtime)
                    guard let decoded = await HikingImageDecoder.shared.image(bytes, pixels: 4096) else { throw ChatFailure.image }
                    frame = decoded
                }
                guard !Task.isCancelled, page == target, selection.isValid(in: runtime) else { return }
                loaded = (target, frame)
            } catch {
                guard !Task.isCancelled, page == target else { return }
                switch error {
                case ChatFailure.permission, ChatFailure.stale: unavailable = true
                case DestinationAPIError.http(let code, _) where [401, 403, 404, 410].contains(code): unavailable = true
                default: failed = true
                }
            }
        }
    }
}
