import SwiftUI
import CoreLocation

struct RecordingInteractionActions: View {
    @Bindable var live: RecordingLiveSession
    @Environment(ChatRuntime.self) private var runtime

    @EnvironmentObject private var recording: HikingRecordingSession

    private func changeSharing(_ enabled: Bool) {
        guard enabled else { live.team.stopSharing(); return }
        guard live.activeTeam, recording.phase == .recording else { return }
        switch recording.mapAuthorization {
        case .authorizedAlways, .authorizedWhenInUse:
            Task {
                do { try await live.team.startSharing() }
                catch DestinationAPIError.http(409, "SESSION_CONFLICT") { live.present(.team(.details)) }
                catch is CancellationError {}
                catch { live.notice = error.localizedDescription }
            }
        case .notDetermined: recording.requestMapLocation()
        default: live.notice = "请在系统设置中允许定位后再开启队内共享。"
        }
    }

    var body: some View {
        if runtime.destinationAPI.accountID != nil && live.discoverTeams {
            Button(live.team.nearbyStatus, systemImage: "person.2") {
                if !live.team.nearby.isEmpty { live.nearbySelection = .init(teams: live.team.nearby) }
            }.disabled(live.team.nearby.isEmpty)
        }
        if live.joined || live.team.sharing || live.entering {
            Button("全部关闭", systemImage: "power") { live.disableInteraction() }
                .accessibilityIdentifier("recording.channel.off")
        }
        if live.joined {
            if live.activeTeam {
                Toggle("向队友共享我的位置", systemImage: "location.fill",
                       isOn: Binding(get: { live.team.sharing }, set: changeSharing))
                    .disabled(!live.team.sharing && (live.team.starting || live.team.offline))
                Button("切换队伍", systemImage: "arrow.left.arrow.right") { live.select(.join, runtime: runtime) }
            } else {
                Button("换地点", systemImage: "arrow.left.arrow.right") { live.select(.changePlace, runtime: runtime) }
            }
            Toggle("显示弹幕", systemImage: "text.bubble", isOn: $live.commentsEnabled)
        }
    }
}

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
            if session.recordingRouteOffCourse(at: Date()) {
                RecordingRouteGuidance(session: session, onOverview: overview)
            } else if live.activeTeam && live.hasUpdate {
                Button {
                    live.present(.team(.route))
                } label: {
                    Label("队长更新了线路 · 查看", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.subheadline.bold()).frame(minHeight: 44).padding(.horizontal, 14)
                        .background(.regularMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
            } else if live.joined && (live.activeTeam ? live.team.offline : live.connectionDelayed) {
                Label("位置更新延迟，记录继续", systemImage: "wifi.exclamationmark")
                    .font(.footnote).padding(8).background(.regularMaterial, in: Capsule())
            }
        }
    }
}

struct RecordingTeamHost: ViewModifier {
    @Bindable var live: RecordingLiveSession
    @Environment(ChatRuntime.self) private var runtime
    @State private var afterPlace: PlaceAction?
    private enum PlaceAction { case people, change, exit }

    private func finishPlaceSheet() {
        defer { afterPlace = nil }
        guard !live.teamChannel, live.joined else { return }
        switch afterPlace {
        case .people: live.showPeople(live.people)
        case .change: live.select(.changePlace, runtime: runtime)
        case .exit:
            if live.hasUnsentPhoto || live.sharing.request != nil { live.confirmingExit = true }
            else { live.leave() }
        case nil: break
        }
    }

    @EnvironmentObject private var recording: HikingRecordingSession
    @Environment(\.scenePhase) private var scene

    func body(content: Content) -> some View {
        content
            .task(id: runtime.destinationAPI.accountID) {
                live.team.bind(runtime)
                live.team.updateLocation(recording.location)
                await live.team.run()
            }
            .onChange(of: recording.location) { _, fix in live.team.updateLocation(fix) }
            .onChange(of: live.team.team?.id) { old, new in
                if old != nil && new == nil {
                    live.removeTeamChannel()
                    live.dismissTeamSheet()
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
            .sheet(isPresented: $live.placeDetails, onDismiss: finishPlaceSheet) { placeSheet }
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

    private var placeSheet: some View {
        NavigationStack {
            List {
                Section {
                    RecordingLiveShareToggle(live: live)
                }
                Section {
                    Button("现场人员 · \(live.people.count)", systemImage: "person.2") {
                        afterPlace = .people
                        live.placeDetails = false
                    }.disabled(live.people.isEmpty)
                    Button("换地点", systemImage: "arrow.left.arrow.right") {
                        afterPlace = .change
                        live.placeDetails = false
                    }
                    Button("退出现场", role: .destructive) {
                        afterPlace = .exit
                        live.placeDetails = false
                    }
                }
            }
            .navigationTitle(live.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { live.placeDetails = false }
                }
            }
        }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
}

struct RecordingMapTools: View {
    @ObservedObject var session: HikingRecordingSession
    @Bindable var live: RecordingLiveSession
    let personal: () -> Void
    let openLive: (@escaping () -> Void) -> Void
    @Environment(ChatRuntime.self) private var runtime

    private var teamRoute: Bool {
        guard live.teamOnMap, let info = live.team.team else { return false }
        return info.isLeader || info.route != nil
    }

    private var title: String {
        if session.mapReferenceID != nil { return session.recordingRouteName }
        if teamRoute { return live.team.team?.isLeader == true ? "设置队伍线路" : "查看队伍线路" }
        return "选线路"
    }

    private var nearbyTeamsEnabled: Binding<Bool> {
        Binding {
            runtime.destinationAPI.accountID != nil && live.discoverTeams
        } set: { enabled in
            live.showNearby = enabled
            if enabled { live.explicitlyOff = false }
        }
    }

    private func channelLabel(_ title: String, icon: String, room: String?) -> some View {
        let unread = runtime.threads.first { $0.id == room }?.unread ?? 0
        return HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(Color.outingGreen).frame(width: 22)
            Text(title).lineLimit(1)
            if unread > 0 && room != live.roomID {
                Text(unread > 99 ? "99+" : String(unread))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("未读消息")
                    .accessibilityValue(String(unread))
            }
        }
    }

    private func channelCapsule<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.capsule)
            .glassEffect(.regular.interactive(), in: Capsule())
    }

    private var interactionControls: some View {
        VStack(spacing: 6) {
            Button {
                live.select(live.teamOnMap ? .team : .join, runtime: runtime)
            } label: {
                channelCapsule {
                    HStack(spacing: 6) {
                        channelLabel("我的队伍", icon: live.activeTeam ? "person.2.fill" : "person.2",
                                     room: live.team.team?.roomId)
                        if !live.explicitlyOff && (live.team.team?.requests.isEmpty == false || live.hasUpdate) {
                            Circle().fill(.orange).frame(width: 7, height: 7)
                                .accessibilityLabel("队伍有更新")
                        }
                        if live.team.sharing {
                            Image(systemName: "location.fill")
                                .font(.caption)
                                .foregroundStyle(Color.outingGreen)
                                .accessibilityLabel("队内位置共享已开")
                        }
                    }
                }
            }
            .disabled(live.entering)
            .accessibilityIdentifier("recording.channel.team")

            Button {
                live.select(.place, runtime: runtime)
            } label: {
                channelCapsule {
                    HStack(spacing: 6) {
                        channelLabel(live.lastPlace?.title ?? "附近地点",
                                     icon: live.sharing.request == nil ? "mappin" : "location.fill",
                                     room: live.lastPlace?.id)
                        if live.entering { ProgressView().controlSize(.small) }
                    }
                }
            }
            .disabled(live.entering)
            .accessibilityIdentifier("recording.live.nearby")

            channelCapsule {
                Toggle(isOn: nearbyTeamsEnabled) {
                    channelLabel("附近队伍", icon: "person.2.wave.2", room: nil)
                }
                .controlSize(.small)
                .tint(.outingGreen)
                .disabled(runtime.destinationAPI.accountID == nil)
                .accessibilityIdentifier("recording.channel.nearbyTeams")
            }
        }
        .frame(width: 176)
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            interactionControls
            Button {
                if teamRoute { openTeamRoute() }
                else { personal() }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").foregroundStyle(Color.outingGreen)
                    Text(title).lineLimit(1).truncationMode(.tail)
                    if let progress = session.recordingRouteProgress(at: .now), session.mapReferenceID != nil {
                        Text((progress.segmented ? "本段 " : "剩余 ") + RecordingRouteDistance.text(progress.remaining))
                            .font(.footnote).foregroundStyle(.secondary).fixedSize()
                    }
                    if live.hasUpdate && live.joined { Circle().fill(.orange).frame(width: 7, height: 7) }
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(maxWidth: 200, minHeight: 44)
                .fixedSize(horizontal: true, vertical: false)
                .glassEffect(.regular.interactive(), in: Capsule())
            }
            .accessibilityIdentifier("recording.routes")
            .contextMenu {
                Button("个人跟线", systemImage: "map", action: personal)
                if teamRoute { Button("队伍线路", systemImage: "person.2", action: openTeamRoute) }
            }
            if let room = live.room {
                Button {
                    openLive {
                        guard let currentRoom = live.room, currentRoom.id == room.id else { return }
                        if currentRoom.chatAllowsSend { live.inputOpen = true }
                        else { live.showingChat = true }
                    }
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
                .accessibilityIdentifier("recording.chat")
                .accessibilityLabel("发到" + room.title)
                .contextMenu {
                    Button("完整群聊", systemImage: "bubble.left.and.bubble.right") { openLive { live.showingChat = true } }
                    Toggle("显示弹幕", isOn: $live.commentsEnabled)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func openTeamRoute() {
        live.routeNotice = false
        live.present(.team(.route))
    }
}
