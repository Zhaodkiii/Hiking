import AVFoundation
import Combine
import MapKit
import SwiftUI

// Query UIKit synchronously for both regular input and the photo caption.
// This also covers Command-Return, where tapping a control doesn't end editing.
@MainActor private final class ChatCompositionProbe: NSObject {
    var marked = false

    static var active: Bool {
        let probe = ChatCompositionProbe()
        UIApplication.shared.sendAction(#selector(UIResponder.hikingChatProbe(_:)), to: nil, from: probe, for: nil)
        return probe.marked
    }
}

private extension UIResponder {
    @objc func hikingChatProbe(_ sender: Any?) {
        guard let probe = sender as? ChatCompositionProbe, let input = self as? any UITextInput else { return }
        probe.marked = input.markedTextRange != nil
    }
}

struct ChatComposer: View {
    let room: ChatRoom
    let sharing: ChatPublicShare
    @Binding var reply: ChatMessage?
    @Binding var mention: String?
    @State private var tagged: [String:String] = [:]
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
    @Environment(\.chatImageSession) private var imageSession
    @State private var selectedPreview: ChatImageDraft?
    @State private var discardPhoto = false
    @State private var editorFocused = false
    @State private var showAlbum = false
    @State private var albumPreparation = ChatAlbumPreparation()
    @State private var albumStore: ChatStore?
    @State private var showPin = false
    @State private var albumTrace = ""
    @State private var albumDraft = ""
    @State private var albumEpoch = UUID()
    @State private var resumeKeyboard = false
    @State private var initialCategory: String?
    @State private var tool: ChatTool?
    @State private var draftSelection = ChatDraftSelection()
    @State private var mapSelection: TextSelection?
    @State private var restoreToolFocus = false
    private var maySchedule: Bool {
        room.canScheduleText && reply == nil && tagged.isEmpty && preview == nil && place == nil && presence == nil && !hasImage
    }

    private func openEditor(_ name: String) {
        guard !busy, !ChatCompositionProbe.active, runtime.activeRoom?.id == room.id else { return }
        if name == "定时发送" && (!maySchedule || trimmed.isEmpty) {
            feedback.warning(L10n.ui("仅支持将符合条件的纯文字消息定时发送"), source: "chat.composer")
            return
        }
        if mapControls != nil {
            if let mapSelection, case .selection(let range) = mapSelection.indices {
                draftSelection.range = NSRange(range, in: text)
            } else { draftSelection.range = nil }
        }
        restoreToolFocus = focused || name == "展开编辑"
        focused = false
        tool = ChatTool(name)
    }

    private func restoreSelection(_ range: NSRange) {
        draftSelection.restore(range)
        if mapControls != nil, let valid = Range(range, in: text) {
            mapSelection = TextSelection(range: valid)
        }
        restoreToolFocus = true
    }
    private var attachment: ChatImageDraft? { runtime.imageDraft(for: room.id) }
    private var hasImage: Bool { attachment != nil }
    private var canSendImage: Bool {
        guard !busy, room.id == runtime.activeRoom?.id,
              room.chatAllowsSend, allowImage else { return false }
        return attachment?.canSend == true
    }

    private var attachmentStage: ChatAttachmentPreview.Stage {
        guard let attachment else { return .preparing }
        if attachment.offline { return .offline }
        switch attachment.phase {
        case .preparing: return .preparing
        case .uploading: return .uploading(attachment.progress)
        case .confirming: return .uploading(nil)
        case .ready, .sending: return .uploaded
        case .failed: return .failed(attachment.error ?? L10n.ui("请检查网络后重试"))
        }
    }

    @Environment(\.appFeedback) private var feedback
    @State private var visible = false
    @State private var busy = false
    @FocusState private var mapFocused: Bool
    @State private var interruptedMapInput = false
    @State private var wantsMapFocus = false
    @Environment(\.scenePhase) private var scene

    private var canRestoreMapInput: Bool {
        mapControls?.recording == true && mapControls?.openingChat == false &&
            wantsMapFocus && visible && !busy && !showAlbum && !showPin && tool == nil &&
            imageSession?.viewingImage != true && runtime.activeRoom?.id == room.id
    }

    private var focused: Bool {
        get { mapControls == nil ? editorFocused : mapFocused }
        nonmutating set {
            if mapControls == nil { editorFocused = newValue }
            else {
                wantsMapFocus = newValue
                if !newValue { interruptedMapInput = false }
                mapFocused = newValue
            }
        }
    }

    private var allowImage: Bool { room.capabilities.contains("image") }
    private var trimmed: String {
        (attachment?.caption ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var suggestions: [ChatAuthor] {
        guard room.type != "direct", text.last == "@", focused else { return [] }
        var known = Set<String>()
        let recent = runtime.messages.reversed().compactMap { $0.mine ? nil : $0.author }
        return (recent + (room.team?.members ?? [])).filter { known.insert($0.id).inserted }
    }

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
        mapControls != nil || room.type == "team" ? L10n.joining([L10n.ui("发到"), room.title]) + "…" : L10n.ui("说点什么…")
    }

    private var editingMap: Bool {
        // A screenshot notification arrives after capture, sometimes after didHide.
        // Keep the recording editor alive until an explicit exit, even without focus.
        mapControls != nil && (mapFocused || (mapControls?.recording == true && wantsMapFocus))
    }

    private var controls: some View {
        let isMap = mapControls != nil
        return GlassEffectContainer(spacing: 6) {
            HStack(alignment: .bottom, spacing: isMap ? 10 : 7) {
                if !isMap {
                    Button(action: presentAlbum) {
                        Label(L10n.ui("添加图片或位置"), systemImage: "plus")
                    }
                    .buttonStyle(.glass).accessibilityIdentifier("chat.attach")
                    .contextMenu { tools }
                } else if allowImage && (editingMap || hasImage) {
                    Button(action: presentAlbum) {
                        Label(L10n.ui("选照片或拍照"), systemImage: "plus")
                    }
                    .buttonStyle(.glass).accessibilityIdentifier("chat.attach")
                }
                if isMap {
                    HStack(alignment: .bottom, spacing: 4) {
                        TextField(placeholder, text: Binding(get: { text }, set: { text = $0 }),
                                  selection: $mapSelection, prompt: Text(placeholder).foregroundStyle(Color.secondary), axis: .vertical)
                            .textFieldStyle(.plain)
                            .lineLimit(1...3)
                            .focused($mapFocused)
                            .accessibilityIdentifier("chat.composer")
                            .accessibilityLabel(L10n.ui("发消息"))
                            .accessibilityHint(L10n.ui("回车换行，点发送或按 Command 加回车发送"))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                            .onTapGesture { focused = true }
                        if !editingMap && !hasImage && allowImage {
                            Button(L10n.ui("添加图片"), systemImage: "photo", action: presentAlbum)
                                .buttonStyle(.plain)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                                .accessibilityIdentifier("chat.album")
                        } else if editingMap {
                            Button(L10n.ui("收起键盘"), systemImage: "keyboard.chevron.compact.down") { focused = false }
                                .buttonStyle(.plain)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                                .accessibilityIdentifier("chat.dismissKeyboard")
                        }
                    }
                    .padding(.leading, 16).padding(.trailing, 6)
                    .frame(minHeight: 46)
                    .background(ChatConversationPalette.paper.opacity(0.93),
                                in: RoundedRectangle(cornerRadius: 23))
                    .overlay(RoundedRectangle(cornerRadius: 23).stroke(.primary.opacity(0.09)))
                } else {
                    ChatTextEditor(text: Binding(get: { text }, set: { text = $0 }), focused: $editorFocused,
                                   placeholder: placeholder, canSubmit: !busy && !hasImage,
                                   selection: draftSelection, accountID: runtime.destinationAPI.accountID,
                                   onTool: openEditor, canSchedule: maySchedule) {
                        submit()
                        return text.isEmpty
                    }
                        .frame(maxWidth: .infinity)
                }
                if hasImage && !canSendImage {
                    EmptyView()
                } else if hasImage {
                    Button(L10n.ui("发送")) { submit() }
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
                } else if isMap {
                    Button { submit() } label: {
                        if busy { ProgressView() }
                        else { Label(L10n.ui("发送"), systemImage: "arrow.up").foregroundStyle(.white) }
                    }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(trimmed.isEmpty)
                    .accessibilityLabel(L10n.ui("发送")).accessibilityIdentifier("chat.send")
                }
            }
            .labelStyle(.iconOnly)
            .buttonBorderShape(.circle)
            .controlSize(.large)
        }
    }

    @ViewBuilder private var photoPreparation: some View {
        if albumPreparation.belongs(to: room, epoch: runtime.generation) {
            if albumPreparation.task == nil, let failure = albumPreparation.failure {
                HStack {
                    Text(failure).font(.footnote)
                    Spacer()
                    Button(L10n.ui("继续编辑")) { presentAlbum() }.frame(minHeight: 44)
                }
            }
        }
    }

    private var composerLayout: some View {
        VStack(spacing: 6) {
            photoPreparation
            if reply != nil || hasImage || place != nil || presence != nil || preview != nil {
                VStack(spacing: 5) { attachments }
                    .padding(8)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            }
            if let mapControls, mapControls.recording {
                HStack(spacing: 8) {
                    Text(L10n.joining([L10n.ui("发到"), room.title])).lineLimit(1).font(.footnote.bold())
                    Spacer(minLength: 0)
                    mapControls
                }
                .padding(.leading, 14)
                .background(.regularMaterial, in: Capsule())
            }
            if mapControls == nil && !suggestions.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(suggestions) { author in
                            Button {
                                text += author.name + " "
                            } label: {
                                HStack {
                                    ChatPortrait(name: author.name, url: author.avatarUrl, size: 28, look: author.avatarLook)
                                    Text(author.name)
                                }.frame(minHeight: 44)
                            }
                        }
                    }
                }.scrollIndicators(.hidden)
            }
            controls
        }
        .disabled((mapControls != nil && busy) || attachment?.phase == .sending)
        .tint(mapControls == nil ? .blue : HikingDiscoveryStyle.forest)
        .padding(.horizontal, mapControls?.recording == true ? 0 : 14)
        .padding(.top, mapControls == nil || editingMap ? 8 : 0)
        .padding(.bottom, mapControls == nil ? 8 : (focused ? 10 : 4))
        .background {
            if mapControls?.recording == true && editingMap && hasImage {
                RoundedRectangle(cornerRadius: 22).fill(.regularMaterial).padding(-8)
            } else if mapControls == nil || editingMap && mapControls?.recording != true {
                Rectangle().fill(.bar).ignoresSafeArea(edges: .bottom)
            }
        }
    }

    private var editor: some View {
        composerLayout
        // End marked-text input through the owning FocusState before removing the field.
        .onChange(of: mapControls?.openingChat) { _, opening in
            if opening == true { focused = false }
        }
        // UIKit finishes dismissing the album after showAlbum turns false.
        // Keep the recording input mounted until finishAlbum can restore focus.
        .onChange(of: editingMap || (mapControls?.recording == true &&
            (showAlbum || resumeKeyboard || showPin || tool != nil)), initial: true) { _, editing in
            mapControls?.composing = editing
        }
        .onDisappear { visible = false; mapControls?.composing = false }
        .onAppear {
            visible = true
            if let mapControls, mapControls.recording, !mapControls.openingChat { focused = true }
            restoreFailedDraft()
        }
        .onChange(of: failedText?.id) { restoreFailedDraft() }
        .onChange(of: reply?.id) { _, value in if visible && value != nil { focused = true } }
        .onChange(of: runtime.mentionTarget) { _, author in
            guard visible,room.type != "direct",let author,runtime.activeRoom?.id == room.id else { return }
            runtime.mentionTarget = nil
            guard tagged.count < 10 else { feedback.warning(L10n.ui("最多提及 10 位成员"), source: "chat.composer"); return }
            let label = "@\(author.name)"
            guard !tagged.values.contains(label) else { feedback.warning(L10n.ui("该昵称已在提及列表中"), source: "chat.composer"); return }
            tagged[author.id] = label
            text += label+" "
            focused = true
        }
        .onChange(of:text) { _, draft in tagged = tagged.filter { draft.contains($0.value) } }
        .onChange(of: mention) { _, value in
            if let value { text += "@\(value) "; mention = nil; focused = true }
        }
    }

    var body: some View {
        editor
        // A system overlay can take the first responder without the hiker closing the composer.
        .onChange(of: scene) { _, phase in
            if phase == .inactive && canRestoreMapInput && mapFocused {
                interruptedMapInput = true
            } else if phase == .background, mapControls?.recording == true {
                focused = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.userDidTakeScreenshotNotification)) { _ in
            guard canRestoreMapInput, scene != .background else { return }
            interruptedMapInput = true
        }
        .task(id: interruptedMapInput && scene == .active && !mapFocused) {
            guard interruptedMapInput, scene == .active, !mapFocused, canRestoreMapInput else { return }
            mapFocused = true
        }
        .task(id: mapFocused && scene == .active) {
            guard mapFocused, scene == .active else { return }
            await runtime.refreshComposerAccess(room.id)
        }
        .onChange(of: mapFocused) { _, active in
            if active { interruptedMapInput = false }
        }
        .onChange(of: attachment?.id, initial: true) { _, id in
            guard mapControls == nil else { return }
            if id != nil { focused = false; imageSession?.viewingImage = true }
            selectedPreview = attachment
        }
        .fullScreenCover(item: $selectedPreview, onDismiss: { imageSession?.viewingImage = false }) { draft in
            photoReview(draft)
        }
        .task(id: room.id) {
            albumStore = try? await runtime.store()
            await runtime.refreshComposerAccess(room.id)
        }
        .background {
            ChatAttachmentPresenter(visible: showAlbum, config: attachmentConfiguration, didClose: finishAlbum, open: presentAlbum)
                .frame(width: 0, height: 0)
        }
        .onChange(of: allowImage) { _, enabled in
            if !enabled { albumPreparation.clear(); showAlbum = false; removeAttachment() }
        }
        .onChange(of: runtime.generation) { _, _ in albumPreparation.clear(); showAlbum = false }
        .onChange(of: room.visibilityRevision) { _, _ in albumPreparation.clear(); showAlbum = false }
        .onChange(of: room.team?.membershipEpoch) { _, _ in albumPreparation.clear(); showAlbum = false }
        .onChange(of: categories) { _, _ in showAlbum = false }
        .onChange(of: runtime.activeRoom?.id) { _, id in
            if id != room.id { albumPreparation.clear(); showAlbum = false; tool = nil; initialCategory = nil }
        }
        .sheet(item: $tool, onDismiss: {
            if restoreToolFocus, runtime.activeRoom?.id == room.id { focused = true }
            restoreToolFocus = false
        }) { selection in
            ChatToolView(tool: selection, room: room, draft: Binding(get: { text }, set: { text = $0 }),
                         onSend: sent, draftRange: draftSelection.range, restoreRange: restoreSelection,
                         allowScheduleDraft: maySchedule)
        }
        .sheet(isPresented: $showPin) {
            if let route = room.team?.routeVersionId {
                ChatPinPicker(route: route) { submit(pin: $0) }
            }
        }
    }

    private var categories: [String] {
        guard mapControls == nil else { return [] }
        return switch room.type {
        case "destination": ["提到地点", "大致位置", "路线", "行程"]
        case "team": ["位置", "路线", "行程", "集合点", "装备清单", "重要通知"]
        default: room.chatIsStranger ? ["收藏"] : ["地点", "路线", "行程", "收藏"]
        }
    }

    private func presentAlbum() {
        guard mapControls == nil || allowImage else { return }
        guard albumPreparation.task == nil, !busy, !hasImage, !ChatCompositionProbe.active, runtime.activeRoom?.id == room.id else { return }
        albumTrace = UUID().uuidString
        ChatPhotoTiming.mark("plus", albumTrace)
        albumDraft = text
        albumEpoch = runtime.generation
        resumeKeyboard = mapControls?.recording == true ? editingMap : focused
        focused = false
        initialCategory = nil
        imageSession?.viewingImage = true
        showAlbum = true
    }

    private func finishAlbum() {
        defer { resumeKeyboard = false }
        imageSession?.viewingImage = false
        guard runtime.activeRoom?.id == room.id, albumEpoch == runtime.generation else { return }
        initialCategory = nil
        guard resumeKeyboard else { return }
        if mapControls?.recording == true {
            guard visible, mapControls?.openingChat == false else { return }
            wantsMapFocus = true
            interruptedMapInput = true
        } else {
            focused = true
        }
    }

    private var attachmentConfiguration: ChatAlbumPicker {
        var config = ChatAlbumPicker(roomType: room.type, limit: room.chatImageLimit, caption: albumDraft,
                        categories: categories, onSend: { _,_,_,_,_ in throw ChatFailure.stale },
                        onCancel: { showAlbum = false }, roomTitle: room.title, feedback: feedback,
                        draftStore: albumStore, roomID: room.id, timingID: albumTrace,
                        handoff: prepareAlbum, restorePending: { picker in
                            albumPreparation.restore(picker, room: room, epoch: albumEpoch)
                        })
        if mapControls == nil {
            config.page = attachmentPage
            config.initial = initialCategory
        }
        return config
    }

    private func attachmentPage(_ name: String) -> AnyView {
        let valid = { showAlbum && runtime.generation == albumEpoch && runtime.activeRoom?.id == room.id }
        let finish = {
            guard valid() else { return }
            showAlbum = false
        }
        return AnyView(Group {
            switch name {
            case "位置", "大致位置":
                ChatAttachmentMap(room: room, attach: { identity, location in
                    guard valid() else { return }
                    presence = identity
                    preview = location
                    if text.isEmpty { text = L10n.ui("分享大致位置") }
                    finish()
                }, finish: finish, mention: { target in
                    guard valid() else { return }
                    place = target
                    presence = nil
                    preview = nil
                    resumeKeyboard = true
                    finish()
                })
            case "集合点", "装备清单", "重要通知":
                ChatCardsView(room: room, tool: ChatTool(name))
            default:
                ChatAttachmentResources(name: name, room: room, draft: Binding(get: { text }, set: {
                    if valid() { text = $0 }
                }), finish: finish)
            }
        }
        .environment(runtime)
        .environment(\.appFeedback, feedback)
        .environment(\.destinationAPI, runtime.destinationAPI)
        .environment(\.hikingPlanningActions, HikingPlanningActions(api: runtime.destinationAPI)))
    }

    private func prepareAlbum(_ picker: ChatAlbumController) {
        let epoch = albumEpoch
        let currentRoom = room
        let draft = albumDraft
        let caption = picker.session.caption
        let selectedReply = reply?.id
        let ids = tagged.filter { caption.contains($0.value) }.keys.sorted()
        let destination = room.type == "destination"
        let identity = presence
        let location = preview
        let metadata = ChatSend(clientMessageId: UUID().uuidString, kind: "image", body: caption,
            replyToId: selectedReply, topicPlaceId: place?.id, mentionAuthorIds: ids.isEmpty ? nil : ids,
            presenceSnapshot: destination ? (identity ?? sharing.confirmedIdentity(for: room)) : nil,
            location: destination ? ChatLocationInput(state: location == nil ? "omitted" : "attached", previewId: location?.previewId) : nil)
        let valid = {
            guard runtime.generation == epoch, let active = runtime.activeRoom else { return false }
            return active.id == currentRoom.id && active.visibilityRevision == currentRoom.visibilityRevision &&
                active.team?.membershipEpoch == currentRoom.team?.membershipEpoch && active.chatImageLimit > 0
        }
        guard showAlbum, !busy, valid() else { return }
        ChatPhotoTiming.mark("handoff", picker.config.timingID, link: metadata.clientMessageId, n: picker.session.selected.count)
        let started = albumPreparation.start(picker, room: currentRoom, epoch: epoch, runtime: runtime, metadata: metadata, validate: valid) {
            photos, _, original, grouped, sources in
            guard valid() else { throw ChatFailure.stale }
            if let location, (ChatDate.parse(location.expiresAt) ?? .distantPast) <= Date() { throw ChatFailure.stale }
            if let sampled = ChatDate.parse(identity?.sampledAt), -sampled.timeIntervalSinceNow > 60 { throw ChatFailure.stale }
            try await runtime.submitAlbum(photos, sources: sources, highQuality: original, grouped: grouped,
                metadata: metadata, room: currentRoom, originalDraft: draft, epoch: epoch, preserveNewDraft: true)
            guard valid() else { return }
            if text.isEmpty { tagged = [:] }
            if reply?.id == selectedReply { reply = nil }
            if place?.id == metadata.topicPlaceId { place = nil }
            if presence?.sampledAt == identity?.sampledAt { presence = nil }
            if preview?.previewId == location?.previewId { preview = nil }
        }
        if started {
            showAlbum = false
            sent()
        }
    }

    private func photoReview(_ draft: ChatImageDraft) -> some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let image = draft.preview {
                    Image(uiImage: image).resizable().scaledToFit()
                } else if draft.phase != .failed {
                    ProgressView(L10n.ui("正在准备图片"))
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 12) {
                    if let message = draft.error { Text(message).font(.footnote) }
                    if let reply { Text(L10n.ui("回复 ") + reply.shortText).font(.caption).lineLimit(1) }
                    if let preview { Label(preview.label, systemImage: "location") }
                    if let place { Label(place.name, systemImage: "mappin") }
                    if !text.isEmpty && draft.caption.isEmpty {
                        Button(L10n.ui("复制当前草稿作为配文")) { draft.caption = text }.font(.footnote)
                    }
                    HStack(alignment: .bottom) {
                        TextField(L10n.ui("添加配文…"), text: Binding(get: { draft.caption }, set: { draft.caption = $0 }), axis: .vertical)
                            .lineLimit(1...5).padding(12).background(.thinMaterial, in: .rect(cornerRadius: 20))
                        Button(L10n.ui("发送")) { submit() }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                            .disabled(!canSendImage || attachment?.id != draft.id)
                            .accessibilityIdentifier("chat.photo.confirm")
                    }
                }.padding().background(.bar)
            }
            .navigationTitle(L10n.ui("发送到 ") + room.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.ui("取消")) { discardPhoto = true }.disabled(busy)
                }
            }
            .confirmationDialog(L10n.ui("放弃这张照片和配文？"), isPresented: $discardPhoto, titleVisibility: .visible) {
                Button(L10n.ui("放弃"), role: .destructive) { removeAttachment() }
                Button(L10n.ui("继续编辑"), role: .cancel) {}
            }
        }.preferredColorScheme(.dark).interactiveDismissDisabled()
    }

    @ViewBuilder private var attachments: some View {
        if let reply {
            chip(L10n.ui("回复 ") + (reply.author?.name ?? "") + " · " + reply.shortText, symbol: "arrowshape.turn.up.left") {
                self.reply = nil
            }
        }
        if hasImage {
            HStack(spacing: 4) {
                ChatAttachmentPreview(image: attachment?.preview,
                                      stage: attachmentStage, compact: mapControls != nil && !editingMap,
                                      retry: {
                                          if attachment?.record == nil { presentAlbum() }
                                          else { runtime.retryImage(in: room.id) }
                                      },
                                      remove: removeAttachment)
                if let mapControls, !editingMap && !mapControls.recording { mapControls }
            }
        }
        if let place { chip(L10n.ui("提到 ") + place.name, symbol: "mappin") { self.place = nil } }
        if let presence {
            let status = ["onsite": L10n.ui("现场"), "offsite": L10n.ui("场外")][presence.identity] ?? L10n.ui("位置未知")
            chip(L10n.ui("本条身份 · ") + status, symbol: "location") { self.presence = nil; preview = nil }
        }
        if let preview {
            chip(L10n.ui("将附带大致位置 · ") + preview.label, symbol: "location.circle") { self.preview = nil }
        }
    }

    private func chip(_ title: String, symbol: String, remove: @escaping () -> Void) -> some View {
        HStack {
            Label(title, systemImage: symbol).font(.footnote).lineLimit(2)
            Spacer()
            Button(L10n.ui("移除"), systemImage: "xmark.circle.fill", action: remove).labelStyle(.iconOnly)
        }.padding(.horizontal, 6)
    }

    @ViewBuilder private var tools: some View {
        Button(L10n.ui("照片与拍摄"), systemImage: "photo", action: presentAlbum)
        Button(L10n.ui("收藏"), systemImage: "star") {
            if categories.contains("收藏") { presentAlbum(); initialCategory = "收藏" }
            else { tool = ChatTool("收藏") }
        }
        Button(L10n.ui("语音转文字"), systemImage: "waveform") { openEditor("语音转文字") }
        Button(L10n.ui("展开编辑"), systemImage: "arrow.up.left.and.arrow.down.right") { openEditor("展开编辑") }
        if maySchedule && !trimmed.isEmpty {
            Button(L10n.ui("定时发送"), systemImage: "clock.badge.checkmark") { openEditor("定时发送") }
        }
        if room.canScheduleText {
            Button(L10n.ui("定时消息"), systemImage: "clock") { tool = ChatTool("定时消息") }
        }
        if room.type == "destination" {
            if let places = room.places, !places.isEmpty {
                Menu(L10n.ui("提到地点"), systemImage: "mappin.and.ellipse") {
                    ForEach(places) { item in Button(item.name) { place = item } }
                }
            }
            Button(L10n.ui("标记本条现场或场外身份"), systemImage: "location") { locate(false) }
            Button(L10n.ui("预览本条大致位置"), systemImage: "location.circle") { presentAlbum(); initialCategory = "大致位置" }
        }
        if room.chatHasPinTool {
            Button(L10n.ui("发送静态位置卡"), systemImage: "mappin.circle") { showPin = true }
                .disabled(hasImage || !trimmed.isEmpty)
        }
    }

    private func removeAttachment() {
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
                if attach {
                    preview = try await probe.preview(room: room, runtime: runtime)
                    if text.isEmpty { text = L10n.ui("分享大致位置") }
                }
            } catch { if !Task.isCancelled { feedback.error(ChatAttachmentError.message(error), source: "chat.composer") } }
        }
    }

    private func submit(pin: ChatPin? = nil) {
        guard !busy, albumPreparation.task == nil, room.id == runtime.activeRoom?.id, room.chatAllowsSend else { return }
        guard !ChatCompositionProbe.active else {
            feedback.warning(L10n.ui("请先完成选词"), source: "chat.composer")
            return
        }
        let draftID = attachment?.id
        if hasImage {
            guard canSendImage, draftID != nil, pin == nil else { return }
        } else if pin == nil && trimmed.isEmpty { return }
        guard trimmed.count <= 500, trimmed.utf8.count <= 8192,
              trimmed.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline }).count <= 8,
              !trimmed.contains("\0") else {
            feedback.warning(L10n.ui("每条消息最多 500 个字符、8 行和 8192 字节，请精简后重试。"), source: "chat.composer")
            return
        }
        if let sampled = ChatDate.parse(presence?.sampledAt), -sampled.timeIntervalSinceNow > 60 {
            feedback.warning(L10n.ui("现场身份已过期，请重新获取或移除。"), source: "chat.composer")
            return
        }
        if let preview, (ChatDate.parse(preview.expiresAt) ?? .distantPast) <= Date() {
            feedback.warning(L10n.ui("位置预览已过期，请重新预览或移除位置。"), source: "chat.composer")
            return
        }
        let kind = pin != nil ? "team_pin" : !hasImage ? "text" : trimmed.isEmpty ? "image" : "image_text"
        let retry = kind == "text" && failedText?.body == trimmed && reply == nil && place == nil &&
            preview == nil && presence == nil ? failedText : nil
        let publicRoom = room.type == "destination"
        let automatic = publicRoom && presence == nil && sharing.request != nil
        let authors = tagged.filter { trimmed.contains($0.value) }.keys.sorted()
        let metadata = ChatSend(clientMessageId: UUID().uuidString, kind: kind,
            body: trimmed.isEmpty ? nil : trimmed, pin: pin, replyToId: reply?.id,
            topicPlaceId: place?.id, mentionAuthorIds: authors.isEmpty ? nil : authors,
            presenceSnapshot: publicRoom ? (presence ?? ChatPresenceInput(identity: "unknown")) : nil,
            location: publicRoom ? ChatLocationInput(state: preview == nil ? "omitted" : "attached",
                                                      previewId: preview?.previewId) : nil)
        // A new map message can queue while the user types the next one.
        // Recording has its own close-on-send editor, and retries reuse their original ID.
        if kind == "text", retry == nil, mapControls?.recording != true {
            // A public share already supplies verified samples. Never delay the
            // text outbox for a fresh GPS fix or reuse an expired identity.
            var metadata = metadata
            if automatic { metadata.presenceSnapshot = sharing.confirmedIdentity(for: room) }
            do {
                try runtime.submitText(metadata, in: room)
                tagged = [:]
                reply = nil
                preview = nil
                presence = nil
                place = nil
                if mapControls == nil { sent() }
            } catch { if !Task.isCancelled { feedback.error(error.localizedDescription, source: "chat.composer") } }
            return
        }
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
                if draftID == nil && trimmed == (metadata.body ?? "") { text = "" }
                tagged = [:]
                reply = nil
                preview = nil
                presence = nil
                place = nil
                sent()
            } catch { if !Task.isCancelled { feedback.error(error.localizedDescription, source: "chat.composer") } }
        }
    }
}

struct ChatPinPicker: View {
    let route: String
    var confirm = L10n.ui("发送")
    let send: (ChatPin) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: CLLocationCoordinate2D?
    @State private var label = ""

    var body: some View {
        NavigationStack {
            MapReader { reader in
                Map(initialPosition: .userLocation(fallback: .automatic)) {
                    if let selected { Marker(label.isEmpty ? L10n.ui("集合点") : label, coordinate: selected) }
                }
                .onTapGesture { point in selected = reader.convert(point, from: .local) }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading) {
                    Text(L10n.ui("轻点地图选点。发送后，队员可以在历史消息中查看该精确坐标。")).font(.footnote)
                    TextField(L10n.ui("位置名称"), text: $label).textFieldStyle(.roundedBorder)
                    if label.unicodeScalars.count > 128 {
                        Text(L10n.ui("位置名称过长")).font(.caption).foregroundStyle(.red)
                    }
                }.padding().background(.regularMaterial)
            }
            .navigationTitle(L10n.ui("静态位置卡")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirm) {
                        guard let selected else { return }
                        send(ChatPin(source: "manual", point: .selected(onMap: selected),
                                     label: label.isEmpty ? "集合点" : label, sampledAt: Date().ISO8601Format(),
                                     routeVersionId: route))
                        dismiss()
                    }.disabled(selected == nil || label.unicodeScalars.count > 128)
                }
            }
        }
    }
}
