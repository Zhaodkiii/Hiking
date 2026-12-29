import Charts
import SwiftUI

@MainActor @Observable
final class HikingProfileControls {
    var data: MyHikingProfile?
}

struct HikingProfileToolbar: ToolbarContent {
    let controls: HikingProfileControls
    let api: DestinationAPI
    let selectRoute: (HikingPublishedRoute) -> Void

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if let profile = controls.data?.profile {
                NavigationLink {
                    HikingUserPage(api: api, id: profile.publicId, selectRoute: selectRoute, preview: profile)
                } label: { Label(L10n.ui("预览主页"), systemImage: "eye") }
            }
            NavigationLink(value: AccountRoute.settings) {
                Label(L10n.ui("设置"), systemImage: "gearshape")
            }
        }
    }
}

struct HikingProfileHome: View {
    let controls: HikingProfileControls
    let api: DestinationAPI
    let formal: Bool
    let localName: String?
    let cloudReady: Bool
    let offline: Bool
    @ObservedObject var cloudStatus: HikingActivityCloudSync
    @ObservedObject var recordingSession: HikingRecordingSession
    let openRecording: () -> Void
    let selectRoute: (HikingPublishedRoute) -> Void
    let signIn: () -> Void
    var canManage = false
    @Environment(\.hikingPlanningActions) private var planning
    @Environment(\.hikingActivityCloudSync) private var cloud
    private var data: MyHikingProfile? { controls.data }
    @State private var editing = false
    @State private var failed = false
    @State private var showAwards = false

    @Namespace private var transition
    @State private var look = TrailLook.presets[0]
    @State private var showingWardrobe = false
    @State private var visible = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    private var year: HikingYear {
        if let annual = data?.annual { return annual.includingImports(recordingSession.records) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let year = calendar.component(.year, from: .now)
        var months = Array(repeating: 0.0, count: 12)
        var count = 0, ascent = 0.0, seconds = 0.0
        for record in recordingSession.records where calendar.component(.year, from: record.startedAt) == year {
            months[calendar.component(.month, from: record.startedAt) - 1] += record.distanceMeters
            count += 1
            ascent += record.ascentMeters
            seconds += Double(record.seconds)
        }
        return HikingYear(year: year, count: count, months: months, ascent: ascent, seconds: seconds)
    }

    private var rules: [CommunityMedal] {
        (data?.rules ?? CommunityMedal.defaults).filter { (0..<3).contains($0.slot) && $0.threshold > 0 }
    }

    private var header: some View {
        let profile = data?.profile
        let height: CGFloat = typeSize.isAccessibilitySize ? 475 : 342
        return ZStack(alignment: .bottomTrailing) {
            Image("TrailMeadow").resizable().accessibilityHidden(true)
            LinearGradient(colors: [.white.opacity(0.87), .white.opacity(0.62), .clear],
                           startPoint: .leading, endPoint: UnitPoint(x: 0.69, y: 0.45))
            LinearGradient(stops: [.init(color: .clear, location: 0.85),
                                   .init(color: Color(uiColor: .systemBackground), location: 1)],
                           startPoint: .top, endPoint: .bottom)
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    HikerAvatar(mine: profile?.isSelf == true, url: profile?.avatarUrl, size: 60,
                                look: profile?.hasCustomAvatar == true || (formal && profile == nil) ? nil : look)
                        .overlay(Circle().stroke(.white, lineWidth: 2))
                    if formal {
                        HStack(spacing: 4) {
                            Text(profile?.nickname ?? localName ?? L10n.ui("我的")).font(.title2.bold()).lineLimit(2)
                            if profile?.verified == true { Image(systemName: "checkmark.seal.fill").foregroundStyle(.blue) }
                            Button(L10n.ui("编辑资料"), systemImage: "pencil") { editing = true }
                                .labelStyle(.iconOnly).frame(width: 36, height: 44).disabled(!cloudReady || profile == nil)
                        }
                    } else {
                        Button(L10n.ui("登录"), action: signIn).font(.title2.bold()).frame(minHeight: 44)
                    }
                    if let data {
                        HStack(spacing: 5) {
                            Text(String(data.followingCount)).bold()
                            Text(L10n.ui("关注")).padding(.trailing, 7)
                            Text(String(data.followerCount)).bold()
                            Text(L10n.ui("粉丝"))
                        }.font(.subheadline)
                    }
                    Button { showingWardrobe = true } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "hanger")
                            Text(L10n.ui("徒步形象")).font(.subheadline.bold())
                            Image(systemName: "chevron.right").font(.caption2.bold())
                        }
                        .foregroundStyle(Color(red: 0.02, green: 0.32, blue: 0.2))
                        .padding(.horizontal, 14).frame(minHeight: 40)
                        .background(.white.opacity(0.89), in: Capsule())
                    }.accessibilityIdentifier("profile.plaza").padding(.top, 8)
                }
                .padding(.leading, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
                Spacer(minLength: 0)
            }.padding(.trailing, 166).padding(.bottom, 62)
            Button { showingWardrobe = true } label: {
                ZStack(alignment: .bottom) {
                    Ellipse().fill(.black.opacity(0.24)).blur(radius: 5).frame(width: 96, height: 15).padding(.bottom, 17)
                    if visible {
                        TrailCastStage(cast: [look], seed: 0, detail: false, portrait: .home,
                                       animated: phase == .active && !reduceMotion && !showingWardrobe)
                    }
                }
                .frame(width: 166, height: 224).contentShape(Rectangle())
            }
            .accessibilityLabel(L10n.ui("外观与装备"))
            .matchedTransitionSource(id: "hiker", in: transition)
            .padding(.trailing, 8).padding(.bottom, 30)
        }
        .frame(height: height).clipped().buttonStyle(.plain).foregroundStyle(.black)
        .onScrollVisibilityChange(threshold: 0.02) { visible = $0 }
        .onAppear { look = TrailLook.cached(api) ?? data?.profile.avatarLook ?? TrailLook.presets[0] }
        .onReceive(NotificationCenter.default.publisher(for: .trailLookSaved)) { note in
            if note.object as? String == TrailLook.key(api) { look = TrailLook.cached(api) ?? data?.profile.avatarLook ?? TrailLook.presets[0] }
        }
    }

    var body: some View {
        let annual = year
        ScrollView {
            VStack(spacing: 14) {
                header
                if let bio = data?.profile.bio, !bio.isEmpty {
                    Text(bio).font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20)
                }
                if data?.visible == false && data?.profile.isPublic == true {
                    Text(L10n.ui("管理员已暂时隐藏你的主页。")).font(.footnote).foregroundStyle(.secondary)
                }
                if formal { syncStatus }
                if cloudReady && failed {
                    Button(L10n.ui("资料加载失败，轻点重试")) { Task { await load() } }
                } else if cloudReady && formal && data == nil {
                    ProgressView().padding()
                }
                VStack(spacing: 10) {
                    YearCard(year: annual, local: formal && data == nil)
                    Divider().padding(.vertical, 5)
                    if !recordingSession.historyImportIssues.isEmpty {
                        Text(L10n.ui("部分历史记录未能自动导入，请在「路线与活动」中检查。"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    shortcuts
                    Divider().padding(.top, 8)
                }.padding(.horizontal, 20)
                if !rules.isEmpty {
                    Button { showAwards = true } label: {
                        HikingAwards(year: annual, rules: rules, expanded: false)
                    }.buttonStyle(.plain).padding(.horizontal, 20)
                }
                RecentHikes(session: recordingSession, openRecording: openRecording)
                    .id(api.accountID)
                utilities
                RecommendedHikers(api: api, selectRoute: selectRoute)
            }.padding(.bottom, 24)
        }
        .ignoresSafeArea(edges: .top)
        .background(Color(uiColor: .systemBackground))
        .navigationDestination(isPresented: $showingWardrobe) {
            TrailWardrobe(api: api, sync: formal)
                .navigationTransition(.zoom(sourceID: "hiker", in: transition))
        }
        .onChange(of: showingWardrobe) { if !showingWardrobe { look = TrailLook.cached(api) ?? data?.profile.avatarLook ?? TrailLook.presets[0] } }
        .scrollEdgeEffectHidden(true, for: .top)
        .tint(.hikingPine)
        .sheet(isPresented: $editing, onDismiss: { Task { await load() } }) {
            if let data { ProfileEditor(api: api, profile: data.profile) { controls.data = $0 } }
        }
        .sheet(isPresented: $showAwards) {
            ScrollView { HikingAwards(year: annual, rules: rules, expanded: true).padding(24) }
                .presentationDetents([.height(360), .large]).presentationDragIndicator(.visible)
        }
        .task(id: cloudReady) { await load() }
        .refreshable {
            if let cloud, cloud.isEnabled, cloud.accountID == api.accountID { cloud.wake() }
            await load()
        }
    }

    @ViewBuilder private var syncStatus: some View {
        let count = cloudStatus.pendingCount
        if offline || !cloudReady || count > 0 || cloudStatus.isWorking || cloudStatus.message != nil {
            HStack(spacing: 10) {
                Image(systemName: offline ? "icloud.slash" : "arrow.triangle.2.circlepath.icloud")
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(offline ? L10n.ui("离线中，仍可记录徒步") : !cloudReady ? L10n.ui("正在连接账户服务") :
                            cloudStatus.isWorking ? L10n.ui("正在同步") : cloudStatus.message != nil ? L10n.ui("同步暂未完成") : L10n.ui("等待同步"))
                    if count > 0 { Text(L10n.ui("{1} 条轨迹变更待同步", "\(count)")).foregroundStyle(.secondary) }
                }
                Spacer()
                if cloudReady && !cloudStatus.isWorking && (count > 0 || cloudStatus.message != nil) {
                    Button(L10n.ui("重试")) { cloudStatus.retry() }.frame(minHeight: 44)
                }
            }
            .font(.subheadline).padding(.horizontal, 18).padding(.vertical, 6)
            .preference(key: PageOfflineStatus.self, value: offline)
            .accessibilityElement(children: .contain).accessibilityIdentifier("profile.syncStatus")
        }
    }

    private func load() async {
        guard cloudReady, formal, api.accountID != nil else { return }
        do {
            let result: MyHikingProfile = try await api.profileData("me/profile/")
            try Task.checkCancellation()
            if TrailLook.cached(api) == nil, let cloudLook = result.profile.avatarLook {
                look = cloudLook
            }
            controls.data = result
            failed = false
        } catch { if !Task.isCancelled { failed = true } }
    }

    private var utilities: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            NavigationLink {
                HikingGPXLibraryView(session: recordingSession, onOpenRecording: openRecording, startImport: true)
            } label: { Label(L10n.ui("导入"), systemImage: "square.and.arrow.down") }
                .accessibilityIdentifier("profile.import")
            if canManage {
                NavigationLink(value: AccountRoute.destinations) { Label(L10n.ui("地点管理"), systemImage: "map.circle") }
            }
            NavigationLink {
                HikingPlanEditorView(api: planning.api ?? api)
                    .toolbarVisibility(.visible, for: .navigationBar)
            } label: { Label(L10n.ui("发起队伍"), systemImage: "person.badge.plus") }
            .accessibilityIdentifier("profile.createTeam")
        }.buttonStyle(ProfileUtilityStyle()).padding(.horizontal, 20)
    }

    private var shortcuts: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 16) {
            NavigationLink {
                HikingGPXLibraryView(session: recordingSession, onOpenRecording: openRecording)
            } label: { shortcut(L10n.ui("路线与活动"), "map") }
            NavigationLink {
                HikingSavedRoutesView(api: api, selectRoute: selectRoute, showFavorites: true)
            } label: { shortcut(L10n.ui("收藏线路"), "bookmark") }
            NavigationLink {
                HikingSavedRoutesView(api: api, selectRoute: selectRoute)
            } label: { shortcut(L10n.ui("离线下载"), "arrow.down.to.line") }
            if let plans = planning.api {
                NavigationLink {
                    HikingMyPlansView(api: plans, onStart: planning.start, onSignIn: planning.signIn)
                } label: { shortcut(L10n.ui("我的计划"), "calendar") }
            } else { Button(action: signIn) { shortcut(L10n.ui("我的计划"), "calendar") } }
        }.buttonStyle(.plain)
    }

    private func shortcut(_ label: String, _ image: String) -> some View {
        VStack(spacing: 9) {
            Image(systemName: image).font(.title2).foregroundStyle(Color.hikingPine)
            Text(label).font(.footnote.weight(.medium))
        }.frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
    }
}

private struct ProfileUtilityStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
        }.frame(minHeight: 50).contentShape(Rectangle()).opacity(configuration.isPressed ? 0.5 : 1)
    }
}

private struct YearCard: View {
    let year: HikingYear
    let local: Bool
    @State private var expanded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(L10n.ui("今年的徒步")).font(.headline)
                if local { Text(L10n.ui("本机记录")).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button {
                    withAnimation { expanded.toggle() }
                } label: {
                    Label(L10n.ui("月度趋势"), systemImage: expanded ? "chevron.up" : "chart.bar")
                        .font(.footnote.weight(.medium))
                }
            }
            HStack(spacing: 16) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(year.kilometers.formatted(.number.precision(.fractionLength(0...1))))
                        .font(.system(size: 49, weight: .bold, design: .rounded))
                    Text("km").font(.title2.bold())
                }.foregroundStyle(Color.hikingPine).lineLimit(1).minimumScaleFactor(0.55).layoutPriority(1)
                Chart(year.months.indices, id: \.self) { i in
                    AreaMark(x: .value("Month", i), y: .value("km", year.months[i] / 1000))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(LinearGradient(colors: [.hikingPine.opacity(0.21), .clear], startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("Month", i), y: .value("km", year.months[i] / 1000))
                        .interpolationMethod(.monotone).foregroundStyle(Color.hikingPine)
                }.chartXAxis(.hidden).chartYAxis(.hidden).frame(minWidth: 88, maxWidth: .infinity).frame(height: 52)
            }
            HStack {
                metric(String(year.count), L10n.ui("次数"))
                metric(year.ascent.formatted(.number.precision(.fractionLength(0))) + " m", L10n.ui("累计爬升"))
                metric((year.seconds / 3600).formatted(.number.precision(.fractionLength(0...1))) + " h", L10n.ui("时长"))
            }
            if expanded {
            if year.count > 0 {
                if year.months.filter({ $0 > 0 }).count < 2 {
                    VStack(spacing: 6) {
                        HStack(spacing: 5) {
                            ForEach(year.months.indices, id: \.self) { i in
                                VStack(spacing: 6) {
                                    Capsule().fill(year.months[i] > 0 ? Color.hikingPine : Color.secondary.opacity(0.17))
                                        .frame(height: 6)
                                    Text(String(i + 1)).font(.caption2)
                                        .foregroundStyle(year.months[i] > 0 ? Color.hikingPine : .secondary)
                                }.accessibilityLabel(L10n.ui("{1} 月，{2} 公里", "\(i + 1)", "\(year.months[i] / 1000)"))
                            }
                        }
                    }
                } else {
                Chart(year.months.indices, id: \.self) { i in
                    BarMark(x: .value(L10n.ui("月"), String(i + 1)), y: .value(L10n.ui("公里"), year.months[i] / 1000))
                        .foregroundStyle(Color.hikingPine.opacity(0.65)).cornerRadius(4)
                }
                .chartYAxis(.hidden).chartXAxis { AxisMarks { AxisValueLabel() } }.frame(height: 68)
                }
            } else {
                Text(L10n.ui("今年暂无徒步数据")).font(.footnote).foregroundStyle(.secondary)
            }
            }
        }
    }
    private func metric(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct HikingAwards: View {
    let year: HikingYear
    let rules: [CommunityMedal]
    let expanded: Bool

    private func patch(_ slot: Int) -> some View {
        GeometryReader { proxy in
            Image("TrailPatches").resizable()
                .frame(width: proxy.size.width * 3, height: proxy.size.height)
                .offset(x: -CGFloat(slot) * proxy.size.width)
        }.clipped().accessibilityHidden(true)
    }

    var body: some View {
        let values = [Double(year.count), year.kilometers, year.ascent]
        let unlocked = rules.map { values[$0.slot] >= $0.threshold }
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(L10n.ui("我的勋章")).font(.headline)
                Spacer()
                Text("\(unlocked.filter { $0 }.count) / \(rules.count)").font(.subheadline).foregroundStyle(Color.hikingPine)
                if !expanded { Image(systemName: "chevron.right").font(.caption) }
            }
            if expanded {
                ForEach(rules.indices, id: \.self) { i in
                    let rule = rules[i]
                    HStack(spacing: 14) {
                        patch(rules[i].slot).frame(width: 58, height: 58)
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                Text(rules[i].title).font(.headline)
                                Spacer()
                                if unlocked[i] { Image(systemName: "checkmark.seal.fill").foregroundStyle(Color.hikingPine) }
                            }
                            Text([L10n.ui("完成徒步"),L10n.ui("累计公里"),L10n.ui("爬升米数")][rule.slot] + " · " + String(Int(rule.threshold)))
                                .font(.footnote).foregroundStyle(.secondary)
                            ProgressView(value: min(1, values[rule.slot] / rule.threshold)).tint(Color.hikingPine)
                        }
                    }
                }
            } else {
            HStack(alignment: .top) {
                ForEach(rules.indices, id: \.self) { i in
                    VStack(spacing: 8) {
                        patch(rules[i].slot)
                            .frame(width: 76, height: 76)
                            .saturation(unlocked[i] ? 1 : 0.55)
                            .opacity(unlocked[i] ? 1 : 0.74)
                            .overlay(alignment: .bottomTrailing) {
                                if !unlocked[i] {
                                    Image(systemName: "lock.fill").font(.caption2).padding(4)
                                        .background(.regularMaterial, in: Circle())
                                }
                            }
                        Text(rules[i].title).font(.footnote)
                    }.frame(maxWidth: .infinity).accessibilityValue(unlocked[i] ? L10n.ui("已获得") : L10n.ui("未获得"))
                }
            }
            }
        }
    }
}

private struct ProfileEditor: View {
    let api: DestinationAPI
    let saved: (MyHikingProfile) -> Void
    @State private var draft: HikerEdit
    @State private var busy = false
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss

    init(api: DestinationAPI, profile: Hiker, saved: @escaping (MyHikingProfile) -> Void) {
        self.api = api
        self.saved = saved
        _draft = State(initialValue: HikerEdit(nickname: profile.nickname, bio: profile.bio, isPublic: profile.isPublic))
    }

    var body: some View {
        NavigationStack {
            Form {
                if let id = api.accountID {
                    Section { AccountAvatarEntry(owner: id) } footer: { Text(L10n.ui("头像与账号共用，修改后单独保存。")) }
                }
                Section {
                    TextField(L10n.ui("昵称"), text: $draft.nickname)
                    TextField(L10n.ui("个人简介"), text: $draft.bio, axis: .vertical).lineLimit(2...5)
                } footer: { Text(L10n.ui("昵称最多 24 字，简介最多 120 字。")) }
                Section {
                    Toggle(L10n.ui("公开主页"), isOn: $draft.isPublic)
                } footer: { Text(L10n.ui("主页默认公开。关闭后，其他人无法查看你的主页，已发布的线路仍然公开。年度数据仅自己可见。")) }
                if failed { Text(L10n.ui("保存失败，请重试")).foregroundStyle(.red) }
            }
            .navigationTitle(L10n.ui("编辑资料")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("取消")) { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.ui("保存")) {
                        busy = true
                        Task {
                            defer { busy = false }
                            do {
                                let result: MyHikingProfile = try await api.send("me/profile/", method: "PUT", body: draft, authenticated: true)
                                saved(result)
                                dismiss()
                            } catch { failed = true }
                        }
                    }.disabled(busy || draft.nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                               draft.nickname.count > 24 || draft.bio.count > 120)
                }
            }
        }.interactiveDismissDisabled(busy)
    }
}
