import SwiftUI

struct TeamDiscoveryToggle: View {
    let live: RecordingLiveSession

    var body: some View {
        Toggle(isOn: Binding(get: { live.discoverTeams }, set: { enabled in
            live.showNearby = enabled
            if enabled { live.explicitlyOff = false }
        })) {
            PlaceLabel(L10n.ui("在地图上看附近队伍"), icon: "map", hint: L10n.ui("只影响你的地图，不会公开本队"))
        }
        .accessibilityIdentifier("recording.channel.nearbyTeams")
    }
}

extension PlanLiveSnapshot {
    var departureLabel: String {
        let date = day.map { raw in OutingClock.wire.date(from: raw).map { OutingClock.display("MMMd").string(from: $0) } ?? raw }
        return [date, departure.map { String($0.prefix(5)) }].compactMap { $0 }.joined(separator: " · ")
    }
}

struct RecordingTeamHome: View {
    @Bindable var live: RecordingLiveSession
    let value: PlanLiveSnapshot
    let push: (TeamPanel) -> Void
    @State private var closing = false
    @Environment(\.dismiss) private var dismiss

    private var visibility: String {
        if !live.team.sharing { return L10n.ui("已关闭") }
        if value.mapVisible == true { return L10n.ui("附近可见") }
        return value.mapEnabled == true ? L10n.ui("等待定位") : L10n.ui("仅队内")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 3) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(value.title).font(.title3.bold()).lineLimit(2).accessibilityAddTraits(.isHeader)
                    Text([value.departureLabel, value.isLeader ? L10n.ui("我是队长") : L10n.ui("我是队员")]
                        .filter { !$0.isEmpty }.joined(separator: "　·　"))
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(.top, 4)
                Spacer(minLength: 0)
                Menu {
                    Button(L10n.ui("队伍管理"), systemImage: "person.2") { push(.manage) }
                    Button(L10n.ui("队伍群聊"), systemImage: "bubble.left.and.bubble.right") { push(.chat) }
                    if value.isLeader { Button(L10n.ui("管理计划"), systemImage: "pencil") { push(.edit) } }
                    Button(L10n.ui("关闭全部互动"), systemImage: "power", role: .destructive) { closing = true }
                        .accessibilityIdentifier("recording.channel.off")
                } label: { TeamPanelIcon(symbol: "ellipsis") }
                .accessibilityLabel(L10n.ui("更多队伍操作"))
                Button { dismiss() } label: { TeamPanelIcon(symbol: "xmark") }
                    .accessibilityLabel(L10n.ui("关闭")).accessibilityIdentifier("team.panel.close")
            }.padding(.horizontal, 20).padding(.top, 26)
            ScrollView {
                VStack(spacing: 0) {
                    members.padding(.vertical, 12)
                    if !value.requests.isEmpty || value.transferTo == value.myId {
                        Button(value.transferTo == value.myId ? L10n.ui("查看队长转让邀请") : L10n.ui("处理 {1} 条入队申请", "\(value.requests.count)")) {
                            push(.manage)
                        }.frame(minHeight: 44)
                    }
                    Divider()
                    link(L10n.ui("队伍线路"), "point.topleft.down.to.point.bottomright.curvepath",
                         (live.hasUpdate ? L10n.ui("有更新 · ") : "") + (value.route?.title ?? (value.isLeader ? L10n.ui("选择线路") : L10n.ui("暂未推荐"))), .route)
                        .accessibilityIdentifier("recording.channel.teamRoute")
                    Divider()
                    link(L10n.ui("位置共享"), "location", visibility, .sharing)
                    Divider()
                    if live.teamOnMap {
                        Toggle(isOn: $live.commentsEnabled) { PlaceLabel(L10n.ui("显示弹幕"), icon: "text.bubble") }
                            .frame(minHeight: 58)
                    } else {
                        Button(L10n.ui("进入队伍聊天"), systemImage: "bubble.left") { push(.chat) }.frame(minHeight: 58)
                    }
                    Divider()
                    Button(L10n.ui("切换队伍"), systemImage: "arrow.left.arrow.right") { push(.join) }
                        .font(.subheadline.weight(.medium)).frame(minHeight: 56)
                    if let notice = live.team.notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                    if live.team.offline { Label(L10n.ui("网络中断，轨迹仍在记录"), systemImage: "wifi.slash").font(.footnote) }
                }.padding(.horizontal, 22)
            }.scrollBounceBehavior(.basedOnSize)
        }
        .toolbar(.hidden, for: .navigationBar)
        .confirmInteractionOff(live, isPresented: $closing)
    }

    private var members: some View {
        HStack {
            Button { push(.manage) } label: {
                HStack(spacing: 8) {
                    HStack(spacing: -7) {
                        ForEach(value.members.prefix(3)) { person in
                            ChatPortrait(name: person.id == value.myId ? L10n.ui("我") : person.name,
                                         url: person.avatarUrl, size: 36, look: person.avatarLook)
                                .overlay { Circle().stroke(Color(uiColor: .systemBackground), lineWidth: 2) }
                        }
                    }
                    Text(L10n.ui("{1}/{2} 人", "\(value.members.count)", "\(value.maxPeople)")).font(.subheadline).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }.frame(minHeight: 44)
            }.buttonStyle(.plain)
            Spacer()
            if value.isLeader {
                Button(L10n.ui("邀请"), systemImage: "person.badge.plus") { push(.invite) }
                    .font(.subheadline.weight(.medium)).buttonStyle(.bordered).buttonBorderShape(.capsule)
                    .accessibilityIdentifier("team.invite")
            }
        }
    }

    private func link(_ title: String, _ icon: String, _ status: String, _ panel: TeamPanel) -> some View {
        Button { push(panel) } label: {
            HStack {
                PlaceLabel(title, icon: icon).layoutPriority(1)
                Spacer()
                Text(status).lineLimit(1).font(.subheadline).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }.frame(minHeight: 58).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

extension View {
    func confirmInteractionOff(_ live: RecordingLiveSession, isPresented: Binding<Bool>) -> some View {
        confirmationDialog(L10n.ui("关闭全部互动？"), isPresented: isPresented, titleVisibility: .visible) {
            Button(L10n.ui("关闭全部互动"), role: .destructive) { live.disableInteraction() }
            Button(L10n.ui("取消"), role: .cancel) {}
        } message: {
            Text((live.hasUnsentPhoto ? L10n.ui("将放弃未发送的图片。") : "") + L10n.ui("停止现场和队内位置共享，隐藏附近队伍及弹幕。徒步记录和跟线继续。"))
        }
    }
}

struct TeamPanelIcon: View {
    let symbol: String
    var body: some View {
        Image(systemName: symbol).font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.secondary).frame(width: 34, height: 34)
            .background(Color(uiColor: .secondarySystemBackground), in: Circle())
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }
}

struct TeamPlanThumbnail: View {
    let name: String

    var body: some View {
        let palette: [Color] = [.outingGreen, Color(red: 0.23, green: 0.42, blue: 0.50), .brown]
        let color = palette[name.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xffff } % palette.count]
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(color.opacity(0.12)))
            context.fill(Path(ellipseIn: CGRect(x: 27, y: 6, width: 10, height: 10)), with: .color(.orange.opacity(0.7)))
            for (i, heights) in [[25,14,22,18,25], [32,26,28,22,28], [25,30,35,30,26]].enumerated() {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: 46))
                for (x, y) in heights.enumerated() { path.addLine(to: CGPoint(x: x * 12, y: y)) }
                path.addLine(to: CGPoint(x: 48, y: 46))
                path.closeSubpath()
                context.fill(path, with: .color(color.opacity([0.25, 0.5, 0.95][i])))
            }
            var trail = Path()
            trail.move(to: CGPoint(x: 23, y: 31))
            trail.addCurve(to: CGPoint(x: 20, y: 47), control1: CGPoint(x: 6, y: 37), control2: CGPoint(x: 42, y: 37))
            context.stroke(trail, with: .color(.white.opacity(0.8)), lineWidth: 2)
        }.frame(width: 46, height: 46).clipShape(.rect(cornerRadius: 14))
    }
}
