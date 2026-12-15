import SwiftUI

struct HikingPublicationLibrary: View {
    let api: DestinationAPI
    var session:HikingRecordingSession?
    @Environment(\.hikingActivityCloudSync) private var cloud
    @ObservedObject private var queue = HikingPublicationCoordinator.shared
    @State private var selectedIntent: HikingPublicationIntent?
    @State private var importGPX=false
    @State private var managing:HikingOwnedRoute?
    @State private var notice:String?
    @State private var routes: [HikingOwnedRoute] = []
    @State private var previews: [HikingRoutePublicationPreview] = []
    @State private var routesCursor: String?
    @State private var previewsCursor: String?
    @State private var transaction: HikingRoutePublicationDraft.Submission?
    @State private var activePreview: HikingRoutePublicationPreview?
    @State private var reviewing = false
    @State private var photos: [HikingPublicationPhotoChoice] = []
    @State private var routeToWithdraw: HikingOwnedRoute?
    @State private var sending = false
    @State private var error: String?
    @State private var loaded = false

    var body: some View {
        List {
            Section {
                Button("导入 GPX",systemImage:"doc.badge.plus"){importGPX=true}
                    .accessibilityIdentifier("hiking.publication.import")
                if let notice { Label(notice,systemImage:"checkmark.circle").foregroundStyle(.secondary) }
            } footer: { Text("文件仅用于生成私密预览，确认后才会公开线路。") }
            if let transaction {
                Section("待确认") {
                    Text("上次提交仍在等待服务端回执。")
                    Button("重新确认发布结果") { Task { await submit(transaction) } }.disabled(sending)
                }
            }
            if !activeJobs.isEmpty {
                Section("发布进度") {
                    ForEach(activeJobs) { item in
                        Button { selectedIntent = item } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title).foregroundStyle(.primary)
                                Text(item.status).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }.disabled(session == nil || cloud == nil)
                    }
                }
            }
            Section("我的公开线路") {
                if loaded && routes.isEmpty { Text("还没有已发布的线路。").foregroundStyle(.secondary) }
                ForEach(routes) { item in
                    if let lines=item.route.geometry?.lines,!lines.isEmpty{
                        PublicationMap(lines:lines).frame(height:150).listRowInsets(EdgeInsets())
                    }
                    if item.status == "published" {
                        NavigationLink {
                            HikingPublishedRouteView(api: api, initial: item.route)
                        } label: { routeLabel(item) }
                        .swipeActions {
                            Button("下架", role: .destructive) { routeToWithdraw = item }
                        }
                        .contextMenu {
                            Button("下架线路", systemImage: "eye.slash", role: .destructive) { routeToWithdraw = item }
                        }
                    } else {
                        routeLabel(item)
                    }
                    if item.sourceActivityId==nil || session?.records.contains(where:{UUID(uuidString:$0.id)==item.sourceActivityId}) == true {
                        Button(item.status=="published" ? "管理线路":"查看下架状态",systemImage:"slider.horizontal.3"){managing=item}
                    }else{
                        Text("请先恢复原活动，再编辑线路。").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let routesCursor { Button("加载更多线路") { Task { await loadRoutes(routesCursor) } }.disabled(sending) }
            }
            Section("未发布的预览") {
                if loaded && previews.isEmpty { Text("没有待确认的预览。").foregroundStyle(.secondary) }
                ForEach(previews.filter { item in !activeJobs.contains { $0.activityID == item.sourceActivityId } }) { item in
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
        .sheet(isPresented:$importGPX,onDismiss:{Task{await refresh()}}){
            NavigationStack {
                HikingRoutePublicationView(initialSource:.gpx,onChange:{_ in notice="线路已公开"},presentedAsSheet:true)
            }.presentationDragIndicator(.visible)
        }
        .sheet(item:$managing,onDismiss:{Task{await refresh()}}){item in
            NavigationStack{
                if let source=item.sourceActivityId {
                    if let session,let record=session.records.first(where:{UUID(uuidString:$0.id)==source}){
                        HikingRoutePublicationView(initialSource:.activity(record,session,nil),existing:item,presentedAsSheet:true)
                    }else{Text("请先恢复原活动。")}
                }else{
                    HikingRoutePublicationView(initialSource:.gpx,existing:item,presentedAsSheet:true)
                }
            }.presentationDragIndicator(.visible)
        }
        .navigationTitle("徒步记录")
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
        .confirmationDialog("下架这条线路？", isPresented: Binding(
            get: { routeToWithdraw != nil },
            set: { if !$0 { routeToWithdraw = nil } }
        ), titleVisibility: .visible, presenting: routeToWithdraw) { item in
            Button("确认下架", role: .destructive) { Task { await withdraw(item) } }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("「\(item.route.title)」将停止公开展示及新的离线下载。已下载的副本和原始活动会保留。")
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

    private func routeLabel(_ item: HikingOwnedRoute) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.route.title)
            Text([item.route.destinationName,String(format:"%.2f km",item.route.distanceM/1000)].compactMap{$0}.joined(separator:" · ")).font(.subheadline).foregroundStyle(.secondary)
            Text("第 \(item.route.versionNo) 版 · \(item.status == "published" ? "已公开" : "已下架")")
                .font(.footnote).foregroundStyle(.secondary)
        }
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
            if let account=api.accountID {
                let draftFiles=HikingRoutePublicationFiles(accountID:account,activityID:activePreview?.sourceActivityId)
                if var local=try draftFiles.read(),local.lastPreviewID==pending.previewID {
                    local.lastPreviewID=nil
                    local.submission=nil
                    local.published = .init(routeID:route.id,versionID:route.versionId,versionNo:route.versionNo)
                    if activePreview?.sourceActivityId==nil,let key=UUID(uuidString:route.id){
                        try HikingRoutePublicationFiles(accountID:account,activityID:nil,routeID:key).write(local)
                        try draftFiles.write(.init())
                    }else{try draftFiles.write(local)}
                }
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

    private func withdraw(_ item: HikingOwnedRoute) async {
        guard !sending else { return }
        sending = true
        error = nil
        defer { sending = false }
        do {
            let route = HikingRoutePublicationDraft.Published(routeID: item.id, versionID: item.route.versionId,
                                                               versionNo: item.route.versionNo)
            try await api.withdrawPublishedRoute(route, key: UUID())
            await loadRoutes()
        } catch { self.error = error.localizedDescription }
    }
}
