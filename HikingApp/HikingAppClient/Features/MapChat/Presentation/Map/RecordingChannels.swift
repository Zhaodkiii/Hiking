import SwiftUI
import CoreLocation

struct RecordingChannelNotice: View {
    @Bindable var live: RecordingLiveSession
    @ObservedObject var session: HikingRecordingSession
    let overview: () -> Void

    var body: some View {
        VStack(spacing: 4) {
            if let label = live.locationLabel {
                Button {
                    live.team.stopSharing()
                } label: {
                    Label(label, systemImage: "shield.fill")
                        .font(.caption.bold()).padding(.horizontal, 12).frame(minHeight: 44)
                        .background(.regularMaterial, in: Capsule())
                }.foregroundStyle(Color.outingGreen)
            }
            if session.mapReferenceID != nil && (session.deviationStatus != .onRoute || session.reliableRecordingFix(at: .now) == nil) {
                RecordingRouteGuidance(session: session, onOverview: overview)
            }
            if live.joined && (live.activeTeam ? live.team.offline : live.connectionDelayed) {
                Label("位置更新延迟，记录继续", systemImage: "wifi.exclamationmark")
                    .font(.footnote).padding(8).background(.regularMaterial, in: Capsule())
            }
        }
    }
}

struct RecordingTeamHost: ViewModifier {
    @Bindable var live: RecordingLiveSession
    @Environment(ChatRuntime.self) private var runtime
    @EnvironmentObject private var recording: HikingRecordingSession
    @Environment(\.scenePhase) private var scene

    func body(content: Content) -> some View {
        content
            .task(id: runtime.destinationAPI.accountID) {
                live.team.bind(runtime)
                live.team.updateLocation(recording.location)
                live.team.startMonitoring()
            }
            .task(id: scene == .active && recording.phase == .recording ? runtime.destinationAPI.accountID : nil) {
                guard scene == .active, recording.phase == .recording else { return }
                await live.autoEnter(recording: recording, runtime: runtime)
            }
            .onChange(of: live.team.team?.id) { old, new in
                if old != nil && new == nil {
                    live.removeTeamChannel()
                }
            }
            .onChange(of: live.team.team?.routeVersionId) { old, new in
                live.routeNotice = new != nil && new != recording.mapReferenceID && old != new &&
                    live.team.team?.isLeader == false && !live.explicitlyOff
            }
            .onChange(of: live.team.notice) { _, notice in
                guard let notice, !live.teamSheetPresented, !live.explicitlyOff else { return }
                live.notice = notice
                live.team.notice = nil
            }
            .onChange(of: scene) { _, value in
                if value == .background && (recording.phase != .recording ||
                    ![.authorizedAlways, .authorizedWhenInUse].contains(recording.mapAuthorization) ||
                    !(Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []).contains("location")) {
                    live.team.stopSharing()
                }
            }
            .modifier(NearbyTeamHost(live: live))
            .confirmationDialog("取消发图并切换？", isPresented: Binding(
                get: { live.pendingChannel != nil },
                set: { if !$0 { live.pendingChannel = nil } }
            ), titleVisibility: .visible, presenting: live.pendingChannel) { channel in
                Button("取消发图并切换", role: .destructive) {
                    live.discardPhoto()
                    live.select(channel, runtime: runtime)
                }
                Button("留在这里", role: .cancel) { live.previewInvite = nil }
            }
    }
}

struct RecordingMapTools {
    let session: HikingRecordingSession
    let live: RecordingLiveSession
}

struct RecordingNavigationButton: View {
    @ObservedObject var session: HikingRecordingSession
    let open: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: open) {
            HStack(spacing: 7) {
                Image(systemName: "location.fill").foregroundStyle(scheme == .dark ? Color.green : .outingGreen)
                if session.mapReferenceID != nil {
                    Text(session.recordingRouteName).lineLimit(1)
                    if let progress = session.recordingRouteProgress(at: .now) {
                        Text((progress.segmented ? "本段 " : "剩余 ") + RecordingRouteDistance.text(progress.remaining))
                            .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            .layoutPriority(1)
                    }
                } else {
                    Text("导航")
                }
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(.thinMaterial, in: Capsule())
            .glassEffect(.regular.interactive(), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("recording.routes")
        .accessibilityHint(session.mapReferenceID == nil ? "选择参考线路" : "管理当前导航")
    }
}

struct RecordingChatButton: View {
    @Bindable var live: RecordingLiveSession
    @Environment(ChatRuntime.self) private var runtime

    var body: some View {
        if let room = live.room {
            Button {
                live.startMapInput(in: room.id)
            } label: {
                Image(systemName: "bubble.left").font(.title3.weight(.medium))
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .overlay(alignment: .topTrailing) {
                        if runtime.liveUnread(in: room.id) > 0 {
                            Circle().fill(.red).frame(width: 9, height: 9).padding(6)
                        }
                    }
            }
            .buttonStyle(.plain)
            .background { RecordingChatZoomSource.Anchor(source: live.chatZoomSource, slot: \.button) }
            .accessibilityIdentifier("recording.chat")
            .accessibilityLabel("发到" + room.title)
            .contextMenu {
                Button("完整群聊", systemImage: "bubble.left.and.bubble.right") { live.openMapChat() }
                Toggle("显示弹幕", isOn: $live.commentsEnabled)
            }
        }
    }
}

struct RecordingChannelButtons: View {
    let live: RecordingLiveSession
    @Environment(ChatRuntime.self) private var runtime

    var body: some View {
        HStack(spacing: 6) {
            Button(action: live.openPlaceSheet) {
                icon(live.inPlace ? "mappin.circle.fill" : "mappin.circle",
                     room: live.lastPlace?.id, sharing: live.sharing.request != nil)
            }
            .accessibilityLabel("地点")
            .accessibilityValue(live.inPlace ? live.title : "附近地点")
            .accessibilityIdentifier("recording.channel.placeMenu")
            Button { live.select(.team, runtime: runtime) } label: {
                icon(live.teamOnMap ? "person.2.fill" : "person.2", room: live.team.team?.roomId,
                     sharing: live.team.sharing, updates: !live.explicitlyOff &&
                        (live.team.team?.requests.isEmpty == false || live.hasUpdate))
            }
            .accessibilityLabel("队伍")
            .accessibilityValue(live.team.team?.title ?? "未选择队伍")
            .accessibilityIdentifier("recording.channel.teamMenu")
        }
        .buttonStyle(.plain)
        .disabled(live.entering)
    }

    private func icon(_ symbol: String, room: String?, sharing: Bool, updates: Bool = false) -> some View {
        let unread = room != live.roomID && runtime.threads.contains { $0.id == room && $0.unread > 0 }
        return Image(systemName: symbol)
            .font(.title3.weight(.medium))
            .foregroundStyle(Color.outingGreen)
            .frame(width: 44, height: 44)
            .glassEffect(.regular.interactive(), in: .circle)
            .overlay(alignment: .topTrailing) {
                if updates || unread { Circle().fill(.orange).frame(width: 8, height: 8).padding(3) }
            }
            .overlay(alignment: .bottomTrailing) {
                if sharing {
                    Image(systemName: "location.fill").font(.caption2).foregroundStyle(.white)
                        .padding(3).background(Color.outingGreen, in: Circle())
                        .accessibilityLabel("位置共享已开")
                }
            }
    }
}
