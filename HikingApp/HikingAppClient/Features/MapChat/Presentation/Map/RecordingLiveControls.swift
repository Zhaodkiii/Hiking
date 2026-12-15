import SwiftUI

struct RecordingLiveEntry: View {
    @Bindable var live: RecordingLiveSession

    var body: some View {
        if live.joined {
            Menu {
                Button("现场人员 · \(live.people.count)", systemImage: "person.2") {
                    live.showPeople(live.people)
                }
                .disabled(live.people.isEmpty)
                Button("换地点", systemImage: "arrow.left.arrow.right") { live.choosing = true }
                Button("退出现场", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                    if live.sharing.request != nil || live.hasUnsentPhoto { live.confirmingExit = true }
                    else { live.leave() }
                }
            } label: {
                HStack(spacing: 7) {
                    Circle().fill(live.connectionDelayed || live.room == nil ? Color.orange : Color.green)
                        .frame(width: 8, height: 8)
                    VStack(spacing: 1) {
                        Text(live.title).font(.subheadline.bold()).lineLimit(1)
                        if live.connectionDelayed || live.room == nil {
                            Text("现场更新延迟").font(.caption2)
                        } else {
                            Text("\(live.people.count) 人共享位置").font(.caption2)
                        }
                    }
                    Image(systemName: "chevron.down").font(.caption.bold())
                }
                .padding(.horizontal, 14).frame(minHeight: 44)
                .glassEffect(.regular.interactive(), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("recording.live.place")
        } else {
            Button { live.choosing = true } label: {
                Label("附近现场", systemImage: "person.2.wave.2")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Capsule())
                    .glassEffect(.regular.interactive(), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("recording.live.nearby")
        }
    }
}

struct RecordingLiveShareToggle: View {
    let live: RecordingLiveSession
    @EnvironmentObject private var recording: HikingRecordingSession

    var body: some View {
        HikingLiveSharing(sharing: live.sharing, enabled: recording.phase == .recording && live.room != nil)
    }
}

struct RecordingLiveInput: View {
    @Bindable var live: RecordingLiveSession
    let hideComments: Bool
    @Environment(ChatRuntime.self) private var runtime
    @EnvironmentObject private var recording: HikingRecordingSession

    var body: some View {
        if let room = live.room {
            let controls = LiveMapChatControls(showDanmaku: $live.commentsEnabled, composing: $live.composing,
                                               roomID: room.id, open: openChat, recording: true)
            VStack(alignment: .leading, spacing: 8) {
                LiveMapComments(enabled: live.commentsEnabled, composing: live.composing, open: openChat,
                                inset: 0, session: live.session, suspended: hideComments, recording: recording,
                                inspect: { live.member = $0 })
                if room.chatAllowsSend {
                    ChatComposer(room: room, sharing: live.sharing, reply: Binding(
                        get: { live.session.draftReply?.roomId == room.id ? live.session.draftReply : nil },
                        set: { live.session.draftReply = $0 }
                    ), mention: $live.mention,
                                 mapControls: controls) { live.composing = false }
                } else {
                    HStack {
                        Text(room.chatRestriction)
                            .font(.footnote).frame(maxWidth: .infinity, minHeight: 44)
                            .padding(.horizontal, 10).background(.regularMaterial, in: Capsule())
                        controls
                    }.padding(.horizontal, 14)
                }
            }
            .id(room.id)
        } else if live.joined {
            Button("现场连接已中断，重新进入", systemImage: "arrow.clockwise") { live.choosing = true }
                .buttonStyle(.glass)
        }
    }

    private func openChat() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        live.showingChat = true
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
                    Text(recording.phase == .recording ? "记录中" : "已暂停")
                    Text(Duration.seconds(recording.seconds).formatted(.time(pattern: .hourMinuteSecond)))
                        .monospacedDigit()
                }.font(.subheadline.weight(.medium))
            }
            Spacer(minLength: 0)
            if let sharing, sharing.request != nil {
                Button("关闭共享") { sharing.stop() }.buttonStyle(.bordered)
            }
            if recording.phase == .recording {
                Button("暂停", systemImage: "pause.fill") {
                    sharing?.stop()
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
        modifier(RecordingLiveHost(live: live))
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
            .sheet(isPresented: $live.choosing) { RecordingLiveChooser(live: live) }
            .confirmationDialog("退出\(live.title)现场？", isPresented: $live.confirmingExit,
                                titleVisibility: .visible) {
                Button("退出现场", role: .destructive) { live.discardPhoto(); live.leave() }
                Button("取消", role: .cancel) {}
            } message: { Text(live.hasUnsentPhoto ? "将放弃未发送的图片并停止位置共享，跟线和记录继续。" : "将停止位置共享，跟线和记录继续") }
            .sheet(isPresented: $live.showingPeople, onDismiss: {
                live.selection.dismiss()
                if let room = live.pendingPrivateRoom {
                    live.privateRoom = room
                    live.pendingPrivateRoom = nil
                }
                live.member = live.pendingMember
                live.pendingMember = nil
            }) {
                HikingLivePeoplePanel(layer: live.selection, profile: {
                    live.pendingMember = $0.author
                    live.showingPeople = false
                }, mention: {
                    live.showingPeople = false
                    live.mention = $0.name
                }, onDirect: { room, target in
                    live.sharing.stop()
                    directTarget = target
                    live.pendingPrivateRoom = room
                    live.showingPeople = false
                })
                .onReceive(live.selection.$selection) { if $0.isEmpty { live.showingPeople = false } }
            }
            .sheet(item: $live.member, onDismiss: {
                live.privateRoom = live.pendingPrivateRoom
                live.pendingPrivateRoom = nil
            }) { author in
                if let room = live.room {
                    ChatMemberCard(room: room, author: author, onDirect: {
                        live.sharing.stop()
                        live.pendingPrivateRoom = $0
                    }, onBlocked: { live.leave() })
                }
            }
            .navigationDestination(item: $live.privateRoom) { target in
                HikingChatConversation(roomID: target.id, outing: directTarget)
            }
            .navigationDestination(isPresented: $live.showingChat) {
                if let roomID = live.roomID {
                    ConversationPage(roomID: roomID, session: live.session, map: false, pushed: true,
                                     destination: nil, routes: [], selectRoute: nil,
                                     showingOtherPage: $live.showingChat, recording: recording)
                        .toolbar(.visible, for: .navigationBar)
                }
            }
            .chatNotice($live.notice)
            .onChange(of: live.sharing.request) {
                guard let room = live.room, scene == .active, recording.phase == .recording else {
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
            .onChange(of: runtime.destinationAPI.accountID) { live.leave() }
            .onChange(of: recording.phase) { _, phase in
                if phase != .recording { live.sharing.stop() }
                if phase == .ready { live.leave() }
            }
            .onChange(of: recording.location) { _, fix in
                guard let fix, live.sharing.request != nil, let geometry = live.sharing.geometry,
                      fix.horizontalAccuracy > 0, fix.horizontalAccuracy <= 100,
                      abs(fix.timestamp.timeIntervalSinceNow) < 8 else { return }
                if ChatMapGeometry.identity(fix, geometry: geometry) == "offsite" {
                    live.sharing.stop()
                    live.notice = "已离开地点范围，位置共享已关闭。"
                }
            }
            .onChange(of: recording.mapAuthorization) { _, value in
                if value == .restricted || value == .denied { live.sharing.stop() }
            }
            .onChange(of: scene) { _, value in if value == .background { live.suspend() } }
            .onDisappear {
                if !live.showingChat && live.privateRoom == nil && !live.session.viewingImage { live.leave() }
            }
            .task(id: "\(live.room?.id ?? "")-\(live.room?.revision ?? -1)-\(scene == .background)") {
                if scene != .background, live.joined { await live.monitor() }
            }
    }
}
