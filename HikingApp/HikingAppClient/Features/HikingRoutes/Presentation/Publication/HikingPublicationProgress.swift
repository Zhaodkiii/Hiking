import SwiftUI

struct HikingPublicationProgress: View {
    let activityID: UUID
    let api: DestinationAPI
    @ObservedObject var cloud: HikingActivityCloudSync
    @ObservedObject var session: HikingRecordingSession
    @ObservedObject private var queue = HikingPublicationCoordinator.shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirming = false
    @State private var error: String?

    private var value: HikingPublicationIntent? {
        queue.intent(owner: api.accountID, activity: activityID.uuidString)
    }

    var body: some View {
        List {
            if let value {
                Section {
                    Text(value.title).font(.title3.bold())
                    if let record = session.records.first(where: { UUID(uuidString: $0.id) == activityID }),
                       value.phase == .waitingSync {
                        let p = cloud.photoProgress(for: record)
                        if p.total > 0 && p.uploaded < p.total {
                            Label(p.waitingForNetwork ? "等待联网" : p.failed > 0 ? "正在自动重试" : "正在上传照片",
                                  systemImage: p.waitingForNetwork ? "icloud.slash" : "icloud.and.arrow.up")
                            ProgressView(value: Double(p.uploaded), total: Double(p.total))
                            Text("本次记录已上传 \(p.uploaded)/\(p.total) 张照片")
                                .foregroundStyle(.secondary)
                        } else {
                            ProgressView("正在同步徒步记录")
                        }
                        HikingPhotoSyncStatus(cloud: cloud, record: record)
                    } else {
                        Label(value.status, systemImage: value.needsReview ? "exclamationmark.circle" : "clock")
                        if let p = value.job?.progress, p.publicPhotos > 0, p.readyPublicPhotos < p.publicPhotos {
                            ProgressView(value: Double(p.readyPublicPhotos), total: Double(p.publicPhotos))
                            Text("已准备 \(p.readyPublicPhotos)/\(p.publicPhotos) 张公开照片")
                        }
                    }
                    if let issue = value.issue { Text(issue).foregroundStyle(.secondary) }
                } footer: {
                    if value.phase == .cancelling {
                        Text("取消尚未确认，线路可能已发布。请保持联网。")
                    } else if value.needsReview || value.job?.state == "blocked" {
                        Text("本次线路尚未公开。请取消本次发布，检查原记录后重新预览。")
                    } else {
                        Text("可以离开此页面。联网且所有照片就绪后自动发布。")
                    }
                }
                if value.phase != .cancelling {
                    Button("取消发布", role: .destructive) { confirming = true }
                }
            }
            if let message = error ?? queue.storageError {
                Text(message).foregroundStyle(.red)
            }
        }
        .navigationTitle("发布进度")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭", systemImage: "xmark") { dismiss() }
            }
        }
        .onChange(of: value?.id) { _, new in if new == nil { dismiss() } }
        .confirmationDialog("取消这次发布？", isPresented: $confirming, titleVisibility: .visible) {
            Button("取消发布", role: .destructive) {
                guard let value else { return }
                do { try queue.cancel(value, api: api, cloud: cloud, session: session) }
                catch { self.error = "无法保存取消请求，请重试。" }
            }
            Button("继续发布", role: .cancel) {}
        } message: {
            Text("徒步记录和照片会保留，私密上传将继续。")
        }
    }
}
