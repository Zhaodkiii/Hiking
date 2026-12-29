import SwiftUI

struct RecordingLiveShareToggle: View {
    let live: RecordingLiveSession
    @EnvironmentObject private var recording: HikingRecordingSession

    var placeDetails = true
    @State private var confirming = false
    @Environment(\.appFeedback) private var feedback

    private func reportShareFailure() {
        feedback.error(L10n.ui("无法更新公开设置，请检查登录状态和本地存储"), source: "recording.share")
    }

    var body: some View {
        let broadcast = recording.broadcast
        Toggle(isOn: Binding(get: { broadcast.isPublic }, set: { value in
            if value { confirming = true }
            else {
                do { try broadcast.makePrivate(recording) }
                catch { broadcast.stop(); live.sharing.stop(); reportShareFailure() }
            }
        })) {
            if placeDetails {
                PlaceLabel(L10n.ui("公开本次徒步"), icon: "globe", hint: L10n.ui("包含完整轨迹、标记和照片"))
            } else { Text(L10n.ui("公开本次徒步")) }
        }
        .padding(.vertical, placeDetails ? 12 : 0)
        .disabled(!recording.canResume || (placeDetails && !broadcast.isPublic && !live.canShareInPlace))
        .alert(L10n.ui("公开本次徒步？"), isPresented: $confirming) {
            Button(L10n.ui("取消"), role: .cancel) {}
            Button(L10n.ui("公开")) {
                do {
                    try broadcast.start(recording)
                    if placeDetails { live.sharing.start() }
                } catch { reportShareFailure() }
            }
        } message: {
            Text((placeDetails ? L10n.ui("将同时开启位置共享。") : "") + L10n.ui("共享位置时，现场所有人（含场外成员）能看到从起点开始的精确轨迹、运动数据、标记和照片。结束后将备份并发布本次线路，其他人可查看和下载。"))
        }
        if placeDetails && broadcast.isPublic {
            Divider()
            HStack {
                PlaceLabel(L10n.ui("同步间隔"), icon: "clock",
                           hint: broadcast.delayed ? L10n.ui("同步延迟，将自动重试") :
                               live.sharing.mine == nil ? L10n.ui("位置共享生效后展示轨迹") : nil)
                Spacer()
                Picker(L10n.ui("同步间隔"), selection: Bindable(broadcast).interval) {
                    Text(L10n.ui("30 秒")).tag(30)
                    Text(L10n.ui("1 分钟")).tag(60)
                    Text(L10n.ui("2 分钟")).tag(120)
                }.labelsHidden()
            }
            .frame(minHeight: 57)
        }
    }
}

@MainActor final class RecordingChatZoomSource {
    weak var comments: UIView?
    weak var button: UIView?

    var view: UIView? {
        [comments, button].compactMap { $0 }.first { $0.window != nil && !$0.bounds.isEmpty }
    }

    struct Anchor: UIViewRepresentable {
        let source: RecordingChatZoomSource
        let slot: ReferenceWritableKeyPath<RecordingChatZoomSource, UIView?>

        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.isUserInteractionEnabled = false
            source[keyPath: slot] = view
            return view
        }

        func updateUIView(_ view: UIView, context: Context) {
            source[keyPath: slot] = view
        }
    }
}

struct RecordingMapComments: View {
    let live: RecordingLiveSession
    @ObservedObject var recording: HikingRecordingSession
    let availableHeight: CGFloat
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let room = live.room, live.commentsEnabled, !live.showingPeople {
            let expanded = live.expandedComments || live.inputOpen
            let minimumHeight: CGFloat = live.inputOpen ? 64 : 140
            let suspended = recording.recordingRouteOffCourse(at: .now) || availableHeight < minimumHeight
            VStack(alignment: .leading, spacing: 0) {
//                if !suspended && !live.inputOpen && runtime.transcript.contains(where: {
//                    $0.roomId == room.id && $0.kind != "withdrawn" && $0.kind != "revoked"
//                }) {
//                    Button {
//                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
//                            live.expandedComments.toggle()
//                        }
//                    } label: {
//                        HStack(spacing: 6) {
//                            Text("弹幕").font(.footnote.weight(.semibold))
//                            Image(systemName: "chevron.down").font(.caption2.bold())
//                                .rotationEffect(.degrees(expanded ? 180 : 0))
//                        }
//                        .padding(.horizontal, 12)
//                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
//                        .frame(minHeight: 30)
//                        .background(.thinMaterial, in: Capsule())
//                        .glassEffect(.regular.interactive(), in: .capsule)
//                        .frame(height: 44)
//                        .contentShape(Rectangle())
//                    }
//                    .buttonStyle(.plain)
//                    .accessibilityLabel(expanded ? "收起弹幕" : "展开弹幕")
//                    .accessibilityIdentifier(expanded ? "recording.collapseComments" : "recording.expandComments")
//                }
                if expanded {
                    LiveMapComments(enabled: true, open: live.openMapChat,
                                    inset: 0, session: live.session, suspended: suspended, recording: recording,
                                    heightLimit: max(0, availableHeight - (live.inputOpen ? 0 : 44)),
                                    inspect: { live.member = $0 })
                } else if !suspended {
                    RecordingLatestComment(live: live, room: room, recording: recording)
                        .padding(.top, 4)
                }
            }
            .background { RecordingChatZoomSource.Anchor(source: live.chatZoomSource, slot: \.comments) }
            .id(room.id)
        }
    }
}

struct RecordingLiveInput: View {
    @Bindable var live: RecordingLiveSession
    @Environment(ChatRuntime.self) private var runtime

    var body: some View {
        if let room = live.room {
            let controls = LiveMapChatControls(showDanmaku: $live.commentsEnabled, composing: $live.composing,
                                               roomID: room.id, open: live.openMapChat, recording: true,
                                               openingChat: live.openingChat)
            VStack(alignment: .leading, spacing: 8) {
                if live.inputOpen && room.chatAllowsSend {
                    ChatComposer(room: room, sharing: live.sharing, reply: Binding(
                        get: { live.session.draftReply?.roomId == room.id ? live.session.draftReply : nil },
                        set: { live.session.draftReply = $0 }
                    ), mention: $live.mention,
                                 mapControls: controls) { live.composing = false; live.inputOpen = false }
                } else if !room.chatAllowsSend {
                    HStack {
                        Text(room.chatRestriction)
                            .font(.footnote).frame(maxWidth: .infinity, minHeight: 44)
                            .padding(.horizontal, 10).background(.regularMaterial, in: Capsule())
                        controls
                    }.padding(.horizontal, 14)
                }
            }
            .id(room.id)
            // Focus can leave before UIKit has finished hiding the keyboard.
            // Keep the editor mounted until both signals have settled.
            .onChange(of: live.composing || live.mapKeyboardVisible) { _, editing in
                if !editing && !live.openingChat && !live.hasUnsentPhoto { live.inputOpen = false }
            }
            .onChange(of: live.mention) { if live.mention != nil { live.inputOpen = true } }
            .onChange(of: live.hasUnsentPhoto) { _, hasPhoto in
                if !hasPhoto && !live.composing { live.inputOpen = false }
            }
        } else if live.joined {
            Button(L10n.ui("现场连接已中断，重新进入"), systemImage: "arrow.clockwise") {
                if live.activeTeam { live.select(.team, runtime: runtime) }
                else { live.openPlaceSheet() }
            }
                .buttonStyle(.glass)
        }
    }
}

struct RecordingLiveChatStatus: View {
    @ObservedObject var recording: HikingRecordingSession
    var sharing: ChatPublicShare? = nil

    var body: some View {
        HStack(spacing: 10) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                HStack(spacing: 6) {
                    Circle().fill(recording.phase == .recording ? Color.green : .orange)
                        .frame(width: 8, height: 8)
                    Text(recording.phase == .recording ? L10n.ui("记录中") : L10n.ui("已暂停"))
                    Text(Duration.seconds(recording.seconds).formatted(.time(pattern: .hourMinuteSecond)))
                        .monospacedDigit()
                }.font(.subheadline.weight(.medium))
            }
            Spacer(minLength: 0)
            if let sharing, sharing.request != nil {
                Button(L10n.ui("关闭共享")) { sharing.stop() }.buttonStyle(.bordered)
            }
            if recording.phase == .recording {
                Button(L10n.ui("暂停"), systemImage: "pause.fill") {
                    recording.pause()
                }.buttonStyle(.bordered).accessibilityIdentifier("recording.live.pause")
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 16).padding(.vertical, 6)
        .background(.bar)
        .tint(.outingGreen)
    }
}

extension View {
    func recordingLive(_ live: RecordingLiveSession) -> some View {
        modifier(RecordingLiveHost(live: live)).modifier(RecordingTeamHost(live: live))
    }
}

/// Present only auxiliary views. The parent keeps its existing MapKit view and
/// owns the recording session throughout these interactions.
private struct RecordingLiveHost: ViewModifier {
    @Bindable var live: RecordingLiveSession
    @State private var directTarget: OutingPerson?
    @Environment(ChatRuntime.self) private var runtime
    @EnvironmentObject private var recording: HikingRecordingSession
    @Environment(\.scenePhase) private var scene

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if live.showingPeople {
                    HikingLivePeoplePanel(layer: live.selection, profile: { live.member = $0.author },
                                          onDirect: { room, target in
                        live.sharing.stop()
                        directTarget = target
                        live.privateRoom = room
                    })
                    .onReceive(live.selection.$selection) { if $0.isEmpty { live.showingPeople = false } }
                }
            }
            .navigationDestination(item: $live.member) { author in
                if let room = live.room {
                    ChatProfilePage(room: room, author: author, onBlocked: { live.leave() })
                }
            }
            .navigationDestination(item: $live.privateRoom) { target in
                HikingChatConversation(roomID: target.id, outing: directTarget)
            }
            .chatNotice(Binding(get: {
                if case .place? = live.sheet { return nil }
                return live.notice
            }, set: { live.notice = $0 }))
            .onChange(of: live.sharing.request) {
                guard let room = live.room, scene == .active, recording.canResume else {
                    live.sharing.stop()
                    return
                }
                live.sharing.runIfNeeded(room: room, runtime: runtime)
            }
            .onChange(of: live.sharing.warning) { _, warning in
                if let warning, !live.showingChat { live.notice = warning; live.sharing.warning = nil }
            }
            .onChange(of: runtime.lastError) { _, message in
                if let message, live.room != nil, !live.showingChat {
                    live.notice = message
                    runtime.lastError = nil
                }
            }
            .onChange(of: live.room?.revision) { live.sharing.stop() }
            .onChange(of: live.privateRoom?.id) { old, new in
                if old != nil, new == nil, let roomID = live.roomID {
                    directTarget = nil
                    Task {
                        do { try await runtime.open(roomID: roomID) }
                        catch { if live.roomID == roomID { live.notice = error.localizedDescription } }
                    }
                }
            }
            .onChange(of: runtime.destinationAPI.accountID) { live.endSession() }
            .onChange(of: recording.phase) { _, phase in
                recording.broadcast.wake()
                if phase != .recording { live.team.stopSharing() }
                if phase == .ready { live.endSession() }
            }
            .onChange(of: recording.location) { _, fix in
                guard let fix, live.sharing.request != nil, let geometry = live.sharing.geometry,
                      fix.horizontalAccuracy > 0, fix.horizontalAccuracy <= 100,
                      abs(fix.timestamp.timeIntervalSinceNow) < 8 else { return }
                if ChatMapGeometry.identity(fix, geometry: geometry) == "offsite" {
                    live.sharing.stop()
                    live.notice = L10n.ui("已离开地点范围，位置共享已关闭。")
                }
            }
            .onChange(of: recording.broadcast.interval) { recording.broadcast.wake() }
            .onChange(of: recording.mapAuthorization) { _, value in
                if value == .restricted || value == .denied { live.sharing.stop(); live.team.stopSharing() }
            }
            .onChange(of: scene) { _, value in if value == .background { live.suspend() } }
            .onDisappear {
                if !live.mapCovered && live.privateRoom == nil { live.suspend() }
            }
            .task(id: "\(live.room?.id ?? "")-\(live.room?.revision ?? -1)-\(scene == .background)") {
                if scene != .background, live.joined, !live.activeTeam { await live.monitor() }
            }
    }
}

private struct RecordingLatestComment: View {
    let live: RecordingLiveSession
    let room: ChatRoom
    let recording: HikingRecordingSession
    @Environment(ChatRuntime.self) private var runtime
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hiddenKey: String?

    var body: some View {
        let last = runtime.messages.last { $0.roomId == room.id && !["revoked", "withdrawn"].contains($0.kind) }
        Group {
            if let last, last.liveKey != hiddenKey || last.clientMessageId.flatMap({ runtime.pending[$0] }) != nil {
                LiveCommentRow(message: last, inspect: { live.member = $0 }, show: { live.expandedComments = true })
                    .id(last.liveKey)
                    .frame(maxWidth: 290, alignment: .leading)
                    .environment(\.chatImageSession, live.session)
                    .environment(\.chatImageRecording, recording)
                    .environment(\.chatImageSharing, live.sharing)
                    .transition(reduced ? .identity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduced ? nil : .easeOut(duration: 0.2), value: last?.liveKey)
        .task(id: last?.liveKey) {
            guard let last else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            withAnimation(reduced ? nil : .easeOut(duration: 0.2)) { hiddenKey = last.liveKey }
        }
    }
}
