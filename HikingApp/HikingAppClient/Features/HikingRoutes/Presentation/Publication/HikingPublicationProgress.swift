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
            if let value, value.phase == .publishedBeforeCancel, let result = value.result {
                Section {
                    Label(value.status, systemImage: "exclamationmark.triangle")
                    Text(L10n.ui("「{1}」第 {2} 版已在取消请求到达前发布。你可以立即下架。", "\(value.title)", "\(result.versionNo)"))
                    Button(L10n.ui("下架线路"), role: .destructive) { confirmWithdraw = true }
                    Button(L10n.ui("保留公开线路")) {
                        do { try queue.acknowledgePublication(value, account: api.accountID) }
                        catch { self.error = L10n.ui("无法更新本机发布状态。") }
                    }
                }
                .disabled(withdrawing)
                .confirmationDialog(L10n.ui("下架这条线路？"), isPresented: $confirmWithdraw, titleVisibility: .visible) {
                    Button(L10n.ui("确认下架"), role: .destructive) {
                        Task { await withdraw(value, result: result) }
                    }
                    Button(L10n.ui("取消"), role: .cancel) {}
                } message: {
                    Text(L10n.ui("将停止公开浏览和新下载，已下载的副本和你的原始活动会保留。"))
                }
            } else if let value {
                Section {
                    Text(value.title).font(.title3.bold())
                    if let previous = value.previous, !previous.withdrawn {
                        Label(L10n.ui("正在准备新版，当前公开版本仍可查看。"), systemImage: "square.stack")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if let record = session.records.first(where: { UUID(uuidString: $0.id) == activityID }),
                       value.phase == .waitingSync {
                        let p = cloud.photoProgress(for: record)
                        if p.total > 0 && p.uploaded < p.total {
                            Label(cloud.photoSummary(for: record),
                                  systemImage: p.waitingForNetwork ? "icloud.slash" : "icloud.and.arrow.up")
                            uploadProgress(p.uploaded, total: p.total)
                            Text(L10n.ui("本次记录已上传 {1}/{2} 张照片", "\(p.uploaded)", "\(p.total)"))
                                .foregroundStyle(.secondary)
                        } else {
                            if p.waitingForNetwork {
                                Label(cloud.wifiOnly ? L10n.ui("等待 Wi-Fi") : L10n.ui("已保存在本机，等待联网"), systemImage: "icloud.slash")
                            } else {
                                Label(L10n.ui("正在同步徒步记录"), systemImage: "arrow.triangle.2.circlepath.icloud")
                            }
                            if p.total > 0 {
                                Text(L10n.ui("本次记录已上传 {1}/{2} 张照片", "\(p.uploaded)", "\(p.total)"))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        HikingPhotoSyncStatus(cloud: cloud, record: record)
                    } else {
                        Label(value.status, systemImage: value.needsReview ? "exclamationmark.circle" : "clock")
                        if value.fileCount > 0 {
                            ProgressView(value: Double(value.uploadedFiles), total: Double(value.fileCount))
                        }
                    }
                    if let issue = value.issue { Text(issue).foregroundStyle(.secondary) }
                } footer: {
                    if value.phase == .cancelling {
                        Text(L10n.ui("取消尚未确认，线路可能已发布。请保持联网。"))
                    } else if value.phase == .waitingSync {
                        Text(L10n.ui("发布请求已保存在本机，联网后自动提交。全部照片就绪后才会公开。"))
                    } else if value.needsReview {
                        Text(L10n.ui("本次线路尚未公开。请取消本次发布，检查原记录后重新预览。"))
                    } else {
                        Text(L10n.ui("可以离开此页面，发布进度会保存在本机。"))
                    }
                }
                if value.needsReview, value.phase != .cancelling {
                    Section(L10n.ui("核对变更")) {
                        if let comparison, let approved = value.scope {
                            PublicationMap(lines: comparison.geometry.lines, points: comparison.waypoints, interactive: true)
                                .frame(height: 200)
                                .accessibilityLabel(L10n.ui("按原隐藏范围重新计算的本机轨迹"))
                            Text(approved.changes(to: HikingPublicationScope(comparison)))
                            Text(L10n.ui("仅供核对。重新预览后请再次确认公开范围。"))
                                .font(.footnote).foregroundStyle(.secondary)
                        } else {
                            Text(L10n.ui("暂时无法比较新旧范围，请核对最新记录、地点及隐私设置。"))
                        }
                        if reopen != nil {
                            Button(L10n.ui("重新预览"), systemImage: "map") { showReviewPrompt = true }
                        }
                    }
                    .task(id: value.key) { compare(value) }
                    .confirmationDialog(L10n.ui("取消旧请求并重新预览？"), isPresented: $showReviewPrompt,
                                        titleVisibility: .visible) {
                        Button(L10n.ui("取消旧请求并重新预览")) {
                            do {
                                try queue.cancel(value, api: api, cloud: cloud, session: session)
                                requestedReview = true
                                reopen?()
                            } catch { self.error = L10n.ui("无法保存取消请求，请重试。") }
                        }
                        Button(L10n.ui("返回"), role: .cancel) {}
                    } message: {
                        Text(L10n.ui("待取消确认后打开新预览。没有再次确认前，不会公开新内容。"))
                    }
                }
                if value.phase != .cancelling {
                    Button(L10n.ui("取消发布"), role: .destructive) { confirming = true }
                }
            }
            if let message = error ?? queue.storageError {
                Text(message).foregroundStyle(.red)
            }
        }
        .navigationTitle(L10n.ui("发布进度"))
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(L10n.ui("关闭"), systemImage: "xmark") { dismiss() }
            }
        }
        .onAppear {
            queue.wake(api: api, cloud: cloud, session: session)
        }
        .onChange(of: value?.id) { _, new in if new == nil && !requestedReview { dismiss() } }
        .confirmationDialog(L10n.ui("取消这次发布？"), isPresented: $confirming, titleVisibility: .visible) {
            Button(L10n.ui("取消发布"), role: .destructive) {
                guard let value else { return }
                do { try queue.cancel(value, api: api, cloud: cloud, session: session) }
                catch { self.error = L10n.ui("无法保存取消请求，请重试。") }
            }
            Button(L10n.ui("继续发布"), role: .cancel) {}
        } message: {
            Text(L10n.ui("徒步记录和照片会保留，私密上传将继续。"))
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

    private func withdraw(_ value: HikingPublicationIntent, result: HikingRoutePublicationDraft.Published) async {
        guard !withdrawing, cloud.accountID == value.account else { return }
        withdrawing = true
        defer { withdrawing = false }
        var route = HikingRoutePublicationDraft.Published(
            routeID: result.routeID, versionID: result.versionID, versionNo: result.versionNo)
        do {
            try await api.withdrawPublishedRoute(route, key: withdrawalKey)
            guard cloud.accountID == value.account else { return }
            route.withdrawn = true
            let files = HikingRoutePublicationFiles(accountID: value.account, activityID: value.activityID)
            if var draft = try files.read(), draft.published?.versionID == result.versionID {
                draft.published = route
                try files.write(draft)
            }
            try queue.acknowledgePublication(value, account: api.accountID)
        } catch {
            self.error = L10n.ui("未能确认下架结果，请在我的线路中刷新查看。")
        }
    }

    private func uploadProgress(_ count: Int, total: Int) -> some View {
        ProgressView(value: Double(count), total: Double(total))
            .accessibilityLabel(L10n.ui("照片上传进度"))
            .accessibilityValue(L10n.ui("已上传 {1} 张，共 {2} 张，上传后自动发布", "\(count)", "\(total)"))
    }
}

extension HikingPublicationScope {
    func changes(to new: Self) -> String {
        let beforePoints = Set(points.map(\.id)), afterPoints = Set(new.points.map(\.id))
        let beforePhotos = Set(photos.map(\.id)), afterPhotos = Set(new.photos.map(\.id))
        let markers = L10n.ui("标记点新增 {1} 个，移除 {2} 个。", "\(afterPoints.subtracting(beforePoints).count)", "\(beforePoints.subtracting(afterPoints).count)")
        let pictures = L10n.ui("照片新增 {1} 张，移除 {2} 张。", "\(afterPhotos.subtracting(beforePhotos).count)", "\(beforePhotos.subtracting(afterPhotos).count)")
        return L10n.joining([markers, pictures])
    }
}
