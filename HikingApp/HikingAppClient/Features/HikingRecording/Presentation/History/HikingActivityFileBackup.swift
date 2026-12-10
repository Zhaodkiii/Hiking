import SwiftUI

struct HikingOSSContext {
    let accountID: Int64
    let files: HikingOSSFiles
}

private struct HikingOSSContextKey: EnvironmentKey {
    static let defaultValue: HikingOSSContext? = nil
}

extension EnvironmentValues {
    var hikingOSSContext: HikingOSSContext? {
        get { self[HikingOSSContextKey.self] }
        set { self[HikingOSSContextKey.self] = newValue }
    }
}

struct HikingActivityFileBackup: View {
    @Environment(\.hikingOSSContext) private var context
    let record: HikingSavedRecord
    let store: HikingTrackStore?
    @State private var job: Task<Void, Never>?
    @State private var operationID: UUID?
    @State private var message: String?
    @State private var failed = false
    @State private var confirmBackup = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("文件备份", systemImage: "externaldrive.badge.icloud").font(.headline)
            if let context, let activityID = UUID(uuidString: record.id) {
                Text("手动备份首次选择时的轨迹和原图。已备份的文件可以重新下载并校验。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button(context.files.hasFrozenUpload(activityID: activityID) ? "继续或核对备份" : "备份轨迹和照片",
                       systemImage: "icloud.and.arrow.up") {
                    if context.files.hasFrozenUpload(activityID: activityID) {
                        start(context, activityID: activityID, upload: true)
                    } else {
                        confirmBackup = true
                    }
                }
                .disabled(job != nil)
                Button("下载并校验备份", systemImage: "icloud.and.arrow.down") {
                    start(context, activityID: activityID, upload: false)
                }
                .disabled(job != nil)
                if job != nil { ProgressView("正在传输文件…") }
                if let message { Text(message).font(.footnote).foregroundStyle(failed ? Color.red : Color.secondary) }
            } else {
                Text("登录后可将这次活动的轨迹和照片备份到你的账号。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .confirmationDialog("备份这次活动的文件？", isPresented: $confirmBackup, titleVisibility: .visible) {
            Button("备份到当前账号") {
                if let context, let activityID = UUID(uuidString: record.id) {
                    start(context, activityID: activityID, upload: true)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将保存轨迹位置和照片原件的私密副本。首次选择的文件保留在本机队列，断网后可以继续上传。")
        }
        .onChange(of: context?.accountID) {
            cancel()
        }
        .onDisappear(perform: cancel)
    }

    private func start(_ context: HikingOSSContext, activityID: UUID, upload: Bool) {
        guard job == nil else { return }
        message = nil
        failed = false
        let id = UUID()
        operationID = id
        job = Task {
            defer {
                if operationID == id {
                    job = nil
                    operationID = nil
                }
            }
            do {
                let count: Int
                if upload {
                    count = try await uploadFiles(context, activityID: activityID)
                } else {
                    count = try await context.files.download(activityID: activityID, accountID: context.accountID).count
                }
                try Task.checkCancellation()
                guard operationID == id else { return }
                message = count == 0 ? "此活动暂无云端文件。"
                    : upload ? "已确认 \(count) 个文件备份到当前账号。"
                    : "已下载并校验 \(count) 个文件。"
            } catch is CancellationError {
                return
            } catch {
                guard operationID == id else { return }
                message = error.localizedDescription
                failed = true
            }
        }
    }

    private func uploadFiles(_ context: HikingOSSContext, activityID: UUID) async throws -> Int {
        let trackURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json.gz")
        defer { try? FileManager.default.removeItem(at: trackURL) }
        let sources: [HikingOSSFiles.Source]
        if context.files.hasFrozenUpload(activityID: activityID) {
            sources = []
        } else {
            guard let store else { throw HikingOSSFileError.unavailable }
            sources = try store.backupSources(recordID: record.id, trackURL: trackURL)
        }
        return try await context.files.upload(activityID: activityID, accountID: context.accountID, sources: sources).count
    }

    private func cancel() {
        job?.cancel()
        job = nil
        operationID = nil
        message = nil
        failed = false
    }
}
