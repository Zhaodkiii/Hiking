import AVFoundation
import Combine
import MapKit
import PhotosUI
import SwiftUI

struct ChatComposer: View {
    let room: ChatRoom
    let sharing: ChatPublicShare
    @Binding var reply: ChatMessage?
    @Binding var mention: String?
    var mapControls: LiveMapChatControls? = nil
    let sent: () -> Void
    @Environment(ChatRuntime.self) private var runtime
    @StateObject private var probe = ChatLocationProbe()
    @State private var presence: ChatPresenceInput?
    @State private var preview: ChatLocPreview?
    @State private var place: ChatPlace?
    private var text: String {
        get { runtime.draft(for: room.id) }
        nonmutating set { runtime.saveDraft(newValue, for: room.id) }
    }
    @State private var showEmoji = false
    @State private var showAlbum = false
    @State private var showCamera = false
    @State private var showPin = false
    @State private var photo: PhotosPickerItem?
    @State private var readingImage = false
    private var attachment: ChatImageDraft? { runtime.imageDraft(for: room.id) }
    private var hasImage: Bool { readingImage || photo != nil || attachment != nil }
    private var canSendImage: Bool {
        guard !busy, !readingImage, photo == nil, room.id == runtime.activeRoom?.id,
              room.chatAllowsSend, allowImage else { return false }
        return attachment?.canSend == true
    }

    private var attachmentStage: ChatAttachmentPreview.Stage {
        guard !readingImage, photo == nil, let attachment else { return .preparing }
        if attachment.offline { return .offline }
        switch attachment.phase {
        case .preparing: return .preparing
        case .uploading: return .uploading(attachment.progress)
        case .confirming: return .uploading(nil)
        case .ready, .sending: return .uploaded
        case .failed: return .failed(attachment.error ?? "请检查网络后重试")
        }
    }

    @State private var notice: String?
    @State private var visible = false
    @State private var busy = false
    @State private var cameraDenied = false
    @FocusState private var focused: Bool

    private var allowImage: Bool { room.capabilities.contains("image") }
    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    // A send may be accepted by the local outbox and later fail online.
    // Restore its text only into an empty draft. Retrying the unchanged text
    // must reuse the outbox ID, never create a duplicate message.
    private var failedText: ChatMessage? {
        guard mapControls != nil, runtime.activeRoom?.id == room.id else { return nil }
        return runtime.messages.last { message in
            guard message.mine, message.roomId == room.id, message.kind == "text",
                  let clientID = message.clientMessageId else { return false }
            return runtime.pending[clientID] == "failed"
        }
    }

    private func restoreFailedDraft() {
        guard let body = failedText?.body, text.isEmpty, !hasImage else { return }
        text = body
    }

    private var placeholder: String {
        mapControls != nil || room.type == "team" ? "发到" + room.title + "…" : "说点什么…"
    }

    private var editingMap: Bool {
        focused || showEmoji
    }

    private var controls: some View {
        let isMap = mapControls != nil
        return GlassEffectContainer(spacing: 6) {
            HStack(spacing: isMap ? 10 : 7) {
                if !isMap || editingMap || hasImage {
                    Menu { tools } label: {
                        Label("添加图片或位置", systemImage: "plus")
                    }
                    .buttonStyle(.glass).accessibilityIdentifier("chat.attach")
                }
                HStack(spacing: 4) {
                    TextField(placeholder, text: Binding(get: { text }, set: { text = $0 }),
                              prompt: Text(placeholder).foregroundStyle(Color.secondary), axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...(isMap ? 3 : 5))
                        .focused($focused)
                        .accessibilityIdentifier("chat.composer")
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .onTapGesture { focused = true }
                    if isMap && !editingMap && !hasImage && allowImage {
                        Button("添加图片", systemImage: "photo") { showAlbum = true }
                            .buttonStyle(.plain)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                            .accessibilityIdentifier("chat.album")
                            .contextMenu { tools }
                    } else if !isMap {
                        Button(showEmoji ? "键盘" : "表情", systemImage: showEmoji ? "keyboard" : "face.smiling") {
                            showEmoji.toggle()
                            focused = !showEmoji
                        }
                        .buttonStyle(.plain)
                        .frame(width: 36, height: 44)
                    } else if focused {
                        Button("收起键盘", systemImage: "keyboard.chevron.compact.down") { focused = false }
                            .buttonStyle(.plain)
                            .frame(width: 36, height: 44)
                    }
                }
                .padding(.leading, 16).padding(.trailing, 6)
                .frame(minHeight: 46)
                .background(ChatConversationPalette.paper.opacity(isMap ? 0.93 : 0.7),
                            in: RoundedRectangle(cornerRadius: 23))
                .overlay(RoundedRectangle(cornerRadius: 23).stroke(.primary.opacity(0.09)))

                if hasImage && !canSendImage {
                    EmptyView()
                } else if hasImage {
                    Button("发送") { submit() }
                        .labelStyle(.titleOnly)
                        .foregroundStyle(canSendImage ? Color.white : Color.secondary)
                        .font(.body.weight(.semibold))
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.regular)
                        .frame(minHeight: 44)
                        .fixedSize()
                        .disabled(!canSendImage)
                        .accessibilityIdentifier("chat.send")
                } else if let mapControls, !editingMap && !mapControls.recording {
                    mapControls
                } else if isMap || !trimmed.isEmpty || busy {
                    Button { submit() } label: {
                        if busy { ProgressView() }
                        else { Label("发送", systemImage: "arrow.up").foregroundStyle(.white) }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(trimmed.isEmpty)
                    .accessibilityLabel("发送").accessibilityIdentifier("chat.send")
                }
            }
            .labelStyle(.iconOnly)
            .buttonBorderShape(.circle)
            .controlSize(.large)
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            if reply != nil || hasImage || place != nil || presence != nil || preview != nil {
                VStack(spacing: 5) { attachments }
                    .padding(8)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            }
            if let mapControls, mapControls.recording {
                HStack(spacing: 8) {
                    Text("发到" + room.title).lineLimit(1).font(.footnote.bold())
                    Spacer(minLength: 0)
                    mapControls
                }
                .padding(.leading, 14)
                .background(.regularMaterial, in: Capsule())
            }
            controls
            if showEmoji {
                LazyVGrid(columns: [.init(.adaptive(minimum: 40))]) {
                    ForEach(["👍","❤️","🙏","🥾","🏕️","⛰️","🌄","🧭","☀️","🌧️","❄️","💪","😂","😊","🤝","🎉","👏","👌","👋","🥳","🥶","😅","😮","🤔"], id: \.self) { emoji in
                        Button(emoji) { text += emoji }.font(.title).frame(height: 44)
                    }
                }
            }
        }
        .disabled(busy || attachment?.phase == .sending)
        .tint(HikingDiscoveryStyle.forest)
        .padding(.horizontal, mapControls?.recording == true ? 0 : 14)
        .padding(.top, mapControls == nil || editingMap ? 8 : 0)
        .padding(.bottom, focused || showEmoji ? 10 : 4)
        .background {
            if mapControls?.recording == true && editingMap && hasImage {
                RoundedRectangle(cornerRadius: 22).fill(.regularMaterial).padding(-8)
            } else if mapControls == nil || editingMap && mapControls?.recording != true {
                Rectangle().fill(.bar).ignoresSafeArea(edges: .bottom)
            }
        }
        .onChange(of: editingMap || (mapControls?.recording == true && (showAlbum || showCamera || showPin || readingImage || photo != nil)), initial: true) { _, editing in mapControls?.composing = editing }
        .onDisappear { visible = false; mapControls?.composing = false }
        .onAppear {
            visible = true
            if mapControls?.recording == true { focused = true }
            restoreFailedDraft()
        }
        .onChange(of: failedText?.id) { restoreFailedDraft() }
        .onChange(of: focused) { _, value in if value { showEmoji = false } }
        .onChange(of: reply?.id) { _, value in if visible && value != nil { focused = true } }
        .onChange(of: mention) { _, value in
            if let value { text += "@\(value) "; mention = nil; focused = true }
        }
        .photosPicker(isPresented: $showAlbum, selection: $photo, matching: .images)
        .task(id: photo) {
            guard let selection = photo else { return }
            readingImage = true
            defer {
                if photo == selection {
                    readingImage = false
                    photo = nil
                }
            }
            do {
                guard let data = try await selection.loadTransferable(type: Data.self) else { throw ChatFailure.image }
                try Task.checkCancellation()
                guard photo == selection, runtime.activeRoom?.id == room.id,
                      runtime.activeRoom?.capabilities.contains("image") == true else { return }
                runtime.selectImage(data, source: "album", room: room, sendOnUpload: true)
                focused = false
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
        .onChange(of: allowImage) { _, enabled in
            if !enabled {
                showCamera = false
                showAlbum = false
                removeAttachment()
            }
        }
        .alert("需要相机权限", isPresented: $cameraDenied) {
            Button("取消", role: .cancel) {}
            Button("前往设置") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
        } message: { Text("你可以在设置中允许相机访问，或改用相册发送图片。") }
        .sheet(isPresented: $showCamera) {
            SystemImagePicker(source: .camera, onCancel: { showCamera = false }) { image in
                showCamera = false
                guard runtime.activeRoom?.id == room.id,
                      runtime.activeRoom?.capabilities.contains("image") == true,
                      let data = image.jpegData(compressionQuality: 0.88) else {
                    notice = ChatFailure.image.localizedDescription
                    return
                }
                runtime.selectImage(data, source: "camera", room: room, sendOnUpload: true)
                focused = false
            }.ignoresSafeArea()
        }
        .sheet(isPresented: $showPin) {
            if let route = room.team?.routeVersionId {
                ChatPinPicker(route: route) { submit(pin: $0) }
            }
        }
        .chatNotice($notice)
    }

    @ViewBuilder private var attachments: some View {
        if let reply {
            chip("回复 " + (reply.author?.name ?? "") + " · " + reply.shortText, symbol: "arrowshape.turn.up.left") {
                self.reply = nil
            }
        }
        if hasImage {
            HStack(spacing: 4) {
                ChatAttachmentPreview(image: photo == nil ? attachment?.preview : nil,
                                      stage: attachmentStage, compact: mapControls != nil && !editingMap,
                                      retry: {
                                          if attachment?.record == nil { showAlbum = true }
                                          else { runtime.retryImage(in: room.id) }
                                      },
                                      remove: removeAttachment)
                if let mapControls, !editingMap && !mapControls.recording { mapControls }
            }
        }
        if let place { chip("提到 " + place.name, symbol: "mappin") { self.place = nil } }
        if let presence {
            let status = ["onsite": "现场", "offsite": "场外"][presence.identity] ?? "位置未知"
            chip("本条身份 · " + status, symbol: "location") { self.presence = nil; preview = nil }
        }
        if let preview {
            chip("将附带大致位置 · " + preview.label, symbol: "location.circle") { self.preview = nil }
        }
    }

    private func chip(_ title: String, symbol: String, remove: @escaping () -> Void) -> some View {
        HStack {
            Label(title, systemImage: symbol).font(.footnote).lineLimit(2)
            Spacer()
            Button("移除", systemImage: "xmark.circle.fill", action: remove).labelStyle(.iconOnly)
        }.padding(.horizontal, 6)
    }

    @ViewBuilder private var tools: some View {
        if allowImage {
            Button("选图即发送到" + room.title, systemImage: "photo") { showAlbum = true }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button("拍照", systemImage: "camera") {
                    Task {
                        let permitted = await AVCaptureDevice.requestAccess(for: .video)
                        guard runtime.activeRoom?.id == room.id,
                              runtime.activeRoom?.capabilities.contains("image") == true else { return }
                        if permitted { showCamera = true } else { cameraDenied = true }
                    }
                }
            }
        }
        if room.type == "destination" {
            if let places = room.places, !places.isEmpty {
                Menu("提到地点", systemImage: "mappin.and.ellipse") {
                    ForEach(places) { item in Button(item.name) { place = item } }
                }
            }
            Button("标记本条现场或场外身份", systemImage: "location") { locate(false) }
            Button("预览本条大致位置", systemImage: "location.circle") { locate(true) }
        }
        if room.chatHasPinTool {
            Button("发送静态位置卡", systemImage: "mappin.circle") { showPin = true }
                .disabled(hasImage || !trimmed.isEmpty)
        }
    }

    private func removeAttachment() {
        photo = nil
        readingImage = false
        runtime.removeImage(in: room.id)
    }

    private func locate(_ attach: Bool) {
        busy = true
        presence = nil
        preview = nil
        Task {
            defer { busy = false }
            do {
                presence = try await probe.prepare(room: room, runtime: runtime)
                if attach { preview = try await probe.preview(room: room, runtime: runtime) }
            } catch { notice = error.localizedDescription }
        }
    }

    private func submit(pin: ChatPin? = nil) {
        guard !busy, room.id == runtime.activeRoom?.id, room.chatAllowsSend else { return }
        let draftID = attachment?.id
        if hasImage {
            guard canSendImage, draftID != nil, pin == nil else { return }
        } else if pin == nil && trimmed.isEmpty { return }
        guard trimmed.count <= 500, trimmed.utf8.count <= 8192,
              trimmed.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline }).count <= 8,
              !trimmed.contains("\0") else {
            notice = "每条消息最多 500 个字符、8 行和 8192 字节，请精简后重试。"
            return
        }
        if let sampled = ChatDate.parse(presence?.sampledAt), -sampled.timeIntervalSinceNow > 60 {
            notice = "现场身份已过期，请重新获取或移除。"
            return
        }
        if let preview, (ChatDate.parse(preview.expiresAt) ?? .distantPast) <= Date() {
            notice = "位置预览已过期，请重新预览或移除位置。"
            return
        }
        let kind = pin != nil ? "team_pin" : !hasImage ? "text" : trimmed.isEmpty ? "image" : "image_text"
        let retry = kind == "text" && failedText?.body == trimmed && reply == nil && place == nil &&
            preview == nil && presence == nil ? failedText : nil
        let publicRoom = room.type == "destination"
        let automatic = publicRoom && presence == nil && sharing.request != nil
        let metadata = ChatSend(clientMessageId: UUID().uuidString, kind: kind,
            body: trimmed.isEmpty ? nil : trimmed, pin: pin, replyToId: reply?.id,
            topicPlaceId: place?.id,
            presenceSnapshot: publicRoom ? (presence ?? ChatPresenceInput(identity: "unknown")) : nil,
            location: publicRoom ? ChatLocationInput(state: preview == nil ? "omitted" : "attached",
                                                      previewId: preview?.previewId) : nil)
        // Relinquish the native first responder before removing the send button.
        // A focused iOS text view can otherwise restore the keyboard as the
        // disabled upload state clears, keeping the route card hidden.
        if mapControls != nil {
            focused = false
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                             to: nil, from: nil, for: nil)
        }
        busy = true
        Task {
            defer { busy = false }
            do {
                var metadata = metadata
                if automatic, retry == nil {
                    metadata.presenceSnapshot = await sharing.identity(for: room, probe: probe)
                }
                guard room.id == runtime.activeRoom?.id, runtime.activeRoom?.chatAllowsSend == true else {
                    throw ChatFailure.stale
                }
                if let retry {
                    try await runtime.retry(retry)
                } else if let draftID {
                    try await runtime.sendPreparedImage(metadata: metadata, draftID: draftID)
                } else {
                    try await runtime.send(metadata)
                }
                if trimmed == (metadata.body ?? "") { text = "" }
                reply = nil
                preview = nil
                presence = nil
                place = nil
                sent()
            } catch { notice = error.localizedDescription }
        }
    }
}

private struct ChatPinPicker: View {
    let route: String
    let send: (ChatPin) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: CLLocationCoordinate2D?
    @State private var label = ""

    var body: some View {
        NavigationStack {
            MapReader { reader in
                Map(initialPosition: .userLocation(fallback: .automatic)) {
                    if let selected { Marker(label.isEmpty ? "集合点" : label, coordinate: selected) }
                }
                .onTapGesture { point in selected = reader.convert(point, from: .local) }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading) {
                    Text("轻点地图选点。发送后，队员可以在历史消息中查看该精确坐标。").font(.footnote)
                    TextField("位置名称", text: $label).textFieldStyle(.roundedBorder)
                    if label.unicodeScalars.count > 128 {
                        Text("位置名称过长").font(.caption).foregroundStyle(.red)
                    }
                }.padding().background(.regularMaterial)
            }
            .navigationTitle("静态位置卡").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("发送") {
                        guard let selected else { return }
                        send(ChatPin(source: "manual", point: .init(lon: selected.longitude, lat: selected.latitude),
                                     label: label.isEmpty ? "集合点" : label, sampledAt: Date().ISO8601Format(),
                                     routeVersionId: route))
                        dismiss()
                    }.disabled(selected == nil || label.unicodeScalars.count > 128)
                }
            }
        }
    }
}
