import SwiftUI

struct HikingPublicationLibrary: View {
    let api: DestinationAPI
    var session:HikingRecordingSession?
    var title = "待处理"
    @Environment(\.hikingActivityCloudSync) private var cloud
    @ObservedObject private var queue = HikingPublicationCoordinator.shared
    @State private var selectedIntent: HikingPublicationIntent?
    @State private var notice:String?
    @State private var routes: [HikingOwnedRoute] = []
    @State private var previews: [HikingRoutePublicationPreview] = []
    @State private var routesCursor: String?
    @State private var previewsCursor: String?
    @State private var transaction: HikingRoutePublicationDraft.Submission?
    @State private var activePreview: HikingRoutePublicationPreview?
    @State private var reviewing = false
    @State private var photos: [HikingPublicationPhotoChoice] = []
    @State private var sending = false
    @State private var error: String?
    @State private var loaded = false

    var body: some View {
        List {
            if let notice { Text(notice) }
            if let transaction {
                Section("待确认") {
                    Text("上次提交仍在等待服务端回执。")
                    Button("重新确认发布结果") { Task { await submit(transaction) } }.disabled(sending)
                }
            }
            let jobs = activeJobs
            if !jobs.isEmpty {
                Section("发布进度") {
                    ForEach(jobs) { item in
                        Button { selectedIntent = item } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title).foregroundStyle(.primary)
                                Text(item.status).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }.disabled(session == nil || cloud == nil)
                    }
                }
            }
            Section("未发布的预览") {
                if loaded && previews.isEmpty { Text("没有待确认的预览。").foregroundStyle(.secondary) }
                let visiblePreviews = previews.filter { item in !activeJobs.contains { $0.activityID == item.sourceActivityId } }
                ForEach(visiblePreviews) { item in
                    Button { Task { await review(item.id) } } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title)
                            if let name = item.destinationName { Text(name).font(.footnote).foregroundStyle(.secondary) }
                        }
                    }
                    .disabled(transaction != nil || sending)
                }
                if let previewsCursor {
                    Button("加载更多预览") { Task { await loadPreviews(previewsCursor) } }.disabled(sending)
                }
            }
            if !loaded || sending { ProgressView() }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .sheet(item: $selectedIntent) { intent in
            if let session, let cloud {
                NavigationStack {
                    if let record = session.records.first(where: { UUID(uuidString: $0.id) == intent.activityID }) {
                        HikingRoutePublicationView(initialSource: .activity(record, session, nil),
                                                   existing: routes.first { $0.sourceActivityId == intent.activityID },
                                                   presentedAsSheet: true)
                    } else {
                        HikingPublicationProgress(activityID: intent.activityID, api: api, cloud: cloud, session: session)
                    }
                }
            }
        }
        .task(id: queue.completion) {
            if loaded { await refresh() }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $reviewing) {
            if let activePreview {
                HikingRoutePublicationReview(preview: activePreview, destinationName: activePreview.destinationName,
                                            photos: photos, sending: sending, hasSubmitted: transaction != nil,
                                            error: error) {
                    let pending = transaction ?? .init(previewID: activePreview.id, key: UUID())
                    Task { await submit(pending) }
                }
            }
        }
        .refreshable { await refresh() }
        .task {
            do { transaction = try files?.read()?.submission }
            catch { self.error = error.localizedDescription }
            await refresh()
        }
    }

    private var activeJobs: [HikingPublicationIntent] {
        queue.intents.values.filter { $0.account == api.accountID }.sorted { $0.title < $1.title }
    }

    private var files: HikingRoutePublicationFiles? {
        api.accountID.map { HikingRoutePublicationFiles(accountID: $0, activityID: nil, isRecoveredPublication: true) }
    }

    private func refresh() async {
        if let session, let cloud { await queue.restore(api: api, cloud: cloud, session: session) }
        await loadRoutes()
        await loadPreviews()
        loaded = true
    }

    private func loadRoutes(_ cursor: String? = nil) async {
        do {
            let result = try await api.ownedRoutes(cursor: cursor)
            if cursor == nil { routes = result.items } else { routes += result.items }
            routesCursor = result.nextCursor
        } catch { self.error = error.localizedDescription }
    }

    private func loadPreviews(_ cursor: String? = nil) async {
        do {
            let result = try await api.savedPublicationPreviews(cursor: cursor)
            if cursor == nil { previews = result.items } else { previews += result.items }
            previewsCursor = result.nextCursor
        } catch { self.error = error.localizedDescription }
    }

    private func review(_ id: UUID) async {
        guard !sending else { return }
        sending = true
        error = nil
        defer { sending = false }
        do {
            let preview = try await api.publicationPreview(id: id)
            photos = preview.thumbnailChoices()
            activePreview = preview
            reviewing = true
        } catch { self.error = error.localizedDescription }
    }

    private func submit(_ pending: HikingRoutePublicationDraft.Submission) async {
        guard let files, !sending else { return }
        sending = true
        error = nil
        defer { sending = false }
        do {
            if let preview = activePreview, let activity = preview.sourceActivityId {
                guard let session, let cloud, let account = api.accountID else { throw DestinationAPIError.signIn }
                let item = HikingPublicationIntent(account: account, activityID: activity, key: pending.key,
                                                   title: preview.title, phase: .prepared, previewID: preview.id)
                try queue.enqueue(item, api: api, cloud: cloud, session: session)
                notice = "已提交，可在发布进度中查看。"
                reviewing = false
                activePreview = nil
                return
            }
            var recovery = HikingRoutePublicationDraft()
            recovery.submission = pending
            try files.write(recovery)
            transaction = pending
            let route = try await api.publishGPX(pending)
            let account = files.accountID
            // The same preview may be resumed from the recovery screen after a restart.
            let library = HikingGPXFiles.library(owner: account)
            let original = HikingRoutePublicationFiles(accountID: account, activityID: nil)
            let candidates = (try library.list()).map {
                HikingRoutePublicationFiles(accountID: account, activityID: nil, libraryID: $0.id)
            } + [original]
            for candidate in candidates {
                guard var local = try candidate.read(), local.lastPreviewID == pending.previewID else { continue }
                local.lastPreviewID = nil
                local.submission = nil
                local.published = .init(routeID: route.id, versionID: route.versionId, versionNo: route.versionNo)
                if let key = UUID(uuidString: route.id) {
                    try HikingRoutePublicationFiles(accountID: account, activityID: nil, routeID: key).write(local)
                }
                try candidate.write(candidate.libraryID == nil ? .init() : local)
                break
            }
            notice="线路已公开"
            try files.write(HikingRoutePublicationDraft())
            transaction = nil
            activePreview = nil
            reviewing = false
            await refresh()
        } catch {
            if case DestinationAPIError.http(let status, _) = error, [400, 404, 409, 410, 422].contains(status),
               (try? files.write(HikingRoutePublicationDraft())) != nil {
                transaction = nil
                activePreview = nil
                reviewing = false
                await refresh()
            }
            self.error = "无法确认发布，请稍后重试。"
        }
    }

}
