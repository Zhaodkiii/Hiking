import SwiftUI
import CoreLocation
import Network

extension EnvironmentValues {
    @Entry var recordingCloudRetry: (@MainActor () async -> Void)? = nil
}

enum RecordingDiscoveryIssue: Equatable {
    case cloud, offline, cellular, service, other(String)

    static func classify(_ error: Error, cloudBlocked: Bool, cellularDenied: Bool = false,
                         offline: Bool = false) -> Self {
        switch error {
        case let url as URLError:
            if url.code == .dataNotAllowed || url.networkUnavailableReason == .cellular { return .cellular }
            switch url.code {
            case .notConnectedToInternet, .networkConnectionLost:
                if cellularDenied { return .cellular }
                if cloudBlocked && !offline { return .cloud }
                return .offline
            case .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .secureConnectionFailed:
                return .service
            default: return .other(L10n.ui("暂时无法连接现场，请稍后重试。"))
            }
        case DestinationAPIError.http(500...599, _): return .service
        default: return .other(error.localizedDescription)
        }
    }

    var message: String {
        switch self {
        case .cloud: L10n.ui("暂时无法验证账号。请重试连接，验证成功后会自动查找现场。")
        case .offline: L10n.ui("网络连接不可用。请检查无线局域网或蜂窝数据，联网后会自动重试。")
        case .cellular: L10n.ui("当前无法使用蜂窝数据。请连接无线局域网，或在设置中允许本应用使用蜂窝数据。")
        case .service: L10n.ui("暂时无法连接现场服务，请稍后重试。")
        case .other(let message): message
        }
    }

    var canRecover: Bool {
        if case .other = self { return false }
        return true
    }
}

struct RecordingPlaceSheet: View {
    @Bindable var live: RecordingLiveSession
    @EnvironmentObject private var recording: HikingRecordingSession
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var confirmDiscard = false
    @State private var reconnecting = false
    @Environment(ChatRuntime.self) private var runtime

    private var compactHeight: CGFloat {
        guard live.inPlace else { return 366 }
        return recording.broadcast.isPublic ? 480 : 417
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(live.inPlace ? live.title : L10n.ui("附近地点"))
                    .font(.title2.bold()).lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { live.dismissSheet() } label: {
                    Image(systemName: "xmark").font(.subheadline.bold())
                        .foregroundStyle(.secondary)
                        .frame(width: 33, height: 33)
                        .background(Color(uiColor: .secondarySystemBackground), in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.ui("关闭")).disabled(live.entering)
            }
            .padding(.top, 22).padding(.bottom, 8)
            if live.inPlace {
                details
            } else {
                NearbyRecordingPlaces(live: live)
            }
        }
        .padding(.horizontal, 22)
        .tint(.outingGreen)
        .presentationBackground(Color(uiColor: .systemBackground))
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(compactHeight), .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(live.entering)
        .confirmationDialog(L10n.ui("放弃未发送的图片并退出地点？"), isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button(L10n.ui("放弃并退出"), role: .destructive) {
                live.discardPhoto()
                live.leave()
            }
            Button(L10n.ui("取消"), role: .cancel) {}
        }
        .task(id: reconnecting) {
            guard reconnecting, live.inPlace, let place = live.lastPlace else { return }
            defer { reconnecting = false }
            do { try await live.enter(place, runtime: runtime) }
            catch { if !Task.isCancelled { live.notice = error.localizedDescription } }
        }
        .chatNotice($live.notice)
    }

    private var details: some View {
        ScrollView {
            VStack(spacing: 0) {
                if live.room == nil {
                    Button(L10n.ui("现场连接已中断，重新进入"), systemImage: "arrow.clockwise") {
                        reconnecting = true
                    }.frame(minHeight: 48)
                }
                let count = live.recordingPlacePeople.count
                Button(action: live.showPlacePeople) {
                    HStack {
                        PlaceLabel(L10n.ui("现场人员"), icon: "person.2")
                        Spacer()
                        Text(L10n.ui("{1} 人", "\(count)")).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                    }
                    .frame(minHeight: 57).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(count == 0)
                Divider()
                Toggle(isOn: $live.commentsEnabled) {
                    PlaceLabel(L10n.ui("显示弹幕"), icon: "text.bubble")
                }.frame(minHeight: 57)
                Divider()
                let requested = live.sharing.request != nil
                Toggle(isOn: Binding(get: { live.sharing.request != nil }, set: { enabled in
                    if enabled { live.sharing.start() } else { live.sharing.stop() }
                })) {
                    PlaceLabel(L10n.ui("共享位置"), icon: "location",
                               hint: !live.canShareInPlace ? L10n.ui("当前地点暂不支持位置共享") :
                                requested && live.sharing.mine == nil ? L10n.ui("正在连接现场…") :
                                (recording.broadcast.isPublic ? L10n.ui("场内外成员可见精确位置和轨迹") : L10n.ui("场内外成员可见你的精确位置")))
                }
                .disabled(!requested && (!recording.canResume || !live.canShareInPlace))
                .accessibilityIdentifier("live.share")
                .padding(.vertical, 12)
                Divider()
                RecordingLiveShareToggle(live: live)
                Divider()
                Button(L10n.ui("退出地点"), role: .destructive) {
                    if live.hasUnsentPhoto { confirmDiscard = true }
                    else { live.leave() }
                }
                .frame(maxWidth: .infinity, minHeight: 62)
                .accessibilityHint(L10n.ui("停止现场位置共享，保留徒步记录和公开设置"))
                .accessibilityIdentifier("recording.place.leave")
            }
            .font(.body)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

struct PlaceLabel: View {
    let title: String
    let icon: String
    var hint: String?

    init(_ title: String, icon: String, hint: String? = nil) {
        self.title = title
        self.icon = icon
        self.hint = hint
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).frame(width: 22).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                if let hint { Text(hint).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct NearbyRecordingPlaces: View {
    @Bindable var live: RecordingLiveSession
    @Environment(ChatRuntime.self) private var runtime
    @EnvironmentObject private var recording: HikingRecordingSession
    @State private var text = ""
    @State private var loading = true
    @State private var items: [ChatDiscovery] = []
    @State private var next: String?
    @State private var query: [String: String] = [:]
    @Environment(\.recordingCloudRetry) private var retryCloud
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scene
    @State private var error: RecordingDiscoveryIssue?
    @State private var returningFromSettings = false
    @State private var revalidate = false
    @State private var retry = 0
    @State private var selected: ChatDiscovery?
    @State private var pendingSwitch: ChatDiscovery?
    private var search: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(L10n.ui("搜索地点"), text: $text).submitLabel(.search)
                if !text.isEmpty {
                    Button(L10n.ui("清除"), systemImage: "xmark.circle.fill") { text = "" }
                        .labelStyle(.iconOnly).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14).frame(minHeight: 44)
            .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 14))
            ScrollView {
                VStack(spacing: 0) {
                    if runtime.destinationAPI.accountID == nil {
                        Text(L10n.ui("登录后可进入地点，记录和跟线不受影响。"))
                            .font(.footnote).foregroundStyle(.secondary).padding(.vertical)
                    }
                    ForEach(items) { place in
                        Button {
                            if live.hasUnsentPhoto { pendingSwitch = place }
                            else { selected = place }
                        } label: { row(place) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("recording.live.room.\(place.id)")
                        .disabled(live.entering || selected != nil)
                        if place.id != items.last?.id { Divider() }
                    }
                    if loading {
                        ProgressView(L10n.ui("正在查找地点")).padding()
                    } else if let error {
                        message(error)
                    } else if items.isEmpty {
                        message(.other(search.isEmpty ? L10n.ui("附近暂无可进入的地点，试试搜索。") : L10n.ui("没有匹配的地点，试试其他名称。")))
                    }
                    if let next, !loading {
                        Button(L10n.ui("加载更多")) { Task { await fetch(query, cursor: next) } }
                            .frame(minHeight: 48)
                    }
                }.frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
        }
        .task(id: "\(search)-\(retry)") { await discover() }
        .onChange(of: runtime.offline) { _, offline in
            if !offline, error?.canRecover == true, !loading { retry += 1 }
        }
        .onChange(of: scene) { _, phase in
            guard phase == .active, returningFromSettings else { return }
            returningFromSettings = false
            if error?.canRecover == true, !loading { retry += 1 }
        }
        .confirmationDialog(L10n.ui("放弃未发送图片并进入地点？"), isPresented: Binding(
            get: { pendingSwitch != nil },
            set: { if !$0 { pendingSwitch = nil } }
        ), titleVisibility: .visible, presenting: pendingSwitch) { place in
            Button(L10n.ui("放弃并进入"), role: .destructive) {
                live.discardPhoto()
                selected = place
            }
            Button(L10n.ui("取消"), role: .cancel) {}
        }
        .task(id: selected) {
            guard let selected else { return }
            defer { self.selected = nil }
            guard runtime.destinationAPI.accountID != nil else {
                live.notice = L10n.ui("请登录后再进入地点。你可以继续记录和跟线。")
                return
            }
            do { try await live.enter(selected, runtime: runtime) }
            catch { if !Task.isCancelled { live.notice = issue(for: error).message } }
        }
    }

    private func issue(for error: Error) -> RecordingDiscoveryIssue {
        let api = runtime.destinationAPI
        let path = runtime.imageMonitor.currentPath
        let issue = RecordingDiscoveryIssue.classify(error,
            cloudBlocked: api.accountID != nil && !api.cloudAllowed(),
            cellularDenied: path.status == .unsatisfied && path.unsatisfiedReason == .cellularDenied,
            offline: runtime.transportOffline)
        #if DEBUG
        // Never log the URL, nearby coordinates, account or search text.
        let failure = error as NSError
        print("[NearbyRooms] \(failure.domain) code=\(failure.code) path=\(path.status) cloudAllowed=\(api.cloudAllowed())")
        #endif
        return issue
    }

    private func message(_ issue: RecordingDiscoveryIssue) -> some View {
        VStack(spacing: 12) {
            Text(issue.message).font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if issue.canRecover, recording.phase == .recording {
                Text(L10n.ui("轨迹仍在本机记录")).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if issue == .cellular, let settings = URL(string: UIApplication.openSettingsURLString) {
                    Button(L10n.ui("前往设置")) {
                        returningFromSettings = true
                        openURL(settings)
                    }
                }
                Button(issue == .cloud ? L10n.ui("重新连接") : L10n.ui("重新查找"), systemImage: "arrow.clockwise") {
                    revalidate = issue == .cloud
                    retry += 1
                }
            }.buttonStyle(.bordered)
        }.padding(.vertical).frame(maxWidth: .infinity)
    }

    private func row(_ place: ChatDiscovery) -> some View {
        let inside = place.match == "inside"
        return HStack(spacing: 12) {
            Image(systemName: inside ? "location.fill" : "mountain.2")
                .font(.subheadline)
                .foregroundStyle(inside ? Color.outingGreen : .secondary)
                .frame(width: 36, height: 36)
                .background(inside ? Color.outingGreen.opacity(0.09) : Color(uiColor: .secondarySystemBackground), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(place.title).font(.body.weight(.medium)).foregroundStyle(Color.primary).lineLimit(2)
                HStack(spacing: 6) {
                    if inside { Text(L10n.ui("当前位置")) }
                    else if let meters = place.distanceM {
                        Text(meters >= 1000
                            ? L10n.ui("距边界 {1} 公里", "\((meters / 1000).formatted(.number.precision(.fractionLength(1))))")
                            : L10n.ui("距边界 {1} 米", "\(Int(max(0, meters).rounded()))"))
                    } else { Text(search.isEmpty ? L10n.ui("附近") : place.region) }
                    if place.state == "read_only" { Text(L10n.ui("只读")) }
                }.font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if selected == place { ProgressView() }
            else { Text(L10n.ui("进入")).font(.subheadline.weight(.medium)).foregroundStyle(Color.outingGreen) }
        }
        .padding(.vertical, 10).frame(minHeight: 72)
        .contentShape(Rectangle()).foregroundStyle(.primary)
    }

    private func discover() async {
        next = nil
        items = []
        error = nil
        loading = true
        if revalidate {
            revalidate = false
            await retryCloud?()
            guard !Task.isCancelled else { return }
        }
        if !search.isEmpty {
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            query = ["q": search]
        } else {
            guard let near = ChatDiscovery.nearbyQuery(recording.location) else {
                error = .other(L10n.ui("暂时无法确定位置，请搜索地点或等待定位后重试。"))
                loading = false
                return
            }
            query = ["near": near]
        }
        await fetch(query, cursor: nil)
    }

    private func fetch(_ parameters: [String: String], cursor: String?) async {
        loading = true
        error = nil
        let api = runtime.destinationAPI
        var request = parameters
        request["cursor"] = cursor
        let prior = cursor == nil ? [] : items
        func show(_ page: ChatDiscoveryPage) {
            guard !Task.isCancelled, query == parameters, api.accountID == runtime.destinationAPI.accountID else { return }
            var ids = Set(prior.map(\.id))
            items = prior + page.items.filter { ids.insert($0.id).inserted }
            next = page.nextCursor == cursor ? nil : page.nextCursor
        }
        defer { if !Task.isCancelled, query == parameters { loading = false } }
        do {
            let page = try await api.discoverRooms(request, preview: show)
            show(page)
        } catch {
            guard !Task.isCancelled, query == parameters, api.accountID == runtime.destinationAPI.accountID else { return }
            self.error = issue(for: error)
        }
    }
}
