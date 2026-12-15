import SwiftUI

extension EnvironmentValues {
    @Entry var chatImageSession: ConversationSession? = nil
    @Entry var chatImageRecording: HikingRecordingSession? = nil
    @Entry var chatImageSharing: ChatPublicShare? = nil
}

private nonisolated final class ChatReadDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum ChatPublishedImage {
    nonisolated static func permits(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased(), host.hasSuffix(".aliyuncs.com"),
              host.contains(".oss-") || host.contains(".oss."), url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return false }
        return true
    }

    static func load(_ variant: String, id: String, runtime: ChatRuntime) async throws -> UIImage {
        let epoch = runtime.generation
        let room = runtime.activeRoom?.id
        guard room != nil, ["thumb", "display"].contains(variant) else { throw ChatFailure.stale }
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        for attempt in 0...1 {
            try Task.checkCancellation()
            guard epoch == runtime.generation, room == runtime.activeRoom?.id else { throw ChatFailure.stale }
            let link: ChatLink
            if variant == "thumb" {
                link = try await runtime.thumbnails.link(for: id, api: runtime.api)
            } else {
                link = try await runtime.api.post("media/\(id)/access/", body: ChatGetLinkBody(variant: variant))
            }
            try Task.checkCancellation()
            guard epoch == runtime.generation, room == runtime.activeRoom?.id else { throw ChatFailure.stale }
            guard link.available, link.mediaId == id, link.variant == variant,
                  let raw = link.url, let url = URL(string: raw), permits(url) else { throw ChatFailure.permission }
            let (bytes, response) = try await session.data(from: url, delegate: ChatReadDelegate())
            try Task.checkCancellation()
            guard epoch == runtime.generation, room == runtime.activeRoom?.id else { throw ChatFailure.stale }
            let status = (response as? HTTPURLResponse)?.statusCode
            if status == 401 || status == 403 {
                if attempt == 0 { continue }
                throw ChatFailure.permission
            }
            guard status == 200, bytes.count <= 8_388_608, let result = UIImage(data: bytes) else { throw ChatFailure.image }
            return result
        }
        throw ChatFailure.permission
    }
}

struct ChatImage: View {
    let attachment: ChatAttachment
    let hiddenInitially: Bool
    var message: ChatMessage?
    var compact = false
    @Environment(\.chatImageSession) private var session
    @Environment(ChatRuntime.self) private var runtime
    @State private var expanded = false
    @State private var failed = false
    @State private var image: UIImage?
    @State private var attempt = 0
    @State private var fullScreen = false

    var body: some View {
        if hiddenInitially && !expanded {
            Button("查看陌生人图片", systemImage: "eye.slash") { expanded = true }
        } else {
            Group {
                if compact {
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
            .task(id: attempt) {
                guard image == nil else { return }
                failed = false
                do { image = try await ChatPublishedImage.load("thumb", id: attachment.id, runtime: runtime) }
                catch { failed = !Task.isCancelled }
            }
            .fullScreenCover(isPresented: $fullScreen, onDismiss: { session?.viewingImage = false }) {
                if let image {
                    ChatPhotoViewer(attachment: attachment, message: message, thumb: image)
                }
            }
        }
    }

    private var thumbnail: some View {
        ChatConversationPalette.canvas.overlay {
            if let image {
                Button {
                    session?.viewingImage = true
                    fullScreen = true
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

private struct ChatPhotoViewer: View {
    let attachment: ChatAttachment
    let message: ChatMessage?
    let thumb: UIImage
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.dismiss) private var dismiss
    @Environment(\.chatImageRecording) private var recording
    @Environment(\.chatImageSharing) private var sharing
    @State private var display: UIImage?
    @State private var failed = false
    @State private var unavailable = false
    @State private var attempt = 0

    private var valid: Bool {
        guard let message else { return true }
        return runtime.activeRoom?.id == message.roomId && runtime.messages.contains {
            $0.id == message.id && $0.media?.id == attachment.id && $0.kind != "withdrawn" && $0.kind != "revoked"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let recording { RecordingLiveChatStatus(recording: recording, sharing: sharing) }
            HStack {
                Text(message?.mine == true ? "我" : message?.author?.name ?? "图片").font(.headline)
                Spacer()
                Button("关闭", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly).frame(width: 44, height: 44).buttonStyle(.glass)
            }.padding(.horizontal)
            if unavailable || !valid {
                ContentUnavailableView("图片已不可用", systemImage: "photo.badge.exclamationmark")
            } else {
                ZoomableChatPhoto(image: display ?? thumb, close: { dismiss() })
                    .overlay(alignment: .bottom) {
                        if failed {
                            Button("图片加载失败，重试") { attempt += 1 }.buttonStyle(.glass)
                        } else if display == nil { ProgressView().tint(.white) }
                    }
                if let caption = message?.body {
                    Text(caption).lineLimit(4).padding()
                }
            }
        }
        .background(Color.black.ignoresSafeArea()).preferredColorScheme(.dark)
        .onChange(of: valid, initial: true) { if !valid { display = nil; dismiss() } }
        .task(id: attempt) {
            failed = false
            guard valid else { return }
            do { display = try await ChatPublishedImage.load("display", id: attachment.id, runtime: runtime) }
            catch ChatFailure.permission { unavailable = true }
            catch DestinationAPIError.http(let status, _) where [401, 403, 404, 410].contains(status) { unavailable = true }
            catch { failed = !Task.isCancelled }
        }
    }
}

private struct ZoomableChatPhoto: UIViewRepresentable {
    let image: UIImage
    let close: () -> Void

    func makeUIView(context: Context) -> PhotoScrollView {
        let scroll = PhotoScrollView()
        scroll.close = close
        return scroll
    }

    func updateUIView(_ view: PhotoScrollView, context: Context) {
        view.photo.image = image
    }

    final class PhotoScrollView: UIScrollView, UIScrollViewDelegate {
        let photo = UIImageView()
        var close: (() -> Void)?
        private var lastSize = CGSize.zero

        init() {
            super.init(frame: .zero)
            delegate = self
            maximumZoomScale = 5
            showsHorizontalScrollIndicator = false
            showsVerticalScrollIndicator = false
            photo.contentMode = .scaleAspectFit
            addSubview(photo)
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom))
            doubleTap.numberOfTapsRequired = 2
            addGestureRecognizer(doubleTap)
            let down = UISwipeGestureRecognizer(target: self, action: #selector(closePhoto))
            down.direction = .down
            addGestureRecognizer(down)
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard lastSize != bounds.size else { return }
            lastSize = bounds.size
            zoomScale = 1
            photo.frame = CGRect(origin: .zero, size: bounds.size)
            contentSize = bounds.size
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }

        @objc private func closePhoto() { if zoomScale == 1 { close?() } }

        @objc private func toggleZoom(_ tap: UITapGestureRecognizer) {
            let animate = !UIAccessibility.isReduceMotionEnabled
            if zoomScale > 1 { setZoomScale(1, animated: animate); return }
            let center = tap.location(in: photo)
            let size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
            zoom(to: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                            width: size.width, height: size.height), animated: animate)
        }
    }
}
