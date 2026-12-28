import SwiftUI

struct LibraryPublicationActions: View {
    let item: HikingGPXFiles.Entry
    @ObservedObject var session: HikingRecordingSession
    let files: HikingGPXFiles
    let openRecording: () -> Void
    @Environment(\.destinationAPI) private var api
    @Environment(\.hikingPlanningActions) private var planning
    var initial: HikingOwnedRoute?
    @State private var value: HikingOwnedRoute?
    @State private var ready = false
    @State private var withdraw = false
    @ObservedObject private var publisher = QuickRoutePublisher.shared
    @State private var legacyPending = false
    private var state: QuickRoutePublisher.State? {
        guard let owner = api?.accountID else { return nil }
        return publisher.states[.init(owner: owner, id: item.id)]
    }
    @State private var publishing = false
    @State private var notice: String?
    private var record: HikingSavedRecord? {
        session.records.first { $0.id.lowercased() == item.sourceActivityID?.lowercased() }
    }

    var body: some View {
        Section {
            if let owner = api?.accountID, files.folder == HikingGPXFiles.library(owner: owner).folder {
                if state == .sending {
                    Label(L10n.ui("正在公开，可以离开此页"), systemImage: "clock")
                } else if state == .uncertain, let api {
                    Button(L10n.ui("确认公开结果"), systemImage: "arrow.clockwise") {
                        publisher.resume(.init(owner: owner, id: item.id), api: api)
                    }
                } else if !ready && notice == nil {
                    ProgressView(state == .published ? L10n.ui("已公开，正在更新详情") : L10n.ui("正在读取可见范围"))
                } else if !ready {
                    Button(L10n.ui("重新核实可见范围")) { Task { await refresh() } }
                } else if let value, value.status == "published" {
                    Button { withdraw = true } label: {
                        HStack { Label(L10n.ui("公开"), systemImage: "globe"); Spacer(); Text(L10n.ui("设为私密")) }
                    }
                    ShareLink(item: [value.route.title, value.route.destinationName, L10n.ui("第 {1} 版", "\(value.route.versionNo)")]
                        .compactMap { $0 }.joined(separator: " · ")) {
                        Label(L10n.ui("分享路线信息"), systemImage: "square.and.arrow.up")
                    }
                    Button(L10n.ui("编辑公开版本"), systemImage: "pencil") { publishing = true }.disabled(value.operatorLocked)
                    if let api {
                        NavigationLink {
                            HikingPublishedRouteView(api: api, initial: value.route)
                        } label: { Label(L10n.ui("预览访客看到的内容"), systemImage: "eye") }
                    }
                } else {
                    Button { publishing = true } label: {
                        HStack { Label(L10n.ui("私密"), systemImage: "lock"); Spacer(); Text(legacyPending ? L10n.ui("确认公开结果") : L10n.ui("公开路线")) }
                    }.disabled(item.summary?.samples.isEmpty == true || value?.operatorLocked == true)
                }
            } else {
                Button(L10n.ui("私密 · 登录后可公开"), systemImage: "lock", action: planning.signIn)
            }
            if let record {
                NavigationLink {
                    HikingSavedActivityView(session: session, record: record, onOpenRecording: openRecording)
                } label: { Label(L10n.ui("查看原徒步记录"), systemImage: "figure.hiking") }
            }
            if state == .rejected { Text(L10n.ui("未能公开，请检查地点和轨迹后重试。")).font(.footnote) }
            if let notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
        }
        .task(id: item.id) { await refresh() }
        .onChange(of: state) { _, next in
            if next == .published { ready = false; Task { await refresh() } }
        }
        .confirmationDialog(L10n.ui("设为私密？"), isPresented: $withdraw, titleVisibility: .visible) {
            Button(L10n.ui("设为私密")) {
                guard let api, let value else { return }
                Task {
                    do {
                        try await api.withdrawPublishedRoute(value.published, key: UUID())
                        await refresh()
                    } catch { notice = error.localizedDescription }
                }
            }
        } message: { Text(L10n.ui("不再公开展示和提供下载。已有下载和原始记录会保留。")) }
        .sheet(isPresented: $publishing, onDismiss: { Task { await refresh() } }) {
            NavigationStack {
                if let value {
                    OwnedRouteEditor(route: value, session: session)
                } else if let api, let owner = api.accountID, record == nil, !legacyPending {
                    QuickRoutePublication(item: item, api: api, owner: owner)
                } else if let owner = api?.accountID {
                    LibraryPublisher(item: item, session: session, owner: owner, record: record) { _ in }
                }
            }
        }
    }

    private func refresh() async {
        guard let api, let owner = api.accountID else { return }
        do {
            let draft = try HikingRoutePublicationFiles(accountID: owner, activityID: nil, libraryID: item.id).read()
            legacyPending = draft?.submission != nil && draft?.quickKey == nil
            let key = QuickRoutePublisher.Key(owner: owner, id: item.id)
            if draft?.quickKey != nil, publisher.states[key] == nil { publisher.resume(key, api: api) }
            if let id = initial?.id ?? draft?.published?.routeID {
                let result = try await api.ownedRoutes(route: id)
                guard let match = result.items.first(where: { $0.id == id }) else { throw HikingGPXDocument.SourceError.unavailable }
                value = match
            } else if let id = item.sourceActivityID {
                let result = try await api.ownedRoutes(activity: id)
                value = result.items.first { $0.status == "published" } ?? result.items.first
            }
            ready = true
            notice = nil
        } catch {
            if !Task.isCancelled {
                notice = L10n.ui("可见范围暂时无法确认，请重试。")
                ready = false
            }
        }
    }
}

struct OwnedRouteEditor: View {
    let route: HikingOwnedRoute
    let session: HikingRecordingSession
    var body: some View {
        if let id = route.sourceActivityId {
            if let record = session.records.first(where: { UUID(uuidString: $0.id) == id }) {
                HikingRoutePublicationView(initialSource: .activity(record, session, nil), existing: route, presentedAsSheet: true)
            } else {
                ContentUnavailableView(L10n.ui("请先恢复原活动"), systemImage: "icloud.and.arrow.down")
            }
        } else {
            HikingRoutePublicationView(initialSource: .gpx, existing: route, presentedAsSheet: true)
        }
    }
}

private struct LibraryPublisher: View {
    let item: HikingGPXFiles.Entry
    let session: HikingRecordingSession
    let owner: Int64
    let record: HikingSavedRecord?
    let changed: (HikingRoutePublicationDraft.Published) -> Void
    @Environment(\.destinationAPI) private var api
    @Environment(\.dismiss) private var dismiss
    @State private var existing: HikingOwnedRoute?
    @State private var loaded = false
    @State private var error: String?

    var body: some View {
        Group {
            if api?.accountID != owner {
                Text(L10n.ui("账号已变化，请重新打开线路。"))
            } else if loaded {
                if let record {
                    HikingRoutePublicationView(initialSource: .activity(record, session, try? session.store?.destination(for: record.id)),
                                               existing: existing, onChange: changed, presentedAsSheet: true)
                } else {
                    HikingRoutePublicationView(initialSource: .gpx, existing: existing, onChange: changed,
                                               presentedAsSheet: true, libraryEntry: item)
                }
            } else if let error {
                ContentUnavailableView(L10n.ui("无法准备发布"), systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                ProgressView(L10n.ui("正在核对发布状态…"))
            }
        }.toolbar {
            if !loaded { ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("关闭")) { dismiss() } } }
        }
        .task {
            guard let api, api.accountID == owner, !loaded else { return }
            do {
                if let record {
                    let matches = try await api.ownedRoutes(activity: record.id).items
                    existing = matches.first { $0.status == "published" } ?? matches.first
                } else {
                    let draft = try HikingRoutePublicationFiles(accountID: owner, activityID: nil, libraryID: item.id).read()
                    if let published = draft?.published {
                        existing = try await api.ownedRoutes(route: published.routeID).items.first { $0.id == published.routeID }
                        guard existing != nil else { error = L10n.ui("请返回「我的线路」下拉刷新，再核对公开状态。"); return }
                    }
                }
                try Task.checkCancellation()
                loaded = true
            } catch { self.error = error.localizedDescription }
        }
    }
}
