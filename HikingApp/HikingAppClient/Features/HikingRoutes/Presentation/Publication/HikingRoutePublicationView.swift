import CoreLocation
import SwiftUI
import UniformTypeIdentifiers

struct HikingRoutePublicationView: View {
  enum Source {
    case activity(HikingSavedRecord, HikingRecordingSession, HikingActivityDestination?)
    case gpx

    var record: HikingSavedRecord? {
      if case .activity(let record, _, _) = self { return record }
      return nil
    }
  }

  let initialSource: Source
  @Environment(\.destinationAPI) private var api
  @State private var draft = HikingRoutePublicationDraft()
  @State private var loadedAccount: Int64?
  @State private var activity: HikingCloudActivityRevision?
  @State private var sourceLines: [[CLLocationCoordinate2D]] = []
  @State private var sourceMarkers: [HikingWaypoint] = []
  @State private var mapID = UUID()
  @State private var isLoadingSource = false
  @State private var importing = false
  @State private var preview: HikingRoutePublicationPreview?
  @State private var publishedDetails: HikingPublishedRoute?
  @State private var editing = false
  @State private var sending = false
  @State private var confirmWithdraw = false
  @State private var confirmNew = false
  @State private var sourceError: String?
  @State private var actionError: String?
  @State private var draftError: String?

  private enum Panel: String, Identifiable {
    case details, privacy, contents, destination
    var id: String { rawValue }
  }
  @State private var panel: Panel?
  @State private var initialized = false
  @State private var previewing = false
  @State private var readyInput: HikingRoutePublicationInput?
  @State private var matches: [HikingDestinationCandidates.Match] = []
  @State private var operatorLocked = false
  @State private var path = PublicationPath([])
  @Environment(\.hikingActivityCloudSync) private var cloud
  @Environment(\.dismiss) private var dismiss
  var existing: HikingOwnedRoute?
  var onChange: ((HikingRoutePublicationDraft.Published) -> Void)?
  var presentedAsSheet = false

  private var managing: Bool { draft.published != nil && !editing && draft.submission == nil }
  private var canPublish: Bool {
    validInput && !sending && !previewing && !isLoadingSource && preview != nil
      && readyInput == draft.input && draft.submission == nil && !managing && !operatorLocked
  }
  private var composeTitle: String {
    if managing { return "管理公开线路" }
    if editing { return "发布新版" }
    return initialSource.record == nil ? "从 GPX 发布" : "发布线路"
  }

  var body: some View {
    Group {
      if api?.accountID == nil {
        ContentUnavailableView(
          "登录后发布线路", systemImage: "person.crop.circle", description: Text("请先在设置中登录账号。"))
      } else if !initialized || loadedAccount != api?.accountID {
        ProgressView("正在准备线路…")
      } else {
        composer
      }
    }
    .navigationTitle(composeTitle).navigationBarTitleDisplayMode(.inline)
    .toolbarVisibility(.visible, for: .navigationBar)
    .toolbar {
      if presentedAsSheet {
        ToolbarItem(placement: .cancellationAction) {
          Button("关闭", systemImage: "xmark") { dismiss() }.disabled(sending)
        }
      }
    }
    .interactiveDismissDisabled(sending)
    .onChange(of:api?.accountID){_,_ in panel=nil;preview=nil;initialized=false;if presentedAsSheet {dismiss()}}
    .task(id: api?.accountID) {
      initialized = false
      await load()
      guard !Task.isCancelled, loadedAccount == api?.accountID else { return }
      initialized = true
      if draft.submission == nil && !managing {
        if case .gpx = initialSource, draft.input.gpx == nil {
          importing = true
        } else {
          await prepare()
        }
      }
    }
    .onChange(of: draft.input) { _, _ in
      guard initialized, let files else { return }
      do {
        try files.write(draft)
        draftError = nil
      } catch { draftError = error.localizedDescription }
    }
    .sheet(item: $panel, onDismiss: { Task { await prepare() } }) { item in
      if item == .destination, let api {
        HikingPublicationDestinationPicker(
          api: api, selectedID: draft.input.destinationId, matches: matches,
          segments: preview?.geometry.lines ?? []
        ) { place in
          draft.input.destinationId = place.id
          draft.input.destinationName = place.name
        }
      } else {
        NavigationStack {
          if item == .privacy {
            PublicationPrivacy(path: path, input: $draft.input)
          } else {
            Form {
              if item == .details {
                routeDetails
              } else {
                if let preview {
                  PublicationMap(lines: preview.geometry.lines, points: preview.waypoints).frame(
                    height: 190
                  ).listRowInsets(EdgeInsets())
                }
                if let activity {
                  HikingPublicationSelection(
                    activity: activity, photoChoices: photoChoices,
                    waypointIDs: $draft.input.waypointIDs, attachmentIDs: $draft.input.attachmentIDs
                  )
                  if activity.waypoints.isEmpty && photoChoices.isEmpty { Text("本次活动没有可选标记或照片。") }
                } else {
                  Toggle(
                    "公开 GPX 航点",
                    isOn: Binding(
                      get: { draft.input.includeGPXWaypoints == true },
                      set: { draft.input.includeGPXWaypoints = $0 }))
                  if !sourceMarkers.isEmpty { HikingGPXMarkerList(markers: sourceMarkers) }
                }
              }
            }
            .navigationTitle(item == .details ? "线路信息" : "标记与照片").navigationBarTitleDisplayMode(
              .inline
            )
            .toolbar {
              ToolbarItem(placement: .confirmationAction) {
                Button("完成", systemImage: "checkmark") { panel = nil }
              }
            }
          }
        }
      }
    }
    .fileImporter(
      isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "gpx") ?? .xml]
    ) { result in
      if case .success = result {
        Task {
          await importFile(result)
          await prepare()
        }
      } else if case .failure(let error) = result, (error as NSError).code != NSUserCancelledError {
        sourceError = error.localizedDescription
      }
    }
    .confirmationDialog("下架这条线路？", isPresented: $confirmWithdraw, titleVisibility: .visible) {
      Button("下架线路", role: .destructive) { Task { await withdraw() } }
      Button("取消", role: .cancel) {}
    } message: {
      Text("其他人将无法再浏览或下载这条线路。已经下载的副本和你的原始活动会保留。")
    }
    .confirmationDialog("从另一份 GPX 创建线路？", isPresented: $confirmNew, titleVisibility: .visible) {
      Button("选择文件") {
        startNewDraft()
        importing = true
      }
      Button("取消", role: .cancel) {}
    }
  }

  private var files: HikingRoutePublicationFiles? {
    guard let loadedAccount, loadedAccount == api?.accountID else { return nil }
    if let record = initialSource.record {
      guard let id = UUID(uuidString: record.id) else { return nil }
      return .init(accountID: loadedAccount, activityID: id)
    }
    return .init(
      accountID: loadedAccount, activityID: nil,
      routeID: existing.flatMap { UUID(uuidString: $0.id) })
  }

  private var composer: some View {
    Form {
      if let pending = draft.submission {
        Section("等待发布结果") {
          Label("尚未收到服务器回执", systemImage: "clock.arrow.circlepath")
          Text("可以先离开。重试会使用同一请求，不会重复创建线路。").foregroundStyle(.secondary)
          Button("查询发布结果") { Task { await submit(pending.previewID) } }.disabled(sending)
        }
      } else if let published = draft.published, !editing {
        publishedSection(published)
      } else if let record = initialSource.record, activity == nil {
        if !sourceLines.isEmpty {
          PublicationMap(lines: sourceLines).frame(height: 225).listRowInsets(EdgeInsets())
        }
        Section {
          Label("需要已同步的完整轨迹", systemImage: "icloud.and.arrow.up").font(.headline)
          if let cloud {
            PublicationSyncStep(cloud: cloud, record: record) {
              Task {
                await loadActivity()
                await prepare()
              }
            }
          }
          Button("重新读取云端活动") {
            Task {
              await loadActivity()
              await prepare()
            }
          }.disabled(isLoadingSource)
        } footer: {
          Text("私密同步不会公开活动。发布前仍需你确认。")
        }
      } else if initialSource.record == nil && draft.input.gpx == nil {
        Section {
          Button("选择 GPX 文件", systemImage: "doc.badge.plus") { importing = true }
        } footer: {
          Text("支持 UTF-8 GPX，最大 2 MB、12,000 个轨迹点。选择后将私密上传以生成预览。")
        }
      } else {
        previewSection
        Section {
          entry(.details, "线路信息", "pencil", detailsLabel)
          entry(.destination, "所属地点", "mappin.and.ellipse", draft.input.destinationName ?? "请选择")
            .disabled(draft.published != nil)
          entry(.privacy, "隐藏起终点", "hand.raised", trimLabel).disabled(path.length < 1)
          entry(.contents, "标记与照片", "photo.on.rectangle", selectionLabel)
        } footer: {
          VStack(alignment: .leading, spacing: 6) {
            Label("所有人都能查看和下载图中线路", systemImage: "globe").foregroundStyle(Color.primary)
            Label(
              initialSource.record == nil ? "原始 GPX 文件不会公开" : "原活动和未选中的内容保持私密", systemImage: "lock")
          }.font(.footnote).padding(.top, 3)
        }
        if let preview, readyInput == draft.input {
          if !preview.waypoints.isEmpty || !preview.photos.isEmpty {
            Section("将一同公开") {
              ForEach(preview.waypoints) { point in
                VStack(alignment: .leading) {
                  Text(point.name)
                  if let note = point.description, !note.isEmpty {
                    Text(note).foregroundStyle(.secondary)
                  }
                }
              }
              ForEach(preview.photos) { photo in
                HikingPublicationPhotoRow(
                  choice: photoChoices.first { $0.id == photo.id }, title: "公开照片")
              }
            }
          }
          ForEach(preview.warnings ?? [], id: \.self) { Text($0).foregroundStyle(.secondary) }
        }
        if initialSource.record == nil { Button("更换 GPX 文件") { importing = true } }
        if let record = initialSource.record, record.seconds > 0,
          record.distanceMeters / Double(record.seconds) > 5
        {
          Label("平均速度明显高于通常徒步速度，请核对轨迹和难度。", systemImage: "exclamationmark.triangle")
            .foregroundStyle(.orange)
        }
      }
      if let sourceError { Text(sourceError).foregroundStyle(.secondary) }
      if let actionError { Text(actionError).foregroundStyle(.red) }
      if let draftError { Text(draftError).foregroundStyle(.red) }
      if sending { ProgressView("正在确认…") }
    }
    .disabled(sending || previewing || isLoadingSource)
    .safeAreaInset(edge: .bottom) {
      if !managing && draft.submission == nil && (activity != nil || draft.input.gpx != nil) {
        Button {
          if canPublish, let preview {
            Task { await submit(preview.id) }
          } else if draft.input.destinationId == nil {
            panel = .destination
          } else if !validInput {
            panel = .details
          } else {
            Task {
            if initialSource.record != nil {await loadActivity()}
            await prepare()
          }
          }
        } label: {
          Group {
            if previewing || isLoadingSource {
              ProgressView("正在生成预览…")
            } else if sending {
              ProgressView("正在发布…")
            } else {
              Text(
                canPublish
                  ? (editing ? "公开发布新版" : "公开发布")
                  : draft.input.destinationId == nil ? "选择所属地点" : !validInput ? "补充线路信息" : "重新生成预览")
            }
          }.font(.headline).frame(maxWidth: .infinity, minHeight: 36)
        }.buttonStyle(.glassProminent).controlSize(.large)
          .disabled(sending || previewing || isLoadingSource)
          .padding(.horizontal, 20).padding(.bottom, 6)
          .accessibilityIdentifier("hiking.publication.publish")
      }
    }
  }
  private var detailsLabel: String {
    let type =
      ["out_and_back": "往返", "loop": "环线", "point_to_point": "单程"][draft.input.routeType] ?? ""
    return (HikingRouteDifficulty(rawValue: draft.input.difficulty)?.title ?? "") + " · " + type
  }
  private var trimLabel: String {
    let a = draft.input.trimStartM ?? 0
    let b = draft.input.trimEndM ?? 0
    return a == b ? (a == 0 ? "不隐藏" : "各 \(a) m") : "\(a) / \(b) m"
  }
  private var selectionLabel: String {
    let n =
      draft.input.waypointIDs.count + draft.input.attachmentIDs.count
      + (draft.input.includeGPXWaypoints == true ? sourceMarkers.count : 0)
    return n == 0 ? "不公开" : "已选 \(n) 项"
  }
  private func entry(_ item: Panel, _ title: String, _ icon: String, _ value: String) -> some View {
    Button {
      panel = item
    } label: {
      LabeledContent {
        HStack {
          Text(value)
          Image(systemName: "chevron.right").font(.caption.bold())
        }.foregroundStyle(.secondary)
      } label: {
        Label {
          Text(title).foregroundStyle(Color.primary)
        } icon: {
          Image(systemName: icon)
        }
      }
      .frame(minHeight: 32).contentShape(Rectangle())
    }
  }
  @ViewBuilder private var previewSection: some View {
    Section {
      if let preview, readyInput == draft.input {
        PublicationMap(lines: preview.geometry.lines, points: preview.waypoints, interactive: true)
          .id(preview.id).frame(height: 220).listRowInsets(EdgeInsets())
      } else if !sourceLines.isEmpty {
        PublicationMap(lines: sourceLines).id(mapID).frame(height: 220).listRowInsets(EdgeInsets())
          .overlay(alignment: .topLeading) {
            Text("私密原图").font(.caption).padding(8).background(.regularMaterial, in: Capsule())
              .padding(8)
          }
      }
      LabeledContent(
        draft.input.title,
        value: preview.map { String(format: "%.2f km", $0.distanceM / 1000) } ?? "待预览"
      ).font(.headline)
    }
  }

  private func prepare() async {
    guard let api, let account = loadedAccount, !previewing, !isLoadingSource, !sending, !managing,
      draft.submission == nil,
      activity != nil || draft.input.gpx != nil
    else { return }
    if readyInput == draft.input, preview != nil { return }
    if let record=initialSource.record,let state=cloud?.activityState(for:record),state.hasConflict || state.isPending {
        activity=nil
        sourceError="本机活动有更新，请先完成同步。"
        return
    }
    previewing = true
    preview = nil
    readyInput = nil
    actionError = nil
    defer { previewing = false }
    if path.lines.isEmpty { path = PublicationPath(sourceLines) }
    if draft.input.trimStartM == nil && draft.input.trimEndM == nil {
      draft.input.trimStartM = path.defaultCrop
      draft.input.trimEndM = path.defaultCrop
    }
    if draft.input.destinationId == nil {
      let lines = path.cropped(start: draft.input.trimStartM ?? 0, end: draft.input.trimEndM ?? 0)
      let candidates = try? await api.candidates(segments: HikingGeometry.preview(lines).lines)
      guard active(account) else { return }
      matches = candidates?.items ?? []
      if let candidate = matches.first(where: { $0.id == candidates?.suggestedDestinationId })
        ?? (matches.count == 1 ? matches.first : nil)
      {
        draft.input.destinationId = candidate.id
        draft.input.destinationName = candidate.destination.name
        if let record=initialSource.record,draft.input.title==record.activity {
            draft.input.title = record.activity == "徒步" ? candidate.destination.name + record.activity : record.activity
        }
      }
    }
    guard validInput, let id = draft.input.destinationId else { return }
    let snapshot = draft.input
    do {
      let value = try await api.publicationPreview(
        input: snapshot, destinationID: id, activity: activity, published: draft.published, replacing:draft.lastPreviewID)
      guard active(account), snapshot == draft.input else { return }
      preview = value
      draft.lastPreviewID=value.id
      try files?.write(draft)
      readyInput = snapshot
      matches = []
    } catch {
      guard active(account) else { return }
      actionError = Self.publicationMessage(error)
      if case DestinationAPIError.http(409, "ROUTE_SOURCE_CHANGED") = error { await loadActivity() }
    }
  }

  private var routeDetails: some View {
    Group {
      Section("线路资料") {
        TextField("线路名称", text: $draft.input.title)
        TextField("线路说明（可选）", text: $draft.input.description, axis: .vertical)
          .lineLimit(2...5)
        Picker("难度", selection: $draft.input.difficulty) {
          ForEach(HikingRouteDifficulty.allCases) { Text($0.title).tag($0.rawValue) }
        }
        Picker("走法", selection: $draft.input.routeType) {
          Text("往返").tag("out_and_back")
          Text("环线").tag("loop")
          Text("穿越").tag("point_to_point")
        }
        Picker("完整度", selection: $draft.input.coverage) {
          Text("部分线路").tag("partial")
          Text("完整线路").tag("complete")
        }
        TextField("预计分钟数（可选）", value: $draft.input.estimatedDurationMinutes, format: .number)
          .keyboardType(.numberPad)
      }
    }
    .disabled(sending)
  }

  private func publishedSection(_ route: HikingRoutePublicationDraft.Published) -> some View {
    Section("发布状态") {
      Label(
        route.withdrawn ? "线路已下架" : "线路已公开",
        systemImage: route.withdrawn ? "eye.slash" : "checkmark.circle"
      )
      .foregroundStyle(route.withdrawn ? Color.secondary : Color.green)
      LabeledContent("线路版本", value: "第 \(route.versionNo) 版")
      if let details = publishedDetails, let lines = details.geometry?.lines {
        PublicationMap(lines: lines).frame(height: 160).listRowInsets(EdgeInsets())
        Text(details.title).font(.headline)
      }
      if operatorLocked {
        Text("该线路由管理员下架，无法自行重新发布。")
      } else if route.withdrawn {
        Button("编辑并重新发布") {
          editing = true
          Task {
            if initialSource.record != nil {await loadActivity()}
            await prepare()
          }
        }
      } else {
        if let api, let publishedDetails {
          NavigationLink("查看公开线路") {
            HikingPublishedRouteView(api: api, initial: publishedDetails)
          }
        }
        Button("编辑并发布新版") {
          editing = true
          Task {
            if initialSource.record != nil {await loadActivity()}
            await prepare()
          }
        }
        Button("下架线路", role: .destructive) { confirmWithdraw = true }
          .disabled(sending)
      }
      if case .gpx = initialSource, existing == nil {
        Button("从另一份 GPX 创建线路") { confirmNew = true }
      }
    }
  }

  private var validInput: Bool {
    let input = draft.input
    let title = input.title.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimStart = input.trimStartM ?? 0
    let trimEnd = input.trimEndM ?? 0
    let minutesOK = input.estimatedDurationMinutes.map { (1...10_080).contains($0) } ?? true
    guard (1...120).contains(title.count), input.description.count <= 4_000,
      input.destinationId != nil, minutesOK,
      (0...1_000_000).contains(trimStart), (0...1_000_000).contains(trimEnd)
    else { return false }
    switch initialSource {
    case .activity: return activity != nil
    case .gpx:
      return input.gpx != nil && sourceLines.contains { $0.count >= 2 }
        && (input.includeGPXWaypoints == false || sourceMarkers.count <= 100)
    }
  }

  private func load() async {
    guard let api, let account = api.accountID else {
      loadedAccount = nil
      draft = .init()
      activity = nil
      sourceLines = []
      sourceMarkers = []
      preview = nil
      return
    }
    operatorLocked = false
    matches = []
    path = PublicationPath([])
    readyInput = nil
    loadedAccount = account
    draft = .init()
    activity = nil
    sourceLines = []
    sourceMarkers = []
    preview = nil
    publishedDetails = nil
    sourceError = nil
    actionError = nil
    draftError = nil
    editing = false
    do {
      if let saved = try files?.read() {
        draft = saved
      } else if case .activity(let record, _, let destination) = initialSource {
        draft.input.title = record.activity == "徒步" ? (destination?.name ?? "") + record.activity : record.activity
        draft.input.routeType = "point_to_point"
        draft.input.destinationId = destination?.id
        draft.input.destinationName = destination?.name
      }
    } catch {
      draftError = "无法读取本机草稿。\(error.localizedDescription)"
    }
    if let existing, draft.submission == nil {
      operatorLocked = existing.operatorLocked
      if draft.published?.versionID != existing.route.versionId {
        draft.input.title = existing.route.title
        draft.input.description = existing.route.description ?? ""
        draft.input.difficulty = existing.route.difficulty
        draft.input.routeType = existing.route.routeType ?? "point_to_point"
        draft.input.coverage = existing.route.coverage
        draft.input.estimatedDurationMinutes = existing.route.estimatedDurationS.map { $0 / 60 }
        draft.input.waypointIDs = []
        draft.input.attachmentIDs = []
        if let trim = existing.trim, trim.count == 2 {
          draft.input.trimStartM = Int(trim[0])
          draft.input.trimEndM = Int(trim[1])
        }
      }
      draft.input.destinationId = existing.route.destinationId
      draft.input.destinationName = existing.route.destinationName
      if draft.published?.versionID != existing.route.versionId {draft.lastPreviewID=nil}
      draft.published = existing.published
      publishedDetails = existing.route
    }
    if case .activity(let record, let recording, _) = initialSource {
      sourceLines = recording.segments(for: record)
      mapID = UUID()
      if !managing && draft.submission==nil { await loadActivity() }
    } else if let gpx = draft.input.gpx {
      do {
        let source = try await HikingPublicationGPX.restore(gpx)
        guard active(account) else { return }
        showSource(source)
      } catch { if active(account) { sourceError = error.localizedDescription } }
    }
    if let route = draft.published, !route.withdrawn {
      let details = try? await api.routeVersion(route.versionID)
      if active(account), let details { publishedDetails = details }
    }
  }

  private func loadActivity() async {
    guard let api, let account = api.accountID, let record = initialSource.record,
      let id = UUID(uuidString: record.id), !isLoadingSource
    else { return }
    isLoadingSource = true
    defer { isLoadingSource = false }
    do {
      let source = try await api.publicationActivity(id)
      guard active(account) else { return }
      guard source.status == "finished", source.trackFileID != nil else {
        activity = nil
        sourceError = "这次活动还没有可发布的已同步轨迹。"
        return
      }
      if let state=cloud?.activityState(for:record), state.hasConflict || state.isPending {
        activity=nil
        sourceError="本机活动有更新，请先完成同步，再核对公开内容。"
        return
      }
      activity = source
      sourceError = nil
      let missingPoints = draft.input.waypointIDs.subtracting(source.waypoints.map(\.id))
      let missingPhotos = draft.input.attachmentIDs.subtracting(source.attachments.map(\.id))
      if !missingPoints.isEmpty || !missingPhotos.isEmpty {
        draft.input.waypointIDs.subtract(missingPoints)
        draft.input.attachmentIDs.subtract(missingPhotos)
        sourceError = "云端版本有更新，请重新核对要公开的标记和照片。"
      }
    } catch let failure as HikingActivitySyncAPIError where failure.status == 404 {
      guard active(account) else { return }
      activity = nil
      sourceError = "请先私密同步这次活动，再读取云端版本。"
    } catch {
      if active(account) { sourceError = error.localizedDescription }
    }
  }

  private func importFile(_ result: Result<URL, Error>) async {
    guard let account = loadedAccount, !isLoadingSource else { return }
    isLoadingSource = true
    defer { isLoadingSource = false }
    do {
      let url = try result.get()
      let source = try await HikingPublicationGPX.read(url)
      guard active(account) else { return }
      if draft.submission != nil { return }
      if draft.input.gpx != nil && draft.input.gpx != source.text {
        let destination = draft.input.destinationId
        let name = draft.input.destinationName
        draft.input = .init()
        if draft.published != nil {
          draft.input.destinationId = destination
          draft.input.destinationName = name
        }
      }
      showSource(source)
      draft.input.includeGPXWaypoints = false
      draft.input.gpx = source.text
      draft.input.gpxName = url.lastPathComponent
      if draft.input.title.isEmpty {
        draft.input.routeType = "point_to_point"
        draft.input.title = String(url.deletingPathExtension().lastPathComponent.prefix(120))
      }
      sourceError = nil
    } catch {
      if active(account) { sourceError = error.localizedDescription }
    }
  }

  private func showSource(_ source: HikingPublicationGPX) {
    path = PublicationPath([])
    sourceMarkers = source.markers.enumerated().map { $0.element.waypoint(index: $0.offset) }
    sourceLines = source.segments.map { $0.compactMap(HikingGeometry.coordinate) }
    mapID = UUID()
  }

  private func submit(_ previewID: UUID?) async {
    guard let api, let account = api.accountID, let files, !sending else { return }
    let submission: HikingRoutePublicationDraft.Submission
    if let pending = draft.submission {
      submission = pending
    } else if let previewID, canPublish, preview?.id == previewID {
      submission = .init(previewID: previewID, key: UUID())
    } else {
      return
    }
    var performing = draft
    performing.submission = submission
    do { try files.write(performing) } catch {
      actionError = "无法保存发布请求，请释放本机空间后重试。"
      return
    }
    draft = performing
    sending = true
    actionError = nil
    defer { sending = false }
    do {
      let response = try await api.publishRoute(submission)
      let result = HikingRoutePublicationDraft.Published(
        routeID: response.id, versionID: response.versionId,
        versionNo: response.versionNo)
      performing.published = result
      performing.lastPreviewID=nil
      performing.submission = nil
      try files.write(performing)
      guard active(account) else { return }
      draft = performing
      if initialSource.record == nil, let routeID = UUID(uuidString: result.routeID) {
        try HikingRoutePublicationFiles(accountID: account, activityID: nil, routeID: routeID)
          .write(performing)
        if existing == nil { try files.write(.init()) }
      }
      onChange?(result)
      if presentedAsSheet { dismiss() }
      publishedDetails = response
      preview = nil
      editing = false
    } catch {
      guard active(account) else { return }
      if case DestinationAPIError.http(let status, _) = error,
        [400, 404, 409, 410, 422].contains(status)
      {
        performing.submission = nil
        do {
          try files.write(performing)
          draft = performing
          preview = nil
        } catch {
          actionError = "无法更新本机草稿。请保留当前页面后重试。"
          return
        }
      }
      actionError = Self.publicationMessage(error)
      if case DestinationAPIError.http(409, "ROUTE_SOURCE_CHANGED") = error {
        await loadActivity()
      }
    }
  }

  private static func publicationMessage(_ error: Error) -> String {
    switch error {
    case DestinationAPIError.http(409, "ROUTE_ALREADY_PUBLISHED"):
      "该预览已经发布，请到公开线路中管理。"
    case DestinationAPIError.http(409, "REVISION_CONFLICT"):
      "线路已在其他设备更新，请关闭并刷新后再编辑。"
    case DestinationAPIError.http(403, "ROUTE_WITHDRAWN_BY_OPERATOR"):
      "该线路由管理员下架，暂时不能发布。"
    case DestinationAPIError.http(409, "ROUTE_SOURCE_CHANGED"):
      "活动的云端版本有变化，请按最新版本重新预览。"
    case DestinationAPIError.http(409, "ROUTE_DESTINATION_CHANGED"):
      "目的地有变化，请重新选择地点并生成预览。"
    case DestinationAPIError.http(410, "ROUTE_PREVIEW_EXPIRED"):
      "预览已过期，请重新生成预览。"
    case DestinationAPIError.http(422, "TRIM_REMOVES_ROUTE"):
      "裁剪后没有剩余轨迹，请减少移除的米数。"
    case DestinationAPIError.http(422, "GPX_TOO_MANY_WAYPOINTS"):
      "一条线路最多可公开 100 个航点。请精简 GPX 文件，或关闭「公开 GPX 航点」后重新预览。"
    default: error.localizedDescription
    }
  }

  private func withdraw() async {
    guard let api, let account = api.accountID, var route = draft.published, let files, !sending
    else { return }
    sending = true
    actionError = nil
    defer { sending = false }
    do {
      try await api.withdrawPublishedRoute(route, key: routeWithdrawalKey)
      route.withdrawn = true
      var updated = draft
      updated.published = route
      try files.write(updated)
      guard active(account) else { return }
      draft = updated
      onChange?(route)
      if presentedAsSheet { dismiss() }
    } catch {
      if active(account) { actionError = error.localizedDescription }
    }
  }

  @State private var routeWithdrawalKey = UUID()

  private func startNewDraft() {
    guard let files else { return }
    do {
      let newDraft = HikingRoutePublicationDraft()
      try files.write(newDraft)
      draft = newDraft
      path = PublicationPath([])
      matches = []
      readyInput = nil
      preview = nil
      publishedDetails = nil
      sourceLines = []
      sourceMarkers = []
      routeWithdrawalKey = UUID()
      actionError = nil
      sourceError = nil
    } catch { actionError = error.localizedDescription }
  }

  private func active(_ account: Int64) -> Bool {
    !Task.isCancelled && loadedAccount == account && api?.accountID == account
  }

  private var photoChoices: [HikingPublicationPhotoChoice] {
    guard let activity, case .activity(let record, let recording, _) = initialSource else {
      return []
    }
    let available = ["waypoint_photo", "review_photo", "activity_photo"]
    let localPoints = recording.waypoints(for: record)
    let pointTitles = Dictionary(uniqueKeysWithValues: activity.waypoints.map { ($0.id, $0.name) })
    var seenWaypointPhotos: Set<UUID> = []
    return activity.attachments.filter { available.contains($0.role) }.map { item in
      let title: String
      let url: URL?
      if let point = item.waypointID {
        title = "\(pointTitles[point] ?? "沿途标记") · 照片 \(item.sortOrder + 1)"
        let marker = localPoints.first { UUID(uuidString: $0.id) == point }
        let firstPhoto = seenWaypointPhotos.insert(point).inserted
        url = firstPhoto ? marker?.photoURL : nil
      } else {
        title = "活动相册 · 照片 \(item.sortOrder + 1)"
        url = recording.photoURL(item.id, for: record, thumbnail: true)
      }
      return .init(
        id: item.id, waypointID: item.waypointID, title: title,
        localURL: url, activityID: activity.activityID,
        revision: activity.serverRevision, fileID: item.fileID,
        size: item.size, sha256: item.sha256)
    }
  }
}
