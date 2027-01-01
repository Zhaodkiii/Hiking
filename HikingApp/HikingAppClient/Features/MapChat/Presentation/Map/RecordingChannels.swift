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
            if session.mapReferenceID != nil {
                RecordingRouteGuidance(session: session, onOverview: overview)
            }
            if live.joined && (live.activeTeam ? live.team.offline : live.connectionDelayed) {
                Label(L10n.ui("位置更新延迟，记录继续"), systemImage: "wifi.exclamationmark")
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
    @State private var attemptedAutoShareTeam: String?
    private var shareTeamID: String? { live.shareTeamID(recording) }

    func body(content: Content) -> some View {
        content
            .task(id: recording.usingTestTrack ? nil : runtime.destinationAPI.accountID) {
                guard !recording.usingTestTrack else { return }
                live.team.bind(runtime)
                live.team.updateLocation(recording.location)
                live.team.startMonitoring()
            }
            .task(id: !recording.usingTestTrack && scene == .active && recording.canResume
                ? runtime.destinationAPI.accountID.map { "\($0)-\(recording.liveRecordID ?? "")-\(recording.phase)" } : nil) {
                guard !recording.usingTestTrack, scene == .active, recording.canResume else { return }
                await live.autoEnter(recording: recording, runtime: runtime)
            }
            .task(id: shareTeamID) {
                guard let id = shareTeamID, attemptedAutoShareTeam != id else { return }
                attemptedAutoShareTeam = id
                await live.startTeamSharing(id, recording: recording, runtime: runtime)
            }
            .onChange(of: live.team.team?.id) { old, new in
                if old != new {
                    attemptedAutoShareTeam = nil
                    live.takeoverTeam = nil
                }
                if old != nil && new == nil {
                    live.removeTeamChannel()
                }
            }
            .onChange(of: live.joined) { _, joined in
                if !joined {
                    attemptedAutoShareTeam = nil
                    live.takeoverTeam = nil
                }
            }
            .onChange(of: shareTeamID) { _, id in
                if live.takeoverTeam != id { live.takeoverTeam = nil }
            }
            .onChange(of: live.team.sharing) { _, sharing in
                if sharing { live.takeoverTeam = nil }
            }
            .onChange(of: live.team.team?.routeVersionId) { old, new in
                let reference = new.map { live.team.team?.teamOnly == true ? "team-" + $0 : $0 }
                live.routeNotice = new != nil && reference != recording.mapReferenceID && old != new &&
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
                } else if value == .background {
                    live.team.updateLocation(recording.location)
                }
            }
            .modifier(RecordingPeopleHost(live: live))
            .confirmationDialog(L10n.ui("取消发图并切换？"), isPresented: Binding(
                get: { live.pendingChannel != nil },
                set: { if !$0 { live.pendingChannel = nil } }
            ), titleVisibility: .visible, presenting: live.pendingChannel) { channel in
                Button(L10n.ui("取消发图并切换"), role: .destructive) {
                    live.discardPhoto()
                    live.select(channel, runtime: runtime)
                }
                Button(L10n.ui("留在这里"), role: .cancel) { live.previewInvite = nil }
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
                Text(session.mapReferenceID == nil ? L10n.ui("导航") : L10n.ui("跟线中"))
                    .lineLimit(1).minimumScaleFactor(0.8)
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
        .accessibilityHint(session.mapReferenceID == nil ? L10n.ui("选择参考线路") : L10n.ui("管理当前导航"))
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
            .accessibilityLabel(L10n.ui("发到") + room.title)
            .contextMenu {
                Button(L10n.ui("完整群聊"), systemImage: "bubble.left.and.bubble.right") { live.openMapChat() }
                Toggle(L10n.ui("显示弹幕"), isOn: $live.commentsEnabled)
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
            .accessibilityLabel(L10n.ui("地点"))
            .accessibilityValue(live.inPlace ? live.title : L10n.ui("附近地点"))
            .accessibilityIdentifier("recording.channel.placeMenu")
            Button { live.select(.team, runtime: runtime) } label: {
                icon(live.teamOnMap ? "person.2.fill" : "person.2", room: live.team.team?.roomId,
                     sharing: live.team.sharing, pending: !live.team.mapLocationReady || live.team.offline, updates: !live.explicitlyOff &&
                        (live.team.team?.requests.isEmpty == false || live.hasUpdate))
            }
            .accessibilityLabel(L10n.ui("队伍"))
            .accessibilityValue((live.team.team?.title ?? L10n.ui("未选择队伍")) + " · " + live.team.positionStatus)
            .accessibilityIdentifier("recording.channel.teamMenu")
        }
        .buttonStyle(.plain)
        .disabled(live.entering)
    }

    private func icon(_ symbol: String, room: String?, sharing: Bool, pending: Bool = false, updates: Bool = false) -> some View {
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
                    Image(systemName: pending ? "clock.fill" : "location.fill").font(.caption2).foregroundStyle(.white)
                        .padding(3).background(pending ? Color.orange : Color.outingGreen, in: Circle())
                        .accessibilityLabel(L10n.ui("位置共享已开"))
                }
            }
    }
}

// Present from the native drawer only, after any nested sheet has actually dismissed.
struct RecordingTakeoverAlert: ViewModifier {
    @Bindable var live: RecordingLiveSession
    @ObservedObject var recording: HikingRecordingSession
    @Environment(ChatRuntime.self) private var runtime
    let available: Bool

    func body(content: Content) -> some View {
        let ready = available && !live.presenting && !live.chatTransitionActive
        let pending = ready ? live.takeoverTeam : nil
        let sync = ready && pending == nil && live.team.sharing && recording.broadcast.isTeam
            ? recording.recordingCrew : nil
        let plan = sync?.grant == nil && sync?.declined == false ? live.team.team?.id : nil
        content.alert(L10n.ui("在此设备共享"), isPresented: Binding(
            get: { pending != nil },
            set: { if !$0 && pending == live.takeoverTeam { live.takeoverTeam = nil } }
        ), presenting: pending) { id in
            Button(L10n.ui("取消"), role: .cancel) {}
            Button(L10n.ui("在此设备共享")) {
                Task { await live.startTeamSharing(id, recording: recording, runtime: runtime, takeover: true) }
            }
        } message: { _ in
            Text(L10n.ui("接管后，另一台设备将停止队内共享。"))
        }
        .alert(L10n.ui("结束后一起回放？"), isPresented: Binding(
            get: { plan != nil }, set: { _ in }
        ), presenting: plan) { id in
            Button(L10n.ui("允许本次同行回放")) {
                guard live.team.team?.id == id, recording.recordingCrew === sync,
                      live.team.sharing, recording.broadcast.isTeam else { return }
                sync?.enable(plan: id, look: TrailLook.local(runtime.destinationAPI))
            }.accessibilityIdentifier("crew.accept")
            Button(L10n.ui("仅实时共享"), role: .cancel) { sync?.decline() }
        } message: { _ in
            Text(L10n.ui("开启后，参与回放的队员可在 7 天内查看此后的轨迹、标记和装扮。照片另选，可随时撤回。"))
        }
    }
}
