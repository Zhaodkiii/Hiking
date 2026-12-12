import SwiftUI

struct HikingHistoryView: View {
    @ObservedObject var session: HikingRecordingSession
    @Environment(\.hikingActivityCloudSync) private var cloud
    let onOpenRecording: () -> Void

    var body: some View {
        Group {
            if let cloud {
                SyncedHistory(session: session, cloud: cloud, onOpenRecording: onOpenRecording)
            } else {
                HistoryList(session: session, onOpenRecording: onOpenRecording)
            }
        }
        .navigationTitle("本地徒步记录")
        .toolbar {
            NavigationLink {
                HikingGPXLibraryView(session: session, onOpenRecording: onOpenRecording)
            } label: {
                Label("GPX 文件", systemImage: "folder")
            }
        }
    }
}

private struct SyncedHistory: View {
    @ObservedObject var session: HikingRecordingSession
    @ObservedObject var cloud: HikingActivityCloudSync
    let onOpenRecording: () -> Void

    var body: some View {
        HistoryList(session: session, onOpenRecording: onOpenRecording,
                    states: try? session.store?.historySyncStates(owner: session.store?.cloudVisibilityOwner),
                    active: cloud.uploading, enabled: cloud.isEnabled)
    }
}

private struct HistoryList: View {
    @ObservedObject var session: HikingRecordingSession
    let onOpenRecording: () -> Void
    var states: [String: HikingActivitySyncState]? = [:]
    var active: Set<UUID> = []
    var enabled = false
    @State private var proposedDeletion: HikingSavedRecord?
    @State private var audit: HikingSavedRecord?

    private func status(_ record: HikingSavedRecord) -> String {
        guard let states else { return "同步状态暂不可用" }
        guard let state = states[record.id] else { return "仅本机" }
        if state.hasConflict { return "云端有变更，待核对" }
        if !enabled { return "同步已暂停" }
        if let id = UUID(uuidString: record.id), active.contains(id) { return "正在同步" }
        if state.lastError != nil { return state.exceedsCapacity ? "超出同步上限" : "同步失败" }
        if state.isPending { return "等待同步" }
        return state.serverRevision > 0 ? "已同步" : "仅本机"
    }

    var body: some View {
        List(session.records) { record in
            NavigationLink {
                HikingSavedActivityView(session: session, record: record, onOpenRecording: onOpenRecording)
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(record.activity).font(.headline)
                        Spacer()
                        Text(status(record)).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(record.startedAt.formatted(date: .abbreviated, time: .shortened))
                    Text("\(String(format: "%.2f", record.distanceMeters / 1000)) km · \(Duration.seconds(record.seconds).formatted(.time(pattern: .hourMinuteSecond)))")
                }.font(.subheadline)
            }
            .swipeActions(allowsFullSwipe: false) {
                Button("删除这次活动", systemImage: "trash", role: .destructive) { proposedDeletion = record }
                Button("统计核查") { audit = record }.tint(.blue)
            }
        }
        .overlay {
            if session.records.isEmpty {
                ContentUnavailableView("暂无徒步记录", systemImage: "figure.hiking",
                                       description: Text("结束活动后，记录会保存在这台设备上。"))
            }
        }
        .modifier(HikingActivityDeletion(session: session, proposed: $proposedDeletion))
        .sheet(item: $audit) { record in
            NavigationStack { HikingTrackAuditView(session: session, record: record) }
        }
    }
}

struct HikingActivityDeletion: ViewModifier {
    let session: HikingRecordingSession
    @Binding var proposed: HikingSavedRecord?
    var onDeleted: () -> Void = {}
    @State private var pendingDelete: Deletion?
    @State private var failure: String?

    private struct Deletion {
        let record: HikingSavedRecord
        let owner: Int64?
        let state: HikingActivitySyncState?
        let linked: Bool
    }

    private func deletion(for record: HikingSavedRecord) throws -> Deletion {
        guard let store = session.store, try store.records(matching: record.id).first != nil else {
            throw HikingOSSFileError.unavailable
        }
        let state = try store.syncActivityState(recordID: record.id)
        let linked = try store.deletionPropagates(recordID: record.id)
        return Deletion(record: record, owner: store.cloudVisibilityOwner, state: state, linked: linked)
    }

    private func confirm(_ request: Deletion) {
        do {
            let current = try deletion(for: request.record)
            guard current.owner == request.owner, current.linked == request.linked,
                  current.state?.ownerID == request.state?.ownerID,
                  current.state?.localRevision == request.state?.localRevision,
                  current.state?.serverRevision == request.state?.serverRevision else {
                failure = "账号或活动版本已变化，请重新确认删除范围。"
                return
            }
            if session.delete(request.record) {
                onDeleted()
            } else {
                failure = session.locationMessage ?? "请稍后再试。"
            }
        } catch { failure = error.localizedDescription }
    }

    func body(content: Content) -> some View {
        content.onChange(of: proposed?.id) {
            guard let record = proposed else { return }
            proposed = nil
            do { pendingDelete = try deletion(for: record) }
            catch { failure = error.localizedDescription }
        }
        .confirmationDialog("删除这次徒步记录？", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), titleVisibility: .visible, presenting: pendingDelete) { request in
            Button(request.linked ? "删除本机和云端活动" : "删除本机活动", role: .destructive) { confirm(request) }
            Button("取消", role: .cancel) {}
        } message: { request in
            Text(request.linked
                 ? "将删除本机和当前账号云端的轨迹、标记、评价及照片，并同步至其他设备。离线时，联网后执行云端删除。"
                 : "将移除本机的活动、轨迹、标记、评价及照片。尚未备份的内容将无法恢复。")
        }
        .alert("删除失败", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) { Button("好") {} } message: { Text(failure ?? "") }
    }
}
