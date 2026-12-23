import SwiftUI

extension EnvironmentValues {
    @Entry var captureChatImagePosition: ChatPreviewCapture? = nil
    @Entry var chatImageSession: ConversationSession? = nil
    @Entry var chatImageRecording: HikingRecordingSession? = nil
    @Entry var chatImageSharing: ChatPublicShare? = nil
}

enum ChatPublishedImage {
    nonisolated static func permits(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased(), host.hasSuffix(".aliyuncs.com"),
              host.contains(".oss-") || host.contains(".oss."), url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return false }
        return true
    }

    static func load(_ variant: String, id: String, runtime: ChatRuntime, reveal: Bool = false) async throws -> Data {
        let epoch = runtime.generation
        guard let active = runtime.activeRoom, ["thumb", "display", "high"].contains(variant) else { throw ChatFailure.stale }
        let room = active.id
        let key = [room, String(active.visibilityRevision), variant, id, reveal ? "explicit" : "normal"].joined(separator: "/")
        let data = try await runtime.mediaData(key: key) {
            try await download(variant, id: id, runtime: runtime, room: room, epoch: epoch, reveal: reveal)
        }
        try Task.checkCancellation()
        guard epoch == runtime.generation, room == runtime.activeRoom?.id,
              active.visibilityRevision == runtime.activeRoom?.visibilityRevision else { throw ChatFailure.stale }
        return data
    }

    private static func download(_ variant: String, id: String, runtime: ChatRuntime, room: String, epoch: UUID, reveal: Bool) async throws -> Data {
        guard let active = runtime.activeRoom, active.id == room else { throw ChatFailure.stale }
        let message = runtime.messages.first { $0.roomId == room && $0.attachments?.contains(where: { $0.id == id }) == true }
        let cacheable = !reveal && message != nil && (runtime.activeRoom?.peer?.foldMedia != true || message?.mine == true)
        if cacheable, let hit = try? await runtime.store().media(id, variant: variant, room: room) {
            if (try? await HikingImageDecoder.shared.validate(hit)) != nil { return hit }
            try Task.checkCancellation()
        }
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
            let response = try await HikingImageTransfer.get(URLRequest(url: url, timeoutInterval: 20), limit: 8_388_608)
            let bytes = response.bytes
            try Task.checkCancellation()
            guard epoch == runtime.generation, room == runtime.activeRoom?.id else { throw ChatFailure.stale }
            let status = response.http.statusCode
            if status == 401 || status == 403 {
                if attempt == 0 { continue }
                throw ChatFailure.permission
            }
            guard status == 200, bytes.count <= 8_388_608 else { throw ChatFailure.image }
            _ = try await HikingImageDecoder.shared.validate(bytes, mime: response.http.mimeType)
            try Task.checkCancellation()
            guard runtime.generation == epoch, runtime.activeRoom?.id == room,
                  runtime.activeRoom?.visibilityRevision == active.visibilityRevision else { throw ChatFailure.stale }
            let control = response.http.value(forHTTPHeaderField: "Cache-Control")?.lowercased() ?? ""
            if cacheable, !control.contains("no-store"), !control.contains("no-cache"),
               let message, runtime.messages.contains(where: { $0.id == message.id && $0.attachments?.contains(where: { $0.id == id }) == true }) {
                try? await runtime.store().saveMedia(bytes, link: link, room: room, messageID: message.id)
            }
            return bytes
        }
        throw ChatFailure.permission
    }
}

struct ChatImage: View {
    let attachment: ChatAttachment
    let hiddenInitially: Bool
    var message: ChatMessage?
    var compact = false
    var tile: CGFloat?
    var archivedID: String?
    @Environment(\.chatImageSession) private var session
    @Environment(\.captureChatImagePosition) private var capturePosition
    @Environment(ChatRuntime.self) private var runtime
    private var displayScope: String {
        [runtime.generation.uuidString, runtime.activeRoom?.id ?? "",
         String(runtime.activeRoom?.visibilityRevision ?? -1), attachment.id].joined(separator: "/")
    }
    @State private var revealedID: String?
    @State private var shownID: String?
    @Namespace private var photoTransition
    @State private var preview: ChatPreviewSelection?
    @State private var failed = false
    @State private var image: UIImage?
    @State private var attempt = 0

    var body: some View {
        if attachment.visibility == "folded" {
            Button("查看陌生人图片", systemImage: "eye.slash") { revealedID = displayScope }
                .fullScreenCover(isPresented: Binding(get: { revealedID == displayScope }, set: { if !$0 { revealedID = nil } })) {
                    ChatFoldedPreview(messageID: message?.id ?? archivedID, timeline: message != nil)
                }
        } else if hiddenInitially && revealedID != displayScope {
            Button("查看陌生人图片", systemImage: "eye.slash") { revealedID = displayScope }
        } else {
            Group {
                if let tile { thumbnail.frame(width: tile, height: tile) }
                else if compact {
                    thumbnail.frame(width: 76, height: 56)
                } else {
                    let ratio = CGFloat(max(1, attachment.width)) / CGFloat(max(1, attachment.height))
                    thumbnail
                        .aspectRatio(max(0.72, min(2.4, ratio)), contentMode: .fit)
                        .containerRelativeFrame(.horizontal) { width, _ in min(310, width * 0.62) }
                }
            }
            .clipShape(.rect(cornerRadius: compact ? 9 : 12))
            .contentShape(.rect(cornerRadius: compact ? 9 : 12))
            .matchedTransitionSource(id: attachment.id, in: photoTransition)
            .task(id: "\(displayScope)-\(attempt)") {
                let scope = displayScope
                guard image == nil || shownID != scope else { return }
                failed = false
                do {
                    let data = try await ChatPublishedImage.load("thumb", id: attachment.id, runtime: runtime)
                    guard let thumbnail = await HikingImageDecoder.shared.image(data, pixels: compact ? 320 : 640)
                    else { throw ChatFailure.image }
                    try Task.checkCancellation()
                    guard scope == displayScope else { return }
                    image = thumbnail
                    shownID = scope
                }
                catch { failed = !Task.isCancelled }
            }
            .imagePreviewPresentation(item: $preview, sourceID: \.attachment.id, in: photoTransition,
                                      onDismiss: { session?.viewingImage = false }) { selection in
                ChatPhotoPreview(selection: selection)
            }
        }
    }

    private var thumbnail: some View {
        ChatConversationPalette.canvas.overlay {
            if let image, shownID == displayScope {
                Button {
                    guard shownID == displayScope, let room = runtime.activeRoom else { return }
                    let selection = ChatPreviewSelection(
                        attachment: attachment, message: message, room: room.id,
                        visibility: room.visibilityRevision, archive: runtime.archiveRevision,
                        generation: runtime.generation, thumbnail: image
                    )
                    guard selection.isValid(in: runtime) else {
                        self.image = nil
                        failed = true
                        return
                    }
                    if let message { capturePosition?(message.liveKey) }
                    session?.viewingImage = true
                    preview = selection
                } label: {
                    Color.clear.overlay {
                        Image(uiImage: image).resizable().scaledToFill()
                    }.clipped().contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看图片")
                .accessibilityIdentifier("chat.thumbnail")
            } else if failed {
                Button { attempt += 1 } label: {
                    Text("图片加载失败，重试").font(.caption).multilineTextAlignment(.center)
                        .frame(minHeight: 44)
                }.foregroundStyle(ChatConversationPalette.ink)
            } else {
                ProgressView().tint(ChatConversationPalette.ink)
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

    func isValid(in runtime: ChatRuntime) -> Bool {
        guard let active = runtime.activeRoom else { return false }
        return isValid(roomID: active.id, revision: active.visibilityRevision, epoch: runtime.generation,
                       archiveRevision: runtime.archiveRevision, messages: runtime.messages)
    }

    func isValid(roomID: String, revision: Int, epoch: UUID, archiveRevision: Int, messages: [ChatMessage]) -> Bool {
        guard generation == epoch, roomID == room, revision == visibility else { return false }
        guard let message else { return archive == archiveRevision }
        return message.roomId == room && messages.contains {
            $0.roomId == room && $0.id == message.id && $0.attachments?.contains(where: { $0.id == attachment.id }) == true &&
                $0.kind != "withdrawn" && $0.kind != "revoked"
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
                ContentUnavailableView("图片已不可用", systemImage: "photo.badge.exclamationmark")
                Button("完成") { dismiss() }
            } else {
                let images = message?.attachments ?? [selection.attachment]
                let index = images.firstIndex(of: selection.attachment) ?? 0
                UnifiedFilePreview(count: images.count, startIndex: index,
                                   placeholder: { valid && $0 == index ? selection.thumbnail : nil }) { page, files in
                    do {
                        guard valid else { throw CancellationError() }
                        guard images.indices.contains(page) else { throw ChatFailure.stale }
                        let photo = images[page]
                        let variant = photo.quality == "high" && photo.availableVariants?.contains("high") == true ? "high" : "display"
                        let bytes = try await ChatPublishedImage.load(variant, id: photo.id, runtime: runtime)
                        try Task.checkCancellation()
                        guard valid else { throw CancellationError() }
                        return try await files.image(data: bytes, title: message?.mine == true ? "我" : message?.author?.name ?? "图片")
                    } catch ChatFailure.permission {
                        unavailable = true
                        throw ChatFailure.permission
                    } catch DestinationAPIError.http(let status, _) where [401, 403, 404, 410].contains(status) {
                        unavailable = true
                        throw ChatFailure.permission
                    }
                }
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
            else if failed { Text("图片不可用") }
            else { ProgressView() }
        }
        .preferredColorScheme(.dark)
        .safeAreaInset(edge: .top, alignment: .leading) { Button("关闭") { dismiss() }.padding() }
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
