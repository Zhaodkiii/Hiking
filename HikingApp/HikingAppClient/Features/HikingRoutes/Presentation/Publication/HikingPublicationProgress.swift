import SwiftUI

struct HikingPublicationProgress: View {
    let activityID: UUID
    let api: DestinationAPI
    @ObservedObject var cloud: HikingActivityCloudSync
    @ObservedObject var session: HikingRecordingSession
    var reopen: (() -> Void)? = nil
    @State private var requestedReview = false
    @State private var showReviewPrompt = false
    @State private var comparison: HikingRoutePublicationPreview?
    @ObservedObject private var queue = HikingPublicationCoordinator.shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirming = false
    @State private var error: String?
    @State private var confirmWithdraw = false
    @State private var withdrawing = false
    @State private var withdrawalKey = UUID()

    private var value: HikingPublicationIntent? {
        queue.intent(owner: api.accountID, activity: activityID.uuidString)
    }

    var body: some View {
        List {
            if let value, value.phase == .publishedBeforeCancel, let result = value.job?.result {
                Section {
                    Label(value.status, systemImage: "exclamationmark.triangle")
                    Text("「\(value.title)」第 \(result.versionNo) 版已在取消请求到达前发布。你可以立即下架。")
                    Button("下架线路", role: .destructive) { confirmWithdraw = true }
                    Button("保留公开线路") {
                        do { try queue.acknowledgePublication(value, account: api.accountID) }
                        catch { self.error = "无法更新本机发布状态。" }
                    }
                }
                .disabled(withdrawing)
                .confirmationDialog("下架这条线路？", isPresented: $confirmWithdraw, titleVisibility: .visible) {
                    Button("确认下架", role: .destructive) {
                        Task { await withdraw(value, result: result) }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("将停止公开浏览和新下载，已下载的副本和你的原始活动会保留。")
                }
            } else if let value {
                Section {
                    Text(value.title).font(.title3.bold())
                    if let previous = value.previous, !previous.withdrawn {
                        Label("正在准备新版，当前公开版本仍可查看。", systemImage: "square.stack")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if let record = session.records.first(where: { UUID(uuidString: $0.id) == activityID }),
                       value.phase == .waitingSync {
                        let p = cloud.photoProgress(for: record)
                        if p.total > 0 && p.uploaded < p.total {
                            Label(cloud.photoSummary(for: record),
                                  systemImage: p.waitingForNetwork ? "icloud.slash" : "icloud.and.arrow.up")
                            uploadProgress(p.uploaded, total: p.total)
                            Text("本次记录已上传 \(p.uploaded)/\(p.total) 张照片")
                                .foregroundStyle(.secondary)
                        } else {
                            if p.waitingForNetwork {
                                Label(cloud.wifiOnly ? "等待 Wi-Fi" : "已保存在本机，等待联网", systemImage: "icloud.slash")
                            } else {
                                Label("正在同步徒步记录", systemImage: "arrow.triangle.2.circlepath.icloud")
                            }
                            if p.total > 0 {
                                Text("本次记录已上传 \(p.uploaded)/\(p.total) 张照片")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        HikingPhotoSyncStatus(cloud: cloud, record: record)
                    } else {
                        Label(value.status, systemImage: value.needsReview ? "exclamationmark.circle" : "clock")
                        if let job = value.job, job.state == "waiting_source" {
                            let progress = job.progress
                            if progress.uploaded < progress.total {
                                uploadProgress(progress.uploaded, total: progress.total)
                                Text("服务器已收到 \(progress.uploaded)/\(progress.total) 张照片")
                                    .foregroundStyle(.secondary)
                                if let record = session.records.first(where: { UUID(uuidString: $0.id) == activityID }) {
                                    HikingPhotoSyncStatus(cloud: cloud, record: record)
                                } else {
                                    Text("还需原设备继续上传剩余照片。").foregroundStyle(.secondary)
                                }
                            } else if progress.total > 0 {
                                Text("全部 \(progress.total) 张照片已上传").foregroundStyle(.secondary)
                            }
                        } else if let p = value.job?.progress, p.publicPhotos > 0, p.readyPublicPhotos < p.publicPhotos {
                            ProgressView(value: Double(p.readyPublicPhotos), total: Double(p.publicPhotos))
                            Text("已准备 \(p.readyPublicPhotos)/\(p.publicPhotos) 张公开照片")
                        }
                    }
                    if let failure = value.job?.error {
                        if failure.code == "FILE_VERIFICATION_FAILED" {
                            Label("有照片校验失败，线路尚未公开。请在原设备补传相同原图。", systemImage: "photo.badge.exclamationmark")
                        }
                        if let requestID = failure.requestId {
                            Text("诊断编号 \(requestID)").font(.footnote).foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    if let issue = value.issue { Text(issue).foregroundStyle(.secondary) }
                } footer: {
                    if value.phase == .cancelling {
                        Text("取消尚未确认，线路可能已发布。请保持联网。")
                    } else if value.phase == .waitingSync {
                        Text("发布请求已保存在本机，联网后自动提交。全部照片就绪后才会公开。")
                    } else if value.needsReview || value.job?.state == "blocked" {
                        Text("本次线路尚未公开。请取消本次发布，检查原记录后重新预览。")
                    } else {
                        Text(value.job?.processingDelayed == true
                             ? "可以离开此页面，服务器处理完成后自动公开，无需重新提交。"
                             : "可以离开此页面。联网且所有照片就绪后自动发布。")
                    }
                }
                if value.needsReview, value.phase != .cancelling {
                    Section("核对变更") {
                        if let comparison, let approved = value.scope {
                            PublicationMap(lines: comparison.geometry.lines, points: comparison.waypoints, interactive: true)
                                .frame(height: 200)
                                .accessibilityLabel("按原隐藏范围重新计算的本机轨迹")
                            Text(approved.changes(to: HikingPublicationScope(comparison)))
                            Text("仅供核对。重新预览后请再次确认公开范围。")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else {
                            Text("暂时无法比较新旧范围，请核对最新记录、地点及隐私设置。")
                        }
                        if reopen != nil {
                            Button("重新预览", systemImage: "map") { showReviewPrompt = true }
                        }
                    }
                    .task(id: value.key) { compare(value) }
                    .confirmationDialog("取消旧请求并重新预览？", isPresented: $showReviewPrompt,
                                        titleVisibility: .visible) {
                        Button("取消旧请求并重新预览") {
                            do {
                                try queue.cancel(value, api: api, cloud: cloud, session: session)
                                requestedReview = true
                                reopen?()
                            } catch { self.error = "无法保存取消请求，请重试。" }
                        }
                        Button("返回", role: .cancel) {}
                    } message: {
                        Text("待取消确认后打开新预览。没有再次确认前，不会公开新内容。")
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
        .onAppear {
            queue.showProgress(activityID, visible: true)
            queue.wake(api: api, cloud: cloud, session: session)
        }
        .onDisappear { queue.showProgress(activityID, visible: false) }
        .onChange(of: value?.id) { _, new in if new == nil && !requestedReview { dismiss() } }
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

    private func compare(_ intent: HikingPublicationIntent) {
        comparison = nil
        guard let input = intent.input, intent.scope != nil, intent.account == cloud.accountID,
              let record = session.records.first(where: { UUID(uuidString: $0.id) == activityID }),
              let state = cloud.activityState(for: record), state.ownerID == intent.account, !state.deleted,
              let local = try? HikingLocalPublication(record: record, session: session,
                                                       lines: session.segments(for: record), state: state)
        else { return }
        comparison = try? local.preview(input)
    }

    private func withdraw(_ value: HikingPublicationIntent, result: HikingPublicationJob.Receipt) async {
        guard !withdrawing, cloud.accountID == value.account else { return }
        withdrawing = true
        defer { withdrawing = false }
        var route = HikingRoutePublicationDraft.Published(
            routeID: result.id, versionID: result.versionId, versionNo: result.versionNo)
        do {
            try await api.withdrawPublishedRoute(route, key: withdrawalKey)
            guard cloud.accountID == value.account else { return }
            route.withdrawn = true
            let files = HikingRoutePublicationFiles(accountID: value.account, activityID: value.activityID)
            if var draft = try files.read(), draft.published?.versionID == result.versionId {
                draft.published = route
                try files.write(draft)
            }
            try queue.acknowledgePublication(value, account: api.accountID)
        } catch {
            self.error = "未能确认下架结果，请在我的线路中刷新查看。"
        }
    }

    private func uploadProgress(_ count: Int, total: Int) -> some View {
        ProgressView(value: Double(count), total: Double(total))
            .accessibilityLabel("照片上传进度")
            .accessibilityValue("已上传 \(count) 张，共 \(total) 张，上传后自动发布")
    }
}

extension HikingPublicationScope {
    func changes(to new: Self) -> String {
        let beforePoints = Set(points.map(\.id)), afterPoints = Set(new.points.map(\.id))
        let beforePhotos = Set(photos.map(\.id)), afterPhotos = Set(new.photos.map(\.id))
        let markers = "标记点新增 \(afterPoints.subtracting(beforePoints).count) 个，移除 \(beforePoints.subtracting(afterPoints).count) 个。"
        let pictures = "照片新增 \(afterPhotos.subtracting(beforePhotos).count) 张，移除 \(beforePhotos.subtracting(afterPhotos).count) 张。"
        return markers + pictures
    }
}
