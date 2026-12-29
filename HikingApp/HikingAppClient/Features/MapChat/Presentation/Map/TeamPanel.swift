import CoreLocation
import SwiftUI

enum TeamPanel: String, Identifiable {
    case join, details, invite, route, create, edit, chat, sharing, manage, nearby
    var id: String { rawValue }
}

/// One presentation for team tasks. The recording view remains the owner of
/// the camera, active chat and adopted route throughout the navigation stack.
struct TeamPanelView: View {
    let panel: TeamPanel
    let team: TrailTeamSession
    let enter: (String) async throws -> Void
    let focus: (String) -> Void
    let follow: (String) async throws -> Void
    var prefilledCode: String? = nil
    var recordingMode = true
    var live: RecordingLiveSession? = nil
    @Environment(ChatRuntime.self) private var runtime
    @State private var entering = false
    @State private var enterError: String?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hikingPlanningActions) private var planning
    @State private var path = [TeamPanel]()
    @State private var rootOverride: TeamPanel?
    private var root: TeamPanel { rootOverride ?? panel }
    private var current: TeamPanel { path.last ?? root }

    private var height: PresentationDetent {
        switch current {
        case .join: .height(432)
        case .details: live == nil ? .large : .height(400)
        case .sharing: .height(404)
        case .route: .height(532)
        case .nearby: .medium
        case .invite: .fraction(0.74)
        case .manage, .create, .edit, .chat: .large
        }
    }

    private func entered() {
        if live != nil {
            rootOverride = .details
            path.removeAll()
        } else { path = [.details] }
    }

    var body: some View {
        NavigationStack(path: $path) {
            page(root)
                .navigationDestination(for: TeamPanel.self) { next in page(next) }
        }
        .presentationDetents([height, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(uiColor: .systemBackground))
        .onChange(of: team.team?.id) { previous, current in
            guard previous != nil, current == nil else { return }
            if live != nil {
                rootOverride = .join
                path.removeAll()
            } else { dismiss() }
        }
        .teamProblem($enterError)
        .tint(Color.outingGreen)
    }

    private func page(_ destination: TeamPanel) -> some View {
        Group {
            if destination == .join {
                TeamEntranceView(session: team, enter: enter, prefilledCode: rootOverride == nil ? prefilledCode : nil,
                                 create: { path.append(.create) }, completed: entered,
                                 recordingMode: recordingMode, live: live)
            } else if destination == .nearby, let live {
                ScrollView {
                    VStack(spacing: 24) {
                        ForEach(live.nearbySelection) { item in
                            NearbyTeamCard(completed: entered, team: item, live: live)
                        }
                    }.padding()
                }.navigationTitle(L10n.ui("附近队伍"))
            } else if destination == .create {
                HikingPlanEditorView(api: runtime.destinationAPI) { item in
                    entering = true
                    Task {
                        defer { entering = false }
                        do {
                            try await enter(item.id)
                            if live != nil { rootOverride = .details }
                            path = [.invite]
                        } catch {
                            path = []
                            enterError = L10n.ui("计划已发布，可从我的计划重新进入。\n") + error.localizedDescription
                        }
                    }
                }
                .disabled(entering)
                .overlay { if entering { ProgressView() } }
            } else if let value = team.team {
                switch destination {
                case .invite: TeamInviteView(session: team, value: value)
                case .route:
                    TeamRouteView(session: team, value: value, recordingMode: recordingMode, follow: follow) {
                        guard current == .route else { return }
                        if live != nil && !path.isEmpty { path.removeLast() } else { dismiss() }
                    }.onAppear { live?.routeNotice = false }
                case .details where live != nil:
                    if let live { RecordingTeamHome(live: live, value: value) { path.append($0) } }
                case .details, .manage, .sharing:
                    TeamDetailsView(session: team, value: value, recordingMode: recordingMode,
                                    live: live, sharingOnly: destination == .sharing, push: { path.append($0) }) { id in
                        focus(id)
                        dismiss()
                    }
                case .edit:
                    HikingPlanDetailView(api: runtime.destinationAPI, planID: value.id,
                                         onStart: planning.start, onSignIn: planning.signIn)
                case .chat: HikingChatConversation(roomID: value.roomId)
                case .join, .create, .nearby: EmptyView()
                }
            } else {
                ContentUnavailableView(L10n.ui("队伍已失效"), systemImage: "person.2.slash", description: Text(L10n.ui("个人记录和跟线将继续。")))
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(L10n.ui("关闭"), systemImage: "xmark", role: .close) { dismiss() }
                    .accessibilityIdentifier("team.panel.close")
            }
        }
    }
}

struct TeamDetailsView: View {
    let session: TrailTeamSession
    let value: PlanLiveSnapshot
    let recordingMode: Bool
    var live: RecordingLiveSession? = nil
    var sharingOnly = false
    @State private var confirmVisibility = false
    let push: (TeamPanel) -> Void
    let focus: (String) -> Void
    @EnvironmentObject private var recording: HikingRecordingSession
    @State private var busy = false
    @State private var problem: String?
    @State private var confirm: Action?
    @Environment(\.openURL) private var openURL

    private struct Action: Identifiable {
        var action: String
        var title: String
        var explanation: String
        var member: String? = nil
        var id: String { action }
    }

    var body: some View {
        Group {
            if sharingOnly { sharingSettings } else { management }
        }
        .overlay { if busy { ProgressView().padding().background(.regularMaterial, in: .circle) } }
        .alert(item: $confirm) { item in
            let perform = {
                if item.action == "settings" {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } else if item.action == "takeover" { start(takeover: true) }
                else { act(item.action, id: item.member) }
            }
            let destructive = ["remove", "end", "leave"].contains(item.action)
            return Alert(title: Text(item.title + "？"), message: Text(item.explanation),
                         primaryButton: destructive ? .destructive(Text(item.title), action: perform)
                                                    : .default(Text(item.title), action: perform),
                         secondaryButton: .cancel(Text(L10n.ui("取消"))))
        }
        .teamProblem($problem)
    }

    private var management: some View {
        List {
            if !recordingMode {
                Section {
                    LabeledContent(L10n.ui("我的身份"),value: value.isLeader ? L10n.ui("队长") : L10n.ui("队员"))
                    Button(L10n.ui("队伍群聊"), systemImage: "bubble.left.and.bubble.right") { push(.chat) }
                        .accessibilityIdentifier("team.chat")
                } footer: {
                    Text(L10n.ui("在「记录」页开始或恢复记录，打开组队并进入本队详情，即可开启「队内共享」。"))
                }
            }
            Section {
                if let place = value.destinationName { LabeledContent(L10n.ui("地点"), value: place) }
                if let day = value.day { LabeledContent(L10n.ui("出发日期"), value: day) }
                if let time = value.departure { LabeledContent(L10n.ui("出发时间"), value: String(time.prefix(5))) }
                if let meeting = value.meeting, !meeting.isEmpty { LabeledContent(L10n.ui("集合点"), value: meeting) }
                LabeledContent(L10n.ui("加入方式"), value: session.team?.mapVisible == true ? L10n.ui("可从地图申请") : (value.recruiting ? L10n.ui("公开招募") : L10n.ui("仅邀请")))
                if value.isLeader {
                    Button(L10n.ui("管理计划"), systemImage: "pencil") { push(.edit) }
                        .accessibilityIdentifier("team.edit")
                }
            }
            if value.transferTo == value.myId {
                Section(L10n.ui("队长邀请你接任")) {
                    decisions(accept: L10n.ui("接受"), reject: L10n.ui("婉拒"), id: "transfer", yes: "accept_transfer", no: "decline_transfer")
                }
            }
            if value.isLeader, !value.requests.isEmpty {
                Section(L10n.ui("申请加入 · {1}", "\(value.requests.count)")) {
                    ForEach(value.requests) { request in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(request.name).font(.headline)
                            decisions(accept: L10n.ui("同意"), reject: L10n.ui("拒绝"), id: request.id, yes: "approve", no: "reject")
                        }
                    }
                }
            }
            Section {
                if value.isLeader {
                    Button(L10n.ui("邀请队友"), systemImage: "person.badge.plus") { push(.invite) }
                        .accessibilityIdentifier("team.invite")
                }
                if value.members.count == 1 {
                    Text(L10n.ui("暂无其他队员")).foregroundStyle(.secondary)
                }
                ForEach(value.members.filter { $0.id != value.myId }) { member in
                    memberRow(member)
                }
            } header: { Text(L10n.ui("队伍成员 · {1}/{2} 人（含我）", "\(value.members.count)", "\(value.maxPeople)")) }
            Section {
                Button { push(.route) } label: {
                    HStack {
                        Label(value.route?.title ?? (value.isLeader ? L10n.ui("设置队伍线路") : L10n.ui("暂无队伍线路")),
                              systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        Spacer()
                        if value.route != nil { Text(L10n.ui("{1} 人采用", "\(value.adoptedCount)")).font(.footnote).foregroundStyle(.secondary) }
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                    }
                }
                .accessibilityIdentifier("team.route")
                if value.isLeader {
                    Button(L10n.ui("延长行程时间"), systemImage: "clock.arrow.circlepath") {
                        confirm = Action(action: "extend", title: L10n.ui("延长 24 小时"), explanation: L10n.ui("预计结束时间将延后 24 小时。位置共享仍由队员自行开启。"))
                    }
                    if value.transferTo != nil {
                        Button(L10n.ui("撤回转让邀请"), systemImage: "arrow.uturn.backward") { act("cancel_transfer") }
                    }
                }
            } footer: {
                Text(L10n.ui("计划结束时间 {1}", "\(ChatDate.display(value.expiresAt))"))
            }
            Section {
                if value.isLeader {
                    Button(L10n.ui("结束行程计划"), role: .destructive) {
                        confirm = Action(action: "end", title: L10n.ui("结束行程计划"), explanation: L10n.ui("计划将标记为已完成，所有队员停止队内共享，邀请失效。每个人的记录和跟线继续。"))
                    }.accessibilityIdentifier("team.end")
                } else {
                    Button(L10n.ui("退出行程计划"), role: .destructive) {
                        confirm = Action(action: "leave", title: L10n.ui("退出行程计划"), explanation: L10n.ui("将退出计划和群聊并停止队内共享，个人记录和跟线继续。"))
                    }.accessibilityIdentifier("team.leave")
                }
            } footer: {
                if value.isLeader && value.members.count > 1 { Text(L10n.ui("如需单独离开，先从队友右侧菜单转让队长。")) }
            }.disabled(busy)
        }
        .navigationTitle(recordingMode ? L10n.ui("队伍管理") : value.title)
    }

    private var sharingSettings: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Toggle(isOn: Binding(get: { session.sharing }, set: { enabled in
                    if enabled { start(takeover: false) } else { session.stopSharing() }
                })) {
                    PlaceLabel(L10n.ui("向队友共享位置"), icon: "location", hint: L10n.ui("仅队员可见，约每分钟更新一次"))
                }
                .accessibilityIdentifier("team.sharing")
                .disabled(!session.sharing && (session.starting || busy || session.offline))
                .padding(.vertical, 15)
                if session.sharing && recording.reliableRecordingFix(at: .now) == nil {
                    Label(L10n.ui("定位较弱，等待有效位置"), systemImage: "location.slash").font(.footnote).foregroundStyle(.secondary)
                }
                if value.isLeader {
                    Divider()
                    mapVisibility.padding(.vertical, 15)
                } else if value.mapEnabled == true {
                    Text(L10n.ui("队长断网超过 30 分钟后，正在共享的队员大致位置可能用于队伍标记。"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let live {
                    Divider()
                    TeamDiscoveryToggle(live: live).padding(.vertical, 15)
                }
                if let notice = session.notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                if session.offline { Label(L10n.ui("网络中断，轨迹仍在记录"), systemImage: "wifi.slash").font(.footnote) }
                DisclosureGroup(L10n.ui("共享规则")) {
                    Text(L10n.ui("系统允许时锁屏继续共享。对外展示仅显示队长昵称和大致位置（约 278 米网格），附近的人可申请加入。断网时保留最后位置，30 分钟后可改用正在共享位置的队员。主动关闭共享会停止展示。"))
                        .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 8)
                }.font(.subheadline).padding(.vertical, 14)
            }.padding(.horizontal, 22)
        }
        .scrollBounceBehavior(.basedOnSize)
        .navigationTitle(L10n.ui("位置共享"))
        .confirmationDialog(L10n.ui("允许附近的人看到本队？"), isPresented: $confirmVisibility, titleVisibility: .visible) {
            Button(L10n.ui("允许展示")) { setVisibility(true) }
            Button(L10n.ui("取消"), role: .cancel) {}
        } message: {
            Text(L10n.ui("将显示队长昵称和大致位置（约 278 米网格），允许附近的人申请入队。断网时保留最后位置，30 分钟后可改用正在共享位置的队员。"))
        }
    }

    private var mapVisibility: some View {
        let enabled = value.mapEnabled ?? (value.mapVisible == true)
        let hint = enabled ? (value.mapVisible == true ? L10n.ui("附近的人可申请入队") : L10n.ui("位置暂未更新，恢复后重新展示"))
            : !session.sharing ? L10n.ui("需先开启队内共享") : !session.mapLocationReady ? L10n.ui("等待位置上传后即可展示") : L10n.ui("显示队长昵称和大致位置，可申请入队")
        return Toggle(isOn: Binding(get: { enabled }, set: { visible in
            if visible { confirmVisibility = true } else { setVisibility(false) }
        })) {
            PlaceLabel(L10n.ui("让附近的人看到本队"), icon: "antenna.radiowaves.left.and.right", hint: hint)
        }
        .disabled(busy || (!enabled && (!session.mapLocationReady || session.offline)))
        .accessibilityIdentifier("team.mapVisible")
    }

    private func setVisibility(_ enabled: Bool) {
        guard !busy, session.team?.id == value.id, session.team?.isLeader == true else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await session.setMapVisible(enabled) }
            catch { problem = error.localizedDescription }
        }
    }

    private func decisions(accept: String, reject: String, id: String, yes: String, no: String) -> some View {
        HStack {
            let target: String? = id == "transfer" ? nil : id
            Button(reject) { act(no, id: target) }.buttonStyle(.bordered)
            Button(accept) { act(yes, id: target) }.buttonStyle(.borderedProminent)
                .accessibilityIdentifier("team.\(yes).\(id)")
        }.buttonBorderShape(.capsule).disabled(busy)
    }

    private func memberRow(_ member: TrailTeamMember) -> some View {
        let point = recordingMode ? session.positions.first(where: { $0.author.id == member.id }) : nil
        return HStack {
            Button {
                if point != nil { focus(member.id) }
            } label: {
                HStack {
                    ChatPortrait(name: member.name, url: member.avatarUrl, live: true, look: member.avatarLook)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(member.name).font(.body.weight(.medium))
                        if member.role == "leader" { Text(L10n.ui("队长")).font(.caption).foregroundStyle(.secondary) }
                        if member.id == value.transferTo { Text(L10n.ui("等待接任")).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if recordingMode {
                        TimelineView(.periodic(from: .now, by: 10)) { context in
                            Text(pointLabel(member.id, point, now: context.date))
                                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                        }
                        if point != nil { Image(systemName: "location").font(.footnote) }
                    }
                }.foregroundStyle(.primary).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(point == nil)
            if value.isLeader {
                Menu {
                    Button(L10n.ui("转让队长"), systemImage: "person.badge.key") {
                        confirm = Action(action: "transfer", title: L10n.ui("转让队长"), explanation: L10n.ui("邀请{1}接任。对方接受前，你仍是队长。", "\(member.name)"), member: member.id)
                    }
                    Button(L10n.ui("移出队伍"), systemImage: "person.badge.minus", role: .destructive) {
                        confirm = Action(action: "remove", title: L10n.ui("移出队伍"), explanation: L10n.ui("{1}将失去本队的位置和聊天权限。", "\(member.name)"), member: member.id)
                    }
                } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                    .accessibilityLabel(L10n.ui("管理{1}", "\(member.name)")).disabled(busy)
            }
        }
    }

    private func pointLabel(_ id: String, _ point: ChatTeamPoint?, now: Date) -> String {
        guard let point, let sample = ChatDate.parse(point.sampledAt) else {
            return session.expiredMemberIDs.contains(id) ? L10n.ui("位置已过期") : L10n.ui("未共享")
        }
        let age = now.timeIntervalSince(sample)
        if age >= 120 { return L10n.ui("位置已过期") }
        if age > 30 { return age < 60 ? L10n.ui("{1} 秒前", "\(Int(age))") : L10n.ui("1 分钟前") }
        guard let here = recording.reliableRecordingFix(at: now) else { return L10n.ui("刚刚更新") }
        let meters = here.distance(from: CLLocation(latitude: point.point.lat, longitude: point.point.lon))
        return L10n.ui("直线约 ") + RecordingRouteDistance.text(meters)
    }

    private func act(_ action: String, id: String? = nil) {
        guard !busy, session.team?.id == value.id else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await session.act(action, targetId: id) }
            catch { problem = error.localizedDescription }
        }
    }

    private func start(takeover: Bool) {
        guard recording.phase == .recording else {
            problem = L10n.ui("恢复记录后可开启位置共享。")
            return
        }
        switch recording.mapAuthorization {
        case .authorizedAlways, .authorizedWhenInUse: break
        case .notDetermined:
            recording.requestMapLocation()
            return
        case .denied:
            confirm = Action(action: "settings", title: L10n.ui("打开设置"), explanation: L10n.ui("开启定位权限后再共享位置。当前仍可查看队友和聊天。"))
            return
        default:
            problem = L10n.ui("定位权限受限，仍可查看队友和聊天。")
            return
        }
        Task {
            do { try await session.startSharing(takeover: takeover) }
            catch DestinationAPIError.http(409, "SESSION_CONFLICT") {
                confirm = Action(action: "takeover", title: L10n.ui("在此设备共享"), explanation: L10n.ui("接管后，另一台设备将停止队内共享。"))
            } catch { problem = error.localizedDescription }
        }
    }
}

extension View {
    func teamProblem(_ problem: Binding<String?>) -> some View {
        alert(L10n.ui("操作未完成"), isPresented: Binding(get: { problem.wrappedValue != nil },
                                            set: { if !$0 { problem.wrappedValue = nil } })) {
            Button(L10n.ui("知道了"), role: .cancel) { problem.wrappedValue = nil }
        } message: { Text(problem.wrappedValue ?? "") }
    }
}
