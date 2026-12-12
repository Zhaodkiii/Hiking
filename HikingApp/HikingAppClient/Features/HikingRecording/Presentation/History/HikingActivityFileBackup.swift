import SwiftUI

struct HikingOSSContext {
    let accountID: Int64
    let files: HikingOSSFiles
    let api: HikingOSSBackend
    let sourceAccount: () throws -> Int64
}

private struct HikingActivityCloudSyncKey: EnvironmentKey {
    static let defaultValue: HikingActivityCloudSync? = nil
}

extension EnvironmentValues {
    var hikingActivityCloudSync: HikingActivityCloudSync? {
        get { self[HikingActivityCloudSyncKey.self] }
        set { self[HikingActivityCloudSyncKey.self] = newValue }
    }
}

struct HikingActivityFileBackup: View {
    @Environment(\.hikingActivityCloudSync) private var cloud
    let record: HikingSavedRecord

    var body: some View {
        if let cloud {
            HikingActivitySyncControls(cloud: cloud, record: record)
        }
    }
}

private struct HikingActivitySyncControls: View {
    @ObservedObject var cloud: HikingActivityCloudSync
    let record: HikingSavedRecord
    @State private var confirmsEnrollment = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("云端同步", systemImage: "externaldrive.badge.icloud").font(.headline)
            if cloud.accountID == nil {
                Text("登录后可将活动私密同步到自己的账号。")
            } else if let status = cloud.activityState(for: record) {
                if status.hasConflict {
                    Text("另一台设备更新了此活动。本机改动已保留。")
                        .foregroundStyle(.secondary)
                } else if let id = UUID(uuidString: record.id), cloud.uploading.contains(id) {
                    ProgressView("正在同步这次活动…")
                } else if !cloud.isEnabled {
                    Text("自动同步已暂停")
                } else if status.isPending {
                    Text("已保存到本机，等待同步。")
                } else if status.serverRevision > 0 {
                    Text("已同步 · 第 \(status.serverRevision) 版")
                }
                if let failure = status.failureDescription, !status.hasConflict {
                    Text(failure).foregroundStyle(.secondary)
                }
                if cloud.isEnabled {
                    Button("立即同步", systemImage: "arrow.trianglehead.clockwise.rotate.90", action: cloud.retry)
                        .disabled(cloud.isWorking)
                } else {
                    Button("开启自动同步", action: { confirmsEnrollment = true })
                }
            } else {
                Text("这次活动保存在本机。")
                Button("同步这次活动", systemImage: "icloud.and.arrow.up") {
                    confirmsEnrollment = true
                }
                .accessibilityIdentifier("hiking.sync.enroll")
            }
        }
        .font(.subheadline)
        .confirmationDialog("同步这次活动？", isPresented: $confirmsEnrollment, titleVisibility: .visible) {
            Button("同步到当前账号") { cloud.enroll(record) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将轨迹、标记、评价和所选照片私密同步到当前登录账号。之后在此账号下开始并完成的活动也会自动同步。")
        }
    }
}

struct HikingCloudSyncSettings: View {
    @ObservedObject var cloud: HikingActivityCloudSync
    @State private var confirmsEnable = false

    var body: some View {
        List {
            Section("账号同步") {
                if cloud.accountID == nil {
                    Text("登录后可以开启同步及恢复。")
                } else if cloud.isEnabled {
                    Label("自动同步已开启", systemImage: "checkmark.icloud")
                    Button("立即同步并恢复", systemImage: "arrow.clockwise.icloud", action: cloud.retry)
                        .disabled(cloud.isWorking)
                        .accessibilityIdentifier("hiking.sync.restore")
                    Button("暂停自动同步", action: cloud.disable)
                    if cloud.isWorking { ProgressView("正在同步活动…") }
                    if let message = cloud.message { Text(message).foregroundStyle(.secondary) }
                } else {
                    Button("开启同步并恢复", systemImage: "icloud.and.arrow.down") {
                        confirmsEnable = true
                    }
                    .accessibilityIdentifier("hiking.sync.enable")
                    if let message = cloud.message { Text(message).foregroundStyle(.secondary) }
                }
            }
            if cloud.isEnabled && !cloud.restoreFailures.isEmpty {
                Section("需要重新恢复的活动") {
                    ForEach(cloud.restoreFailures) { failure in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("活动 \(failure.id.uuidString.prefix(8)) · 第 \(failure.revision) 版")
                            Text("\(failure.reason) · 已尝试 \(failure.attempts) 次")
                                .font(.footnote).foregroundStyle(.secondary)
                            Button("重试这条活动") { cloud.retryRestore(failure.id) }
                                .disabled(cloud.isWorking)
                        }
                    }
                }
            }
            Section("同步范围") {
                Text("在当前账号下开始并完成的活动会自动同步，包含轨迹、标记、评价与所选照片。之前仅保存在本机的活动可在详情中单独加入同步。登录同一账号并开启同步后，已确认的活动会出现在本机记录。")
                Text("断网时仍可记录，待同步活动留在本机。网络恢复或重新打开 App 后继续。")
            }
        }
        .navigationTitle("徒步云同步")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("开启当前账号的云同步？", isPresented: $confirmsEnable, titleVisibility: .visible) {
            Button("开启同步并恢复", action: cloud.enable)
            Button("取消", role: .cancel) {}
        } message: {
            Text("恢复此账号已备份的活动，并自动保存以后完成的活动。轨迹和照片仅在此账号内可访问。")
        }
    }
}
