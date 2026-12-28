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
            Label(L10n.ui("云端同步"), systemImage: "externaldrive.badge.icloud").font(.headline)
            if cloud.accountID == nil {
                Text(L10n.ui("登录后可将活动私密同步到自己的账号。"))
            } else if let status = cloud.activityState(for: record) {
                if status.hasConflict {
                    Text(L10n.ui("另一台设备更新了此活动。本机改动已保留。"))
                        .foregroundStyle(.secondary)
                } else if let id = UUID(uuidString: record.id), cloud.uploading.contains(id) {
                    ProgressView(L10n.ui("正在同步这次活动…"))
                } else if !cloud.isEnabled && !cloud.hasPublicationConsent(record) {
                    Text(L10n.ui("自动同步已暂停"))
                } else if status.isPending {
                    Text(L10n.ui("已保存到本机，等待同步。"))
                } else if status.serverRevision > 0 {
                    Text(L10n.ui("已同步 · 第 {1} 版", "\(status.serverRevision)"))
                }
                if let failure = status.failureDescription, !status.hasConflict {
                    Text(failure).foregroundStyle(.secondary)
                }
                if cloud.isEnabled {
                    Button(L10n.ui("立即同步"), systemImage: "arrow.trianglehead.clockwise.rotate.90", action: cloud.retry)
                        .disabled(cloud.isWorking)
                } else {
                    Button(L10n.ui("开启自动同步"), action: { confirmsEnrollment = true })
                }
            } else {
                Text(L10n.ui("这次活动保存在本机。"))
                Button(L10n.ui("同步这次活动"), systemImage: "icloud.and.arrow.up") {
                    confirmsEnrollment = true
                }
                .accessibilityIdentifier("hiking.sync.enroll")
            }
        }
        .font(.subheadline)
        .confirmationDialog(L10n.ui("同步这次活动？"), isPresented: $confirmsEnrollment, titleVisibility: .visible) {
            Button(L10n.ui("同步到当前账号")) { cloud.enroll(record) }
            Button(L10n.ui("取消"), role: .cancel) {}
        } message: {
            Text(L10n.ui("将轨迹、标记、评价和全部照片私密同步到当前登录账号。之后在此账号下开始并完成的活动也会自动同步。"))
        }
    }
}

struct HikingCloudSyncSettings: View {
    @ObservedObject var cloud: HikingActivityCloudSync
    @State private var confirmsEnable = false

    var body: some View {
        List {
            Section(L10n.ui("账号同步")) {
                if cloud.accountID == nil {
                    Label(L10n.ui("登录后可以开启同步及恢复。"), systemImage: "icloud")
                } else if cloud.isEnabled {
                    Label(L10n.ui("自动同步已开启"), systemImage: "checkmark.icloud")
                    Button(L10n.ui("立即同步并恢复"), systemImage: "arrow.clockwise.icloud", action: cloud.retry)
                        .disabled(cloud.isWorking)
                        .accessibilityIdentifier("hiking.sync.restore")
                    Button(L10n.ui("暂停自动同步"), action: cloud.disable)
                    if cloud.isWorking { ProgressView(L10n.ui("正在同步活动…")) }
                    if let message = cloud.message { Text(message).foregroundStyle(.secondary) }
                } else {
                    Button(L10n.ui("开启同步并恢复"), systemImage: "icloud.and.arrow.down") {
                        confirmsEnable = true
                    }
                    .accessibilityIdentifier("hiking.sync.enable")
                    if let message = cloud.message { Text(message).foregroundStyle(.secondary) }
                }
            }
            if cloud.accountID != nil {
                Section(L10n.ui("照片上传")) {
                    Toggle(L10n.ui("仅使用 Wi-Fi 上传照片"), isOn: Binding(get: { cloud.wifiOnly }, set: cloud.setWiFiOnly))
                }
            }
            if cloud.isEnabled && !cloud.restoreFailures.isEmpty {
                Section(L10n.ui("需要重新恢复的活动")) {
                    ForEach(cloud.restoreFailures) { failure in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.ui("活动 {1} · 第 {2} 版", "\(failure.id.uuidString.prefix(8))", "\(failure.revision)"))
                            Text(L10n.ui("{1} · 已尝试 {2} 次", "\(failure.reason)", "\(failure.attempts)"))
                                .font(.footnote).foregroundStyle(.secondary)
                            Button(L10n.ui("重试这条活动")) { cloud.retryRestore(failure.id) }
                                .disabled(cloud.isWorking)
                        }
                    }
                }
            }
            Section(L10n.ui("同步范围")) {
                Text(L10n.ui("开启后，新活动的照片拍摄保存后即开始私密上传。活动结束后自动同步轨迹、标记与评价。之前仅保存在本机的活动可在详情中单独加入同步。登录同一账号并开启同步后，已确认的活动会出现在本机记录。"))
                Text(L10n.ui("断网时仍可记录，待同步活动留在本机。网络恢复或重新打开 App 后继续。"))
            }.font(.subheadline).lineSpacing(4)
        }
        .navigationTitle(L10n.ui("徒步云同步"))
        .settingsSurface()
        .confirmationDialog(L10n.ui("开启当前账号的云同步？"), isPresented: $confirmsEnable, titleVisibility: .visible) {
            Button(L10n.ui("开启同步并恢复"), action: cloud.enable)
            Button(L10n.ui("取消"), role: .cancel) {}
        } message: {
            Text(L10n.ui("恢复此账号已备份的活动，拍照后自动上传，结束时同步活动。轨迹和照片仅在此账号内可访问。"))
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

struct HikingPhotoTransferSheet: View {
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
                    Text(L10n.ui("已上传 {1}/{2} 张", "\(progress.uploaded)", "\(progress.total)")).font(.headline)
                    ProgressView(value: Double(progress.uploaded), total: Double(max(1, progress.total)))
                        .accessibilityLabel(L10n.ui("已上传 {1} 张，共 {2} 张", "\(progress.uploaded)", "\(progress.total)"))
                } footer: {
                    Text(progress.isPending ? cloud.photoSummary(for: record) : L10n.ui("照片已全部上传"))
                }
                if !remaining.isEmpty {
                    Section(L10n.ui("剩余 {1} 张", "\(remaining.count)")) {
                        ForEach(remaining) { item in
                            HStack {
                                HikingWaypointThumbnail(url: item.file)
                                    .frame(width: 64, height: 64).clipShape(.rect(cornerRadius: 8))
                                if item.blocked {
                                    VStack(alignment: .leading) {
                                        Label(L10n.ui("原图不可用，请检查文件"), systemImage: "exclamationmark.circle")
                                        if item.sha256 != nil {
                                            Button(L10n.ui("重新关联原图")) {
                                                replacement = item
                                                showingPicker = true
                                            }
                                        }
                                    }
                                } else if progress.waitingForNetwork {
                                    Text(cloud.wifiOnly ? L10n.ui("等待 Wi-Fi") : L10n.ui("等待联网"))
                                } else if item.attempts > 0 {
                                    Text(L10n.ui("等待自动重试"))
                                } else if cloud.isUploadingPhoto(item.id) {
                                    Text(L10n.ui("正在上传"))
                                    Spacer()
                                    ProgressView()
                                } else { Text(L10n.ui("等待上传")) }
                            }
                        }
                    }
                }
            }
            .navigationTitle(L10n.ui("上传进度"))
            .photosPicker(isPresented: $showingPicker, selection: $chosen, matching: .images, preferredItemEncoding: .current)
            .task(id: chosen) {
                guard let chosen, let replacement else { return }
                defer { self.chosen = nil }
                do {
                    guard let data = try await chosen.loadTransferable(type: Data.self) else { throw HikingReviewError.unreadablePhoto }
                    try await cloud.restoreOriginal(replacement, data: data)
                } catch {
                    self.error = L10n.ui("请选择与原件完全相同的照片。如需换图，请取消发布并编辑原记录。")
                }
            }
            .alert(L10n.ui("未能重新关联"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button(L10n.ui("好")) { error = nil }
            } message: { Text(error ?? "") }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.ui("完成")) { dismiss() }
                }
            }
        }
    }
}
