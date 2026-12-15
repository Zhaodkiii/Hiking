import SwiftUI
import CoreLocation

struct RecordingLiveChooser: View {
    @Bindable var live: RecordingLiveSession
    @Environment(ChatRuntime.self) private var runtime
    @EnvironmentObject private var recording: HikingRecordingSession
    @State private var text = ""
    @State private var loading = true
    @State private var items: [ChatDiscovery] = []
    @State private var next: String?
    @State private var query: [String: String] = [:]
    @State private var error: String?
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
                if loading {
                    ProgressView("正在查找现场").frame(maxWidth: .infinity)
                } else if let error {
                    message(error)
                } else if items.isEmpty {
                    message(search.isEmpty ? "附近暂无可进入的现场，试试搜索地点。" : "没有匹配的地点，试试其他名称。")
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
                catch { if !Task.isCancelled { warning = error.localizedDescription } }
            }
            .chatNotice($warning)
        }
        .tint(.outingGreen)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(live.entering)
    }

    private func message(_ message: String) -> some View {
        VStack(spacing: 12) {
            Text(message).font(.subheadline).foregroundStyle(.secondary)
            Button("重新查找", systemImage: "arrow.clockwise") { retry += 1 }.buttonStyle(.bordered)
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
        if !search.isEmpty {
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            query = ["q": search]
        } else {
            guard let near = ChatDiscovery.nearbyQuery(recording.location) else {
                error = "暂时无法确定位置，请搜索地点或等待定位后重试。"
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
        defer { if !Task.isCancelled, query == parameters { loading = false } }
        do {
            let page: ChatDiscoveryPage = try await api.send("map-chat/rooms/", method: "GET", query: request,
                body: nil as [String: String]?, authenticated: api.accountID != nil)
            guard !Task.isCancelled, query == parameters, api.accountID == runtime.destinationAPI.accountID else { return }
            var ids = Set(items.map(\.id))
            items += page.items.filter { ids.insert($0.id).inserted }
            next = page.nextCursor == cursor ? nil : page.nextCursor
        } catch { if !Task.isCancelled, query == parameters { self.error = error.localizedDescription } }
    }
}
