import Charts
import SwiftUI

struct HikingProfileHome: View {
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
    @State private var data: MyHikingProfile?
    @State private var editing = false
    @State private var failed = false
    @State private var showAwards = false

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                HikerHeader(profile: data?.profile, counts: data, compact: true, localName: formal && localName?.isEmpty == false ? localName : nil) {
                    if formal {
                        Button(L10n.ui("编辑资料")) { editing = true }.disabled(data == nil || !cloudReady)
                    } else {
                        Button(L10n.ui("登录"), action: signIn)
                    }
                }
                .overlay(alignment: .top) {
                    HStack(spacing: 10) {
                        Text(L10n.ui("我的")).font(.title.bold()).accessibilityAddTraits(.isHeader)
                        Spacer()
                        NavigationLink {
                            HikingGPXLibraryView(session: recordingSession, onOpenRecording: openRecording, startImport: true)
                        } label: {
                            Text(L10n.ui("导入")).font(.subheadline.weight(.medium)).frame(minHeight: 34)
                        }.buttonBorderShape(.capsule).accessibilityIdentifier("profile.import")
                        if let profile = data?.profile {
                            NavigationLink {
                                HikingUserPage(api: api, id: profile.publicId, selectRoute: selectRoute, preview: profile)
                            } label: { Label(L10n.ui("预览主页"), systemImage: "eye").font(.body).frame(width: 34, height: 34) }
                        }
                        NavigationLink(value: AccountRoute.settings) {
                            Label(L10n.ui("设置"), systemImage: "gearshape").font(.body).frame(width: 34, height: 34)
                        }
                    }
                    .labelStyle(.iconOnly).buttonStyle(.glass).buttonBorderShape(.circle)
                    .controlSize(.small).tint(.primary).padding(.horizontal, 20).padding(.top, 63)
                }
                if data?.visible == false && data?.profile.isPublic == true {
                    Text(L10n.ui("管理员已暂时隐藏你的主页。")).font(.footnote).foregroundStyle(.secondary)
                }
                NavigationLink {
                    TrailWardrobe(api: api, sync: formal)
                } label: {
                    HStack { Label(L10n.ui("徒步形象"), systemImage: "figure.hiking").font(.headline)
                    Spacer()
                    Text(L10n.ui("外观与装备")).font(.footnote).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.footnote) }
                }
                .padding(.horizontal, 22).frame(minHeight: 48)
                .accessibilityIdentifier("profile.plaza")
                if formal { syncStatus }
                if cloudReady && failed {
                    Button(L10n.ui("资料加载失败，轻点重试")) { Task { await load() } }
                } else if cloudReady && formal && data == nil {
                    ProgressView().padding()
                }
                VStack(spacing: 10) {
                    if let annual = data?.annual {
                        YearCard(year: annual.includingImports(recordingSession.records))
                        Divider()
                    }
                    if !recordingSession.historyImportIssues.isEmpty {
                        Text(L10n.ui("部分历史记录未能自动导入，请在「路线与活动」中检查。"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    shortcuts
                }.profileCard()
                RecentHikes(session: recordingSession, openRecording: openRecording)
                    .id(api.accountID)
                RecommendedHikers(api: api, selectRoute: selectRoute)
                if let data, !data.rules.isEmpty {
                    Button { showAwards = true } label: {
                        HikingAwards(year: data.annual.includingImports(recordingSession.records), rules: data.rules, expanded: false)
                    }.buttonStyle(.plain).profileCard()
                }
            }.padding(.bottom, 24)
        }
        .ignoresSafeArea(edges: .top)
        .background(Color(uiColor: .systemGroupedBackground))
        .toolbarVisibility(.hidden, for: .navigationBar)
        .scrollEdgeEffectHidden(true, for: .top)
        .tint(.hikingPine)
        .sheet(isPresented: $editing, onDismiss: { Task { await load() } }) {
            if let data { ProfileEditor(api: api, profile: data.profile) { self.data = $0 } }
        }
        .sheet(isPresented: $showAwards) {
            if let data {
                ScrollView { HikingAwards(year: data.annual.includingImports(recordingSession.records), rules: data.rules, expanded: true).padding(24) }
                    .presentationDetents([.height(360), .large]).presentationDragIndicator(.visible)
            }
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
            .accessibilityElement(children: .contain).accessibilityIdentifier("profile.syncStatus")
        }
    }

    private func load() async {
        guard cloudReady, formal, api.accountID != nil else { return }
        do {
            let result: MyHikingProfile = try await api.profileData("me/profile/")
            try Task.checkCancellation()
            data = result
            failed = false
        } catch { if !Task.isCancelled { failed = true } }
    }

    private var shortcuts: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 4)], spacing: 16) {
            NavigationLink {
                HikingGPXLibraryView(session: recordingSession, onOpenRecording: openRecording)
            } label: { shortcut(L10n.ui("路线与活动"), "map") }
            NavigationLink {
                HikingSavedRoutesView(api: api, selectRoute: selectRoute, showFavorites: true)
            } label: { shortcut(L10n.ui("收藏线路"), "bookmark") }
            NavigationLink {
                HikingSavedRoutesView(api: api, selectRoute: selectRoute)
            } label: { shortcut(L10n.ui("离线下载"), "arrow.down.to.line") }
            if canManage {
                NavigationLink(value: AccountRoute.destinations) { shortcut(L10n.ui("地点管理"), "map.circle") }
            }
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

private struct YearCard: View {
    let year: HikingYear
    @State private var expanded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(L10n.ui("今年的徒步")).font(.headline)
                Spacer()
                Button {
                    withAnimation { expanded.toggle() }
                } label: {
                    Label(L10n.ui("月度趋势"), systemImage: expanded ? "chevron.up" : "chart.bar")
                        .font(.footnote.weight(.medium))
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 4)]) {
                metric(year.kilometers.formatted(.number.precision(.fractionLength(0...1))), L10n.ui("里程 (km)"))
                metric(String(year.count), L10n.ui("次数"))
                metric(year.ascent.formatted(.number.precision(.fractionLength(0))), L10n.ui("爬升 (m)"))
                metric((year.seconds / 3600).formatted(.number.precision(.fractionLength(0...1))), L10n.ui("时长 (h)"))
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
    var body: some View {
        let values = [Double(year.count), year.kilometers, year.ascent]
        let unlocked = rules.map { values[$0.slot] >= $0.threshold }
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(L10n.ui("我的勋章")).font(.headline)
                Spacer()
                Text(L10n.ui("今年已获得 {1} 枚", "\(unlocked.filter { $0 }.count)")).font(.footnote).foregroundStyle(.secondary)
                if !expanded { Image(systemName: "chevron.right").font(.caption) }
            }
            if expanded {
                ForEach(rules.indices, id: \.self) { i in
                    let rule = rules[i]
                    HStack(spacing: 14) {
                        Image("TrailMedal" + String(rules[i].slot)).resizable().scaledToFit().frame(width: 58, height: 58)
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
                        Image("TrailMedal" + String(rules[i].slot)).resizable().scaledToFit()
                            .frame(width: 60, height: 60)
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
