import SwiftUI
import PhotosUI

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
                } else if !cloud.isEnabled && !cloud.hasPublicationConsent(record) {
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
            Text("将轨迹、标记、评价和全部照片私密同步到当前登录账号。之后在此账号下开始并完成的活动也会自动同步。")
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
            if cloud.accountID != nil {
                Section("照片上传") {
                    Toggle("仅使用 Wi-Fi 上传照片", isOn: Binding(get: { cloud.wifiOnly }, set: cloud.setWiFiOnly))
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
                Text("开启后，新活动的照片拍摄保存后即开始私密上传。活动结束后自动同步轨迹、标记与评价。之前仅保存在本机的活动可在详情中单独加入同步。登录同一账号并开启同步后，已确认的活动会出现在本机记录。")
                Text("断网时仍可记录，待同步活动留在本机。网络恢复或重新打开 App 后继续。")
            }
        }
        .navigationTitle("徒步云同步")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("开启当前账号的云同步？", isPresented: $confirmsEnable, titleVisibility: .visible) {
            Button("开启同步并恢复", action: cloud.enable)
            Button("取消", role: .cancel) {}
        } message: {
            Text("恢复此账号已备份的活动，拍照后自动上传，结束时同步活动。轨迹和照片仅在此账号内可访问。")
        }
    }
}

struct HikingPhotoSyncStatus: View {
    @ObservedObject var cloud: HikingActivityCloudSync
    let record: HikingSavedRecord
    @State private var showsProgress = false

    var body: some View {
        let progress = cloud.photoProgress(for: record)
        Group {
            if progress.isPending, cloud.activityState(for: record) != nil {
                Button {
                    showsProgress = true
                } label: {
                    HStack {
                        Label(cloud.photoSummary(for: record), systemImage: progress.failed > 0
                              ? "exclamationmark.icloud" : "icloud.and.arrow.up")
                        Spacer()
                        Text("\(progress.uploaded)/\(progress.total)").monospacedDigit()
                        Image(systemName: "chevron.right").font(.caption)
                    }.frame(minHeight: 44)
                }.accessibilityIdentifier("hiking.photos.progress")
            }
        }.sheet(isPresented: $showsProgress) {
            HikingPhotoTransferSheet(cloud: cloud, record: record)
        }
    }
}

private struct HikingPhotoTransferSheet: View {
    @ObservedObject var cloud: HikingActivityCloudSync
    let record: HikingSavedRecord
    @Environment(\.dismiss) private var dismiss
    @State private var replacement: HikingPhotoTransfer?
    @State private var chosen: PhotosPickerItem?
    @State private var showingPicker = false
    @State private var error: String?

    var body: some View {
        let progress = cloud.photoProgress(for: record)
        let remaining = cloud.photoItems(for: record).filter { $0.remoteID == nil }
        NavigationStack {
            List {
                Section {
                    Text("已上传 \(progress.uploaded)/\(progress.total) 张").font(.headline)
                    ProgressView(value: Double(progress.uploaded), total: Double(max(1, progress.total)))
                        .accessibilityLabel("已上传 \(progress.uploaded) 张，共 \(progress.total) 张")
                } footer: {
                    Text(progress.isPending ? cloud.photoSummary(for: record) : "照片已全部上传")
                }
                if !remaining.isEmpty {
                    Section("剩余 \(remaining.count) 张") {
                        ForEach(remaining) { item in
                            HStack {
                                HikingWaypointThumbnail(url: item.file)
                                    .frame(width: 64, height: 64).clipShape(.rect(cornerRadius: 8))
                                if item.blocked {
                                    VStack(alignment: .leading) {
                                        Label("原图不可用，请检查文件", systemImage: "exclamationmark.circle")
                                        if item.sha256 != nil {
                                            Button("重新关联原图") {
                                                replacement = item
                                                showingPicker = true
                                            }
                                        }
                                    }
                                } else if progress.waitingForNetwork {
                                    Text(cloud.wifiOnly ? "等待 Wi-Fi" : "等待联网")
                                } else if item.attempts > 0 {
                                    Text("等待自动重试")
                                } else if cloud.isUploadingPhoto(item.id) {
                                    Text("正在上传")
                                    Spacer()
                                    ProgressView()
                                } else { Text("等待上传") }
                            }
                        }
                    }
                }
            }
            .navigationTitle("上传进度")
            .photosPicker(isPresented: $showingPicker, selection: $chosen, matching: .images, preferredItemEncoding: .current)
            .task(id: chosen) {
                guard let chosen, let replacement else { return }
                defer { self.chosen = nil }
                do {
                    guard let data = try await chosen.loadTransferable(type: Data.self) else { throw HikingReviewError.unreadablePhoto }
                    try await cloud.restoreOriginal(replacement, data: data)
                } catch {
                    self.error = "请选择与原件完全相同的照片。如需换图，请取消发布并编辑原记录。"
                }
            }
            .alert("未能重新关联", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好") { error = nil }
            } message: { Text(error ?? "") }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
