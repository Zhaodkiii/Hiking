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
            default: return .other("暂时无法连接现场，请稍后重试。")
            }
        case DestinationAPIError.http(500...599, _): return .service
        default: return .other(error.localizedDescription)
        }
    }

    var message: String {
        switch self {
        case .cloud: "暂时无法验证账号。请重试连接，验证成功后会自动查找现场。"
        case .offline: "网络连接不可用。请检查无线局域网或蜂窝数据，联网后会自动重试。"
        case .cellular: "当前无法使用蜂窝数据。请连接无线局域网，或在设置中允许本应用使用蜂窝数据。"
        case .service: "暂时无法连接现场服务，请稍后重试。"
        case .other(let message): message
        }
    }

    var canRecover: Bool {
        if case .other = self { return false }
        return true
    }
}

struct RecordingLiveChooser: View {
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
    @State private var warning: String?
    private var search: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            List {
                if runtime.destinationAPI.accountID == nil {
                    Label("登录后可加入现场，记录和跟线不受影响。", systemImage: "person.crop.circle")
                        .foregroundStyle(.secondary)
                }
                if !items.isEmpty {
                    ForEach(items) { place in
                        Button {
                            if live.hasUnsentPhoto && place.id != live.roomID { pendingSwitch = place }
                            else { selected = place }
                        } label: {
                            row(place)
                        }
                        .accessibilityIdentifier("recording.live.room.\(place.id)")
                        .disabled(live.entering)
                    }
                }
                if loading && items.isEmpty {
                    ProgressView("正在查找现场").frame(maxWidth: .infinity)
                } else if let error {
                    message(error)
                } else if items.isEmpty {
                    message(.other(search.isEmpty ? "附近暂无可进入的现场，试试搜索地点。" : "没有匹配的地点，试试其他名称。"))
                }
                if let next, !loading {
                    Button("加载更多") { Task { await fetch(query, cursor: next) } }
                }
                if !search.isEmpty {
                    Button("返回附近", systemImage: "location") { text = "" }
                }
            }
            .listStyle(.plain)
            .safeAreaInset(edge: .bottom) { RecordingLiveChatStatus(recording: recording, sharing: live.sharing) }
            .navigationTitle(live.joined ? "换个现场" : "附近现场")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark", role: .close) { live.choosing = false }
                        .disabled(live.entering)
                }
            }
            .searchable(text: $text, prompt: "搜索地点")
            .task(id: "\(search)-\(retry)") { await discover() }
            .onChange(of: runtime.offline) { _, offline in
                if !offline, error?.canRecover == true, !loading { retry += 1 }
            }
            .onChange(of: scene) { _, phase in
                guard phase == .active, returningFromSettings else { return }
                returningFromSettings = false
                if error?.canRecover == true, !loading { retry += 1 }
            }
            .confirmationDialog("放弃未发送图片并切换现场？", isPresented: Binding(
                get: { pendingSwitch != nil },
                set: { if !$0 { pendingSwitch = nil } }
            ), titleVisibility: .visible, presenting: pendingSwitch) { place in
                Button("放弃并切换", role: .destructive) {
                    live.discardPhoto()
                    selected = place
                }
                Button("取消", role: .cancel) {}
            }
            .task(id: selected) {
                guard let selected else { return }
                defer { self.selected = nil }
                guard runtime.destinationAPI.accountID != nil else {
                    warning = "请登录后再加入现场。你可以继续记录和跟线。"
                    return
                }
                do { try await live.enter(selected, runtime: runtime) }
                catch { if !Task.isCancelled { warning = issue(for: error).message } }
            }
            .chatNotice($warning)
        }
        .tint(.outingGreen)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(live.entering)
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
                Text("轨迹仍在本机记录").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if issue == .cellular, let settings = URL(string: UIApplication.openSettingsURLString) {
                    Button("前往设置") {
                        returningFromSettings = true
                        openURL(settings)
                    }
                }
                Button(issue == .cloud ? "重新连接" : "重新查找", systemImage: "arrow.clockwise") {
                    revalidate = issue == .cloud
                    retry += 1
                }
            }.buttonStyle(.bordered)
        }.padding(.vertical).frame(maxWidth: .infinity)
    }

    private func row(_ place: ChatDiscovery) -> some View {
        HStack(spacing: 12) {
            Image(systemName: place.match == "inside" ? "location.fill" : "mountain.2.fill")
                .frame(width: 44, height: 44)
                .foregroundStyle(Color.outingGreen)
                .background(Color.outingGreen.opacity(0.11), in: Circle())
            VStack(alignment: .leading, spacing: 5) {
                Text(place.title).font(.headline)
                HStack(spacing: 6) {
                    if place.match == "inside" { Text("范围内").foregroundStyle(Color.outingGreen) }
                    else if let meters = place.distanceM {
                        Text("距边界 \(meters.formatted(.number.precision(.fractionLength(0)))) 米")
                    } else if search.isEmpty { Text("附近") }
                    else { Text(place.region) }
                    if place.state == "read_only" { Text("只读") }
                    if let count = place.preview?.presenceRange, let expiry = ChatDate.parse(place.preview?.validUntil),
                       expiry > Date() { Text("约 \(count) 人") }
                }.font(.caption).foregroundStyle(.secondary)
                if let preview = place.preview?.latestVisibleMessage {
                    Text(preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if place.id == live.roomID { Image(systemName: "checkmark") }
            else if selected == place { ProgressView() }
            else { Text("进入").font(.subheadline.bold()).foregroundStyle(Color.outingGreen) }
        }
        .padding(.vertical, 6)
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
                error = .other("暂时无法确定位置，请搜索地点或等待定位后重试。")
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
