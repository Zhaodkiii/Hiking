import SwiftUI
import PhotosUI

/// The same activity can be resumed on a device with no original files.
/// A server count must never be replaced by a smaller local count.
struct HikingInlineProgress {
    let label: String
    let symbol: String
    let completed: Int
    let total: Int
    let preparing: Bool
    let needsAction: Bool

    init(intent: HikingPublicationIntent, photos: HikingPhotoProgress, wifiOnly: Bool, retrying: Bool) {
        let job = intent.job
        let media = job?.state == "waiting_media"
        let current = job?.progress
        preparing = media
        total = media ? current?.publicPhotos ?? 0 : max(current?.total ?? 0, photos.total)
        completed = min(total, media ? current?.readyPublicPhotos ?? 0 : max(current?.uploaded ?? 0, photos.uploaded))
        needsAction = intent.needsReview || job?.state == "blocked" || intent.phase == .publishedBeforeCancel
        if needsAction || intent.phase == .cancelling || intent.phase == .uncertain {
            label = intent.status
            symbol = needsAction ? "exclamationmark.circle" : "clock"
        } else if job?.processingDelayed == true {
            label = intent.status
            symbol = "clock"
        } else if !media && photos.failed > 0 && completed < total {
            label = "有 \(photos.failed) 张照片需要处理"
            symbol = "exclamationmark.triangle"
        } else if media {
            label = "正在准备照片"
            symbol = "photo.stack"
        } else if photos.waitingForNetwork && (job == nil || completed < total) {
            label = wifiOnly ? "等待 Wi-Fi" : "等待联网"
            symbol = "wifi.slash"
        } else if completed < total {
            label = retrying ? "自动补传中" : photos.total > 0 ? "正在上传" : "等待原设备上传"
            symbol = "icloud.and.arrow.up"
        } else if job?.state == "waiting_source" {
            label = "正在确认线路"
            symbol = "clock"
        } else {
            label = intent.phase == .waitingSync ? "正在同步轨迹" : intent.status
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
                    Button("取消发布") { cancel = true }.frame(minHeight: 44)
                }
            }
            if state.needsAction {
                if let issue = intent.issue { Text(issue).font(.footnote).foregroundStyle(.secondary) }
                if intent.needsDestination == true {
                    Button("选择所属地点") { choosePlace = true }.buttonStyle(.borderedProminent)
                } else {
                    Button(intent.phase == .publishedBeforeCancel ? "查看公开结果" : "查看并处理", action: open)
                        .buttonStyle(.borderedProminent)
                }
            } else if intent.phase == .cancelling {
                Text("请保持联网，正在确认取消结果。").font(.footnote)
            } else {
                if state.total > 0 && state.completed < state.total {
                    ProgressView(value: Double(state.completed), total: Double(state.total))
                    Text("\(state.preparing ? "已准备" : "已上传") \(state.completed)/\(state.total) 张").monospacedDigit()
                }
                if let item = items.first(where: { $0.blocked }), !state.preparing && state.completed < state.total {
                    Button {
                        if item.sha256 != nil { replacement = item; picking = true }
                        else { transfers = true }
                    } label: {
                        Text(item.sha256 == nil ? "查看异常照片" : "重新关联原图").frame(maxWidth: .infinity)
                    }.buttonStyle(.glassProminent).controlSize(.large)
                } else {
                    Text(intent.previous == nil ? "可以离开，全部就绪后自动公开。" : "可以离开，新版完成前原版仍可查看。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
        }
        .onAppear { HikingPublicationCoordinator.shared.showProgress(intent.activityID, visible: true) }
        .onDisappear { HikingPublicationCoordinator.shared.showProgress(intent.activityID, visible: false) }
        .sheet(isPresented: $choosePlace) {
            HikingActivityDestinationPicker(segments: [], current: nil, forPublication: true) { selection in
                try HikingPublicationCoordinator.shared.selectDestination(selection, for: intent, api: api,
                                                                         cloud: cloud, session: session)
            }
        }
        .sheet(isPresented: $transfers) { HikingPhotoTransferSheet(cloud: cloud, record: record) }
        .confirmationDialog("取消这次发布？", isPresented: $cancel, titleVisibility: .visible) {
            Button("取消发布", role: .destructive) {
                do { try HikingPublicationCoordinator.shared.cancel(intent, api: api, cloud: cloud, session: session) }
                catch { self.error = "无法保存取消请求，请重试。" }
            }
            Button("继续发布", role: .cancel) {}
        } message: { Text("保留徒步记录和照片，已授权的私密同步继续。") }
        .photosPicker(isPresented: $picking, selection: $selection, matching: .images, preferredItemEncoding: .current)
        .task(id: selection) {
            guard let selection, let replacement else { return }
            defer { self.selection = nil; self.replacement = nil }
            do {
                guard let data = try await selection.loadTransferable(type: Data.self),
                      cloud.accountID == intent.account else { throw HikingReviewError.unreadablePhoto }
                try await cloud.restoreOriginal(replacement, data: data)
                error = nil
            } catch { self.error = "请重新选择与原件完全相同的照片。" }
        }
    }
}
