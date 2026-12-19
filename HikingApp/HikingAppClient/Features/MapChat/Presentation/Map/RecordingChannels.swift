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
            if session.recordingRouteOffCourse(at: Date()) {
                RecordingRouteGuidance(session: session, onOverview: overview)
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
            .task(id: scene == .active && recording.phase == .recording ? runtime.destinationAPI.accountID : nil) {
                guard scene == .active, recording.phase == .recording else { return }
                await live.autoEnter(recording: recording, runtime: runtime)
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

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            Button(action: personal) {
                HStack(spacing: 7) {
                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").foregroundStyle(Color.outingGreen)
                    Text(session.mapReferenceID == nil ? "选线路" : session.recordingRouteName)
                        .lineLimit(1).truncationMode(.tail)
                    if let progress = session.recordingRouteProgress(at: .now), session.mapReferenceID != nil {
                        Text((progress.segmented ? "本段 " : "剩余 ") + RecordingRouteDistance.text(progress.remaining))
                            .font(.footnote).foregroundStyle(.secondary).fixedSize()
                    }
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(maxWidth: 200, minHeight: 44)
                .fixedSize(horizontal: true, vertical: false)
                .glassEffect(.regular.interactive(), in: Capsule())
            }
            .accessibilityIdentifier("recording.routes")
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
}

struct RecordingChannelMenus: View {
    @Bindable var live: RecordingLiveSession
    @Environment(ChatRuntime.self) private var runtime

    @EnvironmentObject private var recording: HikingRecordingSession

    private func changeSharing(_ enabled: Bool) {
        guard enabled else { live.team.stopSharing(); return }
        guard live.team.team != nil, !live.explicitlyOff, recording.phase == .recording else { return }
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

    private var chatActions: some View {
        Section {
            if live.joined {
                Toggle("显示弹幕", systemImage: "text.bubble", isOn: $live.commentsEnabled)
                    .menuActionDismissBehavior(.disabled)
            }
            Button("关闭全部互动", systemImage: "power", role: .destructive) {
                live.disableInteraction()
            }
            .accessibilityIdentifier("recording.channel.off")
        }
    }

    private var nearbyTeamsEnabled: Binding<Bool> {
        Binding {
            runtime.destinationAPI.accountID != nil && live.discoverTeams
        } set: { enabled in
            live.showNearby = enabled
            if enabled { live.explicitlyOff = false }
        }
    }

    private var teamUpdates: Bool {
        !live.explicitlyOff && (live.team.team?.requests.isEmpty == false || live.hasUpdate)
    }

    var body: some View {
        HStack(spacing: 6) {
            placeMenu
            teamMenu
        }
        .disabled(live.entering)
    }

    private var teamMenu: some View {
        Menu {
            Section("队伍") {
                if let team = live.team.team {
                    Button(live.teamOnMap ? "队伍详情 · " + team.title : "进入 · " + team.title,
                           systemImage: "person.2.fill") {
                        live.select(.team, runtime: runtime)
                    }
                    .accessibilityIdentifier("recording.channel.team")
                    Button {
                        live.routeNotice = false
                        live.present(.team(.route))
                    } label: {
                        Label(team.isLeader ? "设置队伍线路" : "队伍线路",
                              systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        if let route = team.route {
                            Text((live.hasUpdate ? "有更新 · " : "") + route.title)
                        } else if !team.isLeader {
                            Text("队长暂未设置")
                        }
                    }
                    .disabled(!team.isLeader && team.route == nil)
                    .accessibilityIdentifier("recording.channel.teamRoute")
                    Button("切换队伍", systemImage: "arrow.left.arrow.right") {
                        live.select(.join, runtime: runtime)
                    }
                } else {
                    Button("加入或创建队伍", systemImage: "person.2.badge.plus") {
                        live.select(.join, runtime: runtime)
                    }
                    .accessibilityIdentifier("recording.channel.team")
                }
            }
            Section {
                if live.team.team != nil && !live.explicitlyOff {
                    Toggle("向队友共享我的位置", systemImage: "location.fill",
                           isOn: Binding(get: { live.team.sharing }, set: changeSharing))
                        .disabled(!live.team.sharing && (live.team.starting || live.team.offline))
                }
                Toggle("显示附近队伍", systemImage: "person.2.wave.2", isOn: nearbyTeamsEnabled)
                    .menuActionDismissBehavior(.disabled)
                    .disabled(runtime.destinationAPI.accountID == nil)
                    .accessibilityIdentifier("recording.channel.nearbyTeams")
                if nearbyTeamsEnabled.wrappedValue {
                    Button(live.team.nearbyStatus, systemImage: "list.bullet") {
                        guard !live.team.nearby.isEmpty else { return }
                        live.nearbySelection = .init(teams: live.team.nearby)
                    }
                    .disabled(live.team.nearby.isEmpty)
                }
            }
            if live.activeTeam || (!live.joined && (live.team.sharing || nearbyTeamsEnabled.wrappedValue)) {
                chatActions
            }
        } label: {
            icon(live.teamOnMap ? "person.2.fill" : "person.2", room: live.team.team?.roomId,
                 sharing: live.team.sharing, updates: teamUpdates)
        }
        .accessibilityLabel("队伍")
        .accessibilityValue(live.team.team?.title ?? "未选择队伍")
        .accessibilityIdentifier("recording.channel.teamMenu")
    }

    private var placeMenu: some View {
        Menu {
            Section("地点") {
                if let place = live.lastPlace {
                    Button(live.room?.id == place.id ? "现场详情 · " + place.title : "进入 · " + place.title,
                           systemImage: "mappin.circle.fill") {
                        live.select(.place, runtime: runtime)
                    }
                }
                Button(live.lastPlace == nil ? "附近地点" : "切换地点", systemImage: "map") {
                    live.select(.changePlace, runtime: runtime)
                }
                .accessibilityIdentifier("recording.live.nearby")
            }
            if live.joined && !live.activeTeam {
                chatActions
            }
        } label: {
            icon(live.room?.type == "destination" ? "mappin.circle.fill" : "mappin.circle",
                 room: live.lastPlace?.id, sharing: live.sharing.request != nil)
        }
        .accessibilityLabel("地点")
        .accessibilityValue(live.lastPlace?.title ?? "附近地点")
        .accessibilityIdentifier("recording.channel.placeMenu")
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
