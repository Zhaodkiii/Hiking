import SwiftUI
import PhotosUI

struct HikingInlineProgress {
    let label: String
    let symbol: String
    let completed: Int
    let total: Int
    let preparing: Bool
    let needsAction: Bool

    init(intent: HikingPublicationIntent, photos: HikingPhotoProgress, wifiOnly: Bool, retrying: Bool) {
        preparing = intent.phase == .prepared
        total = preparing ? intent.fileCount : photos.total
        completed = min(total, preparing ? intent.uploadedFiles : photos.uploaded)
        needsAction = intent.needsReview || intent.phase == .publishedBeforeCancel
        if needsAction || intent.phase == .cancelling || intent.phase == .uncertain {
            label = intent.status
            symbol = needsAction ? "exclamationmark.circle" : "clock"
        } else if preparing {
            label = intent.status
            symbol = "photo.stack"
        } else if photos.failed > 0 && completed < total {
            label = L10n.ui("有 {1} 张照片需要处理", "\(photos.failed)")
            symbol = "exclamationmark.triangle"
        } else if photos.waitingForNetwork {
            label = wifiOnly ? L10n.ui("等待 Wi-Fi") : L10n.ui("等待联网")
            symbol = "wifi.slash"
        } else if completed < total {
            label = retrying ? L10n.ui("自动补传中") : photos.total > 0 ? L10n.ui("正在上传") : L10n.ui("等待原设备上传")
            symbol = "icloud.and.arrow.up"
        } else {
            label = intent.phase == .waitingSync ? L10n.ui("正在同步轨迹") : intent.status
            symbol = "clock"
        }
    }
}

struct HikingInlinePublication: View {
    @ObservedObject var cloud: HikingActivityCloudSync
    let session: HikingRecordingSession
    let record: HikingSavedRecord
    let api: DestinationAPI
    let intent: HikingPublicationIntent
    let open: () -> Void
    @State private var cancel = false
    @State private var transfers = false
    @State private var choosePlace = false
    @State private var replacement: HikingPhotoTransfer?
    @State private var picking = false
    @State private var selection: PhotosPickerItem?
    @State private var error: String?

    var body: some View {
        let photos = cloud.photoProgress(for: record)
        let items = cloud.photoItems(for: record).filter { $0.remoteID == nil }
        let state = HikingInlineProgress(intent: intent, photos: photos, wifiOnly: cloud.wifiOnly,
                                         retrying: items.contains { $0.attempts > 0 })
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Button {
                    if intent.needsDestination == true { choosePlace = true }
                    else if state.needsAction || state.preparing || items.isEmpty { open() }
                    else { transfers = true }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: state.symbol)
                            .foregroundStyle(state.needsAction || photos.failed > 0 || photos.waitingForNetwork ? Color.orange : .blue)
                        Text(state.label).font(.headline)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 44)
                }.buttonStyle(.plain).accessibilityIdentifier("hiking.publication.progress")
                Spacer()
                if intent.phase != .cancelling && intent.phase != .publishedBeforeCancel {
                    Button(L10n.ui("取消发布")) { cancel = true }.frame(minHeight: 44)
                }
            }
            if state.needsAction {
                if let issue = intent.issue { Text(issue).font(.footnote).foregroundStyle(.secondary) }
                if intent.needsDestination == true {
                    Button(L10n.ui("选择所属地点")) { choosePlace = true }.buttonStyle(.borderedProminent)
                } else {
                    Button(intent.phase == .publishedBeforeCancel ? L10n.ui("查看公开结果") : L10n.ui("查看并处理"), action: open)
                        .buttonStyle(.borderedProminent)
                }
            } else if intent.phase == .cancelling {
                Text(L10n.ui("请保持联网，正在确认取消结果。")).font(.footnote)
            } else {
                if state.total > 0 && state.completed < state.total {
                    ProgressView(value: Double(state.completed), total: Double(state.total))
                    Text(L10n.ui("{1} {2}/{3} 张", "\(state.preparing ? L10n.ui("已准备") : L10n.ui("已上传"))", "\(state.completed)", "\(state.total)")).monospacedDigit()
                }
                if let item = items.first(where: { $0.blocked }), !state.preparing && state.completed < state.total {
                    Button {
                        if item.sha256 != nil { replacement = item; picking = true }
                        else { transfers = true }
                    } label: {
                        Text(item.sha256 == nil ? L10n.ui("查看异常照片") : L10n.ui("重新关联原图")).frame(maxWidth: .infinity)
                    }.buttonStyle(.glassProminent).controlSize(.large)
                } else {
                    Text(intent.previous == nil ? L10n.ui("可以离开，全部就绪后自动公开。") : L10n.ui("可以离开，新版完成前原版仍可查看。"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
        }
        .sheet(isPresented: $choosePlace) {
            HikingActivityDestinationPicker(segments: [], current: nil, forPublication: true) { selection in
                try HikingPublicationCoordinator.shared.selectDestination(selection, for: intent, api: api,
                                                                         cloud: cloud, session: session)
            }
        }
        .sheet(isPresented: $transfers) { HikingPhotoTransferSheet(cloud: cloud, record: record) }
        .confirmationDialog(L10n.ui("取消这次发布？"), isPresented: $cancel, titleVisibility: .visible) {
            Button(L10n.ui("取消发布"), role: .destructive) {
                do { try HikingPublicationCoordinator.shared.cancel(intent, api: api, cloud: cloud, session: session) }
                catch { self.error = L10n.ui("无法保存取消请求，请重试。") }
            }
            Button(L10n.ui("继续发布"), role: .cancel) {}
        } message: { Text(L10n.ui("保留徒步记录和照片，已授权的私密同步继续。")) }
        .photosPicker(isPresented: $picking, selection: $selection, matching: .images, preferredItemEncoding: .current)
        .task(id: selection) {
            guard let selection, let replacement else { return }
            defer { self.selection = nil; self.replacement = nil }
            do {
                guard let data = try await selection.loadTransferable(type: Data.self),
                      cloud.accountID == intent.account else { throw HikingReviewError.unreadablePhoto }
                try await cloud.restoreOriginal(replacement, data: data)
                error = nil
            } catch { self.error = L10n.ui("请重新选择与原件完全相同的照片。") }
        }
    }
}
