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
        #if DEBUG
        .modifier(DebugHikeControls())
        #endif
        .navigationTitle("本地徒步记录")
        .toolbar {
            NavigationLink {
                HikingGPXLibraryView(session: session, onOpenRecording: onOpenRecording)
            } label: {
                Label("我的线路", systemImage: "folder")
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

    private var hasTestRecord: Bool {
        #if DEBUG
        HikingDebugImport.shared.session?.records.first != nil
        #else
        false
        #endif
    }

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
            if session.records.isEmpty && !hasTestRecord {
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
            if current.linked, let account = current.state?.ownerID,
               account == current.owner, let activity = UUID(uuidString: request.record.id) {
                do {
                    try HikingPublicationCoordinator.shared.cancelForActivityDeletion(account: account, activityID: activity)
                } catch {
                    failure = "无法保存取消发布请求，活动仍保留在本机。请重试。"
                    return
                }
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
                 ? "将删除本机和云端的活动并请求取消待发布任务。离线时，联网后才会生效，期间线路可能发布。已公开的线路仍会保留，需单独下架。"
                 : "将移除本机的活动、轨迹、标记、评价及照片。尚未备份的内容将无法恢复。已公开的线路仍会保留。")
        }
        .alert("删除失败", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) { Button("好") {} } message: { Text(failure ?? "") }
    }
}

#if DEBUG
import UniformTypeIdentifiers

private struct DebugHikeControls: ViewModifier {
    private let importer = HikingDebugImport.shared
    @State private var picking = false
    @State private var showing = false
    @State private var failure: String?

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("导入测试行程", systemImage: "folder.badge.plus") { picking = true }
                        if importer.session != nil {
                            Button("清空测试记录", systemImage: "trash", role: .destructive) {
                                do { try importer.clear() } catch { failure = error.localizedDescription }
                            }
                        }
                    } label: { Label("调试徒步记录", systemImage: "hammer") }
                    .disabled(importer.busy)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if importer.busy {
                    ProgressView("正在导入测试行程…").padding()
                } else if let record = importer.session?.records.first {
                    Button { showing = true } label: {
                        HStack {
                            Label("测试记录", systemImage: "hammer")
                            Spacer()
                            Text(String(format: "%.2f km", record.distanceMeters / 1000))
                            Text(Duration.seconds(record.seconds).formatted(.time(pattern: .hourMinuteSecond)))
                            Image(systemName: "chevron.right")
                        }.font(.subheadline).padding().background(.bar)
                    }
                }
            }
            .navigationDestination(isPresented: $showing) {
                if let session = importer.session, let record = session.records.first {
                    HikingSavedActivityView(session: session, record: record, onOpenRecording: { showing = false },
                                            onDeleted: { showing = false; try? importer.clear() }, localPreview: true)
                        .environment(\.hikingActivityCloudSync, nil)
                        .environment(\.destinationAPI, nil)
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: ["gpx", "kml", "kmz"].compactMap {
                UTType(filenameExtension: $0)
            }) { result in
                Task {
                    do {
                        try await importer.replace(with: result.get())
                        showing = true
                    } catch CocoaError.userCancelled { }
                    catch { failure = error.localizedDescription }
                }
            }
            .alert("测试记录操作失败", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("知道了") { failure = nil }
            } message: { Text(failure ?? "") }
    }
}
#endif
