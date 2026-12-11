import SwiftUI

struct HikingPublicationLibrary: View {
    let api: DestinationAPI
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
            if let transaction {
                Section("待确认") {
                    Text("上次提交仍在等待服务端回执。")
                    Button("重新确认发布结果") { Task { await submit(transaction) } }.disabled(sending)
                }
            }
            Section("我的公开线路") {
                if loaded && routes.isEmpty { Text("还没有已发布的线路。").foregroundStyle(.secondary) }
                ForEach(routes) { item in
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
                }
                if let routesCursor { Button("加载更多线路") { Task { await loadRoutes(routesCursor) } }.disabled(sending) }
            }
            Section("已保存的服务端预览") {
                if loaded && previews.isEmpty { Text("没有待确认的预览。").foregroundStyle(.secondary) }
                ForEach(previews) { item in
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
        .navigationTitle("我的发布与预览")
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
            Text("「\(item.route.title)」将停止公开展示及新的离线下载。")
        }
        .refreshable { await refresh() }
        .task {
            do { transaction = try files?.read()?.submission }
            catch { self.error = error.localizedDescription }
            await refresh()
        }
    }

    private var files: HikingRoutePublicationFiles? {
        api.accountID.map { HikingRoutePublicationFiles(accountID: $0, activityID: nil, isRecoveredPublication: true) }
    }

    private func routeLabel(_ item: HikingOwnedRoute) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.route.title)
            Text("第 \(item.route.versionNo) 版 · \(item.status == "published" ? "已公开" : "已下架")")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func refresh() async {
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
            photos = []
            if !preview.photos.isEmpty {
                guard let activity = preview.sourceActivityId, let revision = preview.sourceRevision else {
                    throw DestinationAPIError.response
                }
                let value = try await api.publicationActivity(activity, revision: revision)
                let selected = Set(preview.photos.map(\.id))
                photos = value.attachments.filter { selected.contains($0.id) }.map { photo in
                    let point = value.waypoints.first { $0.id == photo.waypointID }
                    return HikingPublicationPhotoChoice(
                        id: photo.id, waypointID: photo.waypointID,
                        title: "\(point?.name ?? "活动相册") · 照片 \(photo.sortOrder + 1)",
                        localURL: nil, activityID: activity, revision: revision, fileID: photo.fileID,
                        size: photo.size, sha256: photo.sha256
                    )
                }
                guard photos.count == selected.count else { throw DestinationAPIError.response }
            }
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
            var recovery = HikingRoutePublicationDraft()
            recovery.submission = pending
            try files.write(recovery)
            transaction = pending
            _ = try await api.publishRoute(pending)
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
            self.error = error.localizedDescription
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
