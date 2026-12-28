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
  @State private var local: HikingLocalPublication?
  @State private var unlocated: [HikingPublicationPhotoChoice] = []
  @State private var confirmPhotos = false
  @State private var confirmAfterUpload = false
  @State private var reopeningKey: UUID?
  @ObservedObject private var queue = HikingPublicationCoordinator.shared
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
  @State private var automaticDestination = false
  @State private var path = PublicationPath([])
  @Environment(\.hikingActivityCloudSync) private var cloud
  @Environment(\.dismiss) private var dismiss
  var existing: HikingOwnedRoute?
  var onChange: ((HikingRoutePublicationDraft.Published) -> Void)?
  var presentedAsSheet = false
  var libraryEntry: HikingGPXFiles.Entry?

  private var managing: Bool { draft.published != nil && !editing && draft.submission == nil }
  private var canPublish: Bool {
    validInput && !sending && !previewing && !isLoadingSource && preview != nil
      && readyInput == draft.input && draft.submission == nil && !managing && !operatorLocked
  }
  private var composeTitle: String {
    if let record = initialSource.record, queue.intent(owner: api?.accountID, activity: record.id) != nil {
      return L10n.ui("发布进度")
    }
    if managing { return L10n.ui("管理公开线路") }
    if editing { return L10n.ui("发布新版") }
    return L10n.ui("公开路线")
  }

  var body: some View {
    Group {
      if api?.accountID == nil {
        ContentUnavailableView(
          L10n.ui("登录后发布线路"), systemImage: "person.crop.circle", description: Text(L10n.ui("请先在设置中登录账号。")))
      } else if !initialized || loadedAccount != api?.accountID {
        ProgressView(L10n.ui("正在准备线路…"))
      } else if let api, let cloud,
                case .activity(let record, let session, _) = initialSource,
                let item = queue.intent(owner: api.accountID, activity: record.id) {
        HikingPublicationProgress(activityID: item.activityID, api: api, cloud: cloud, session: session,
                                  reopen: { reopeningKey = item.key })
      } else {
        composer
      }
    }
    .navigationTitle(composeTitle).navigationBarTitleDisplayMode(.inline)
    .toolbarVisibility(.visible, for: .navigationBar)
    .toolbar {
      if presentedAsSheet && (initialSource.record.flatMap { queue.intent(owner: api?.accountID, activity: $0.id) } == nil) {
        ToolbarItem(placement: .cancellationAction) {
          Button(L10n.ui("关闭"), systemImage: "xmark") { dismiss() }.disabled(sending)
        }
      }
    }
    .interactiveDismissDisabled(sending)
    .onChange(of: initialSource.record.flatMap { queue.intent(owner: api?.accountID, activity: $0.id)?.key }) { old, new in
      guard let old, new == nil else { return }
      guard reopeningKey == old, let account = api?.accountID, loadedAccount == account else {
        if presentedAsSheet { dismiss() }
        return
      }
      reopeningKey = nil
      initialized = false
      Task {
        await load()
        guard active(account), let record = initialSource.record,
              queue.intent(owner: account, activity: record.id) == nil else { initialized = true; return }
        if draft.published != nil, !operatorLocked {
          editing = true
          await loadActivity()
        }
        guard active(account) else { return }
        initialized = true
        await prepare()
      }
    }
    .onChange(of:api?.accountID){_,_ in panel=nil;preview=nil;initialized=false;if presentedAsSheet {dismiss()}}
    .task(id: api?.accountID) {
      initialized = false
      await load()
      guard !Task.isCancelled, loadedAccount == api?.accountID else { return }
      initialized = true
      if draft.submission == nil && !managing && (initialSource.record.flatMap { queue.intent(owner: api?.accountID, activity: $0.id) } == nil) {
        if case .gpx = initialSource, draft.input.gpx == nil {
          if let entry = libraryEntry, let owner = loadedAccount {
            do {
              let library = HikingGPXFiles.library(owner: owner)
              let source = try await HikingGPXFiles.open(library.original(entry), entry: entry)
              let doc = try await source.document.normalized(system: entry.system, routesOnly: source.document.tracks.isEmpty)
              let clean = try await HikingGPXFiles.activitySource(doc, name: entry.name, id: entry.id.uuidString)
              guard active(owner), !Task.isCancelled else { return }
              guard let text = String(data: clean.bytes, encoding: .utf8) else { throw HikingGPXDocument.SourceError.invalid }
              let gpx = try await HikingPublicationGPX.restore(text)
              guard active(owner), !Task.isCancelled else { return }
              showSource(gpx)
              draft.input.title = entry.name
              draft.input.routeType = "point_to_point"
              draft.input.includeGPXWaypoints = false
              draft.input.gpxName = entry.name + ".gpx"
              draft.input.gpx = text
              try files?.write(draft)
              await prepare()
            } catch { sourceError = error.localizedDescription }
          } else { importing = true }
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
          automaticDestination = false
          draft.input.destinationId = place.id
          draft.input.destinationRevision = place.revision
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
                if initialSource.record != nil {
                  if let preview, readyInput == draft.input {
                    HikingPublicationContents(preview: preview, choices: photoChoices)
                  } else {
                    Text(L10n.ui("请先补齐线路信息并核对隐藏范围。"))
                  }
                } else {
                  Toggle(
                    L10n.ui("公开 GPX 航点"),
                    isOn: Binding(
                      get: { draft.input.includeGPXWaypoints == true },
                      set: { draft.input.includeGPXWaypoints = $0 }))
                  if !sourceMarkers.isEmpty { HikingGPXMarkerList(markers: sourceMarkers) }
                }
              }
            }
            .navigationTitle(item == .details ? L10n.ui("线路信息") : L10n.ui("公开预览")).navigationBarTitleDisplayMode(
              .inline
            )
            .toolbar {
              ToolbarItem(placement: .confirmationAction) {
                Button(L10n.ui("完成"), systemImage: "checkmark") { panel = nil }
              }
            }
          }
        }
      }
    }
    .fileImporter(
      isPresented: $importing, allowedContentTypes: ["gpx", "kml", "kmz"].compactMap { UTType(filenameExtension: $0) }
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
    .confirmationDialog(L10n.ui("上传后自动发布？"), isPresented: $confirmAfterUpload, titleVisibility: .visible) {
      Button(L10n.ui("上传后自动发布")) { queueActivity() }
      Button(L10n.ui("取消"), role: .cancel) {}
    } message: {
      Text(uploadConfirmation)
    }
    .confirmationDialog(L10n.ui("有 {1} 张照片没有定位", "\(unlocated.count)"), isPresented: $confirmPhotos, titleVisibility: .visible) {
      Button(L10n.ui("保留裁剪，确认随线路公开这些照片")) {
        draft.input.confirmedUnlocatedPhotoIds = unlocated.map { $0.id.uuidString.lowercased() }.sorted()
        Task { await prepare() }
      }
      Button(L10n.ui("取消隐藏，预览完整线路")) {
        draft.input.trimStartM = 0
        draft.input.trimEndM = 0
        draft.input.confirmedUnlocatedPhotoIds = nil
        if automaticDestination && draft.published == nil {
          draft.input.destinationId = nil
          draft.input.destinationName = nil
          draft.input.destinationRevision = nil
        }
        Task { await prepare() }
      }
      Button(L10n.ui("返回核对"), role: .cancel) {}
    } message: {
      Text(L10n.ui("这些照片可能拍于隐藏路段，画面可能暴露位置。选择后会自动更新预览，尚不会发布。"))
    }
    .confirmationDialog(L10n.ui("下架这条线路？"), isPresented: $confirmWithdraw, titleVisibility: .visible) {
      Button(L10n.ui("下架线路"), role: .destructive) { Task { await withdraw() } }
      Button(L10n.ui("取消"), role: .cancel) {}
    } message: {
      Text(L10n.ui("其他人将无法再浏览或下载这条线路。已经下载的副本和你的原始活动会保留。"))
    }
    .confirmationDialog(L10n.ui("从另一份 GPX 创建线路？"), isPresented: $confirmNew, titleVisibility: .visible) {
      Button(L10n.ui("选择文件")) {
        startNewDraft()
        importing = true
      }
      Button(L10n.ui("取消"), role: .cancel) {}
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
      routeID: existing.flatMap { UUID(uuidString: $0.id) }, libraryID: libraryEntry?.id)
  }

  private var composer: some View {
    Form {
      if let pending = draft.submission {
        Section(L10n.ui("等待发布结果")) {
          Label(L10n.ui("正在确认公开状态"), systemImage: "clock.arrow.circlepath")
          Text(L10n.ui("可以先离开，稍后再查看公开结果。")).foregroundStyle(.secondary)
          Button(L10n.ui("再次确认结果")) { Task { await submit(pending.previewID) } }.disabled(sending)
        }
      } else if let published = draft.published, !editing {
        publishedSection(published)
      } else if initialSource.record == nil && draft.input.gpx == nil {
        Section {
          if libraryEntry == nil {
            Button(L10n.ui("选择 GPX 文件"), systemImage: "doc.badge.plus") { importing = true }
          } else if sourceError == nil {
            ProgressView(L10n.ui("正在准备线路…"))
          }
        } footer: {
          Text(L10n.ui("支持 UTF-8 GPX，最多 50 万个轨迹点。选择后将私密上传以生成预览。"))
        }
      } else {
        previewSection
        if !unlocated.isEmpty {
          Section(L10n.ui("请核对 {1} 张无定位照片", "\(unlocated.count)")) {
            Text(L10n.ui("无法判断这些照片是否拍于隐藏路段，请检查画面是否会暴露位置。"))
            ScrollView(.horizontal) {
              LazyHStack {
                ForEach(unlocated) { photo in
                  HikingPublicationPhotoRow(choice: photo, title: L10n.ui("无定位照片"), imageOnly: true)
                }
              }
            }
          }
        }
        Section {
          entry(.details, L10n.ui("线路信息"), "pencil", detailsLabel)
          entry(.destination, L10n.ui("所属地点"), "mappin.and.ellipse", draft.input.destinationName ?? L10n.ui("请选择"))
            .disabled(draft.published != nil)
          entry(.privacy, L10n.ui("隐藏起终点"), "hand.raised", trimLabel).disabled(path.length < 1)
          entry(.contents, initialSource.record == nil ? L10n.ui("GPX 航点") : L10n.ui("公开预览"),
                "photo.on.rectangle", selectionLabel)
          if initialSource.record != nil, let preview, readyInput == draft.input, !preview.photos.isEmpty {
            let byID = Dictionary(photoChoices.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            ScrollView(.horizontal) {
              LazyHStack(spacing: 5) {
                ForEach(preview.photos) { photo in
                  HikingPublicationPhotoRow(choice: byID[photo.id], title: L10n.ui("公开照片"), imageOnly: true)
                }
              }
            }.scrollIndicators(.hidden)
          }
        } footer: {
          VStack(alignment: .leading, spacing: 6) {
            Label(L10n.ui("所有人都能查看和下载图中线路"), systemImage: "globe").foregroundStyle(Color.primary)
            Label(
              initialSource.record == nil ? L10n.ui("原始 GPX 文件不会公开") : L10n.ui("线路、标记点和照片将一起公开。原图和私人笔记仅自己可见。"), systemImage: "lock")
            if initialSource.record != nil {
              Text(L10n.ui("请检查照片中的人脸和门牌。公开照片会移除定位信息。"))
              if draft.input.trimStartM == 0 && draft.input.trimEndM == 0 {
                Label(L10n.ui("未隐藏起终点，请确认位置可以公开。"), systemImage: "exclamationmark.triangle")
                  .foregroundStyle(.orange)
              }
            }
          }.font(.footnote).padding(.top, 3)
        }
        if let preview, readyInput == draft.input {
          ForEach(preview.warnings ?? [], id: \.self) { Text($0).foregroundStyle(.secondary) }
        }
        if initialSource.record == nil && libraryEntry == nil { Button(L10n.ui("更换 GPX 文件")) { importing = true } }
        if let record = initialSource.record, record.seconds > 0,
          record.distanceMeters / Double(record.seconds) > 5
        {
          Label(L10n.ui("平均速度明显高于通常徒步速度，请核对轨迹和难度。"), systemImage: "exclamationmark.triangle")
            .foregroundStyle(.orange)
        }
      }
      if let sourceError { Text(sourceError).foregroundStyle(.secondary) }
      if let actionError { Text(actionError).foregroundStyle(.red) }
      if let draftError { Text(draftError).foregroundStyle(.red) }
      if sending { ProgressView(L10n.ui("正在确认…")) }
    }
    .disabled(sending || previewing || isLoadingSource)
    .safeAreaInset(edge: .bottom) {
      if !managing && draft.submission == nil && (initialSource.record != nil || draft.input.gpx != nil) {
        Button {
          if sourceError != nil, initialSource.record != nil {
            Task { await loadActivity(); await prepare() }
          } else if !unlocated.isEmpty {
            confirmPhotos = true
          } else if canPublish, let preview {
            if let record = initialSource.record {
              if let cloud, cloud.activityState(for: record)?.trackFileID != nil,
                 cloud.activityState(for: record)?.isPending == false,
                 !cloud.photoProgress(for: record).isPending {
                queueActivity()
              } else {
                confirmAfterUpload = true
              }
            } else { Task { await submit(preview.id) } }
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
              ProgressView(L10n.ui("正在生成预览…"))
            } else if sending {
              ProgressView(L10n.ui("正在发布…"))
            } else {
              Text(
                canPublish
                  ? (editing ? L10n.ui("公开新版") : L10n.ui("确认公开"))
                  : sourceError != nil && initialSource.record != nil ? L10n.ui("重新读取活动")
                  : !unlocated.isEmpty ? L10n.ui("核对无定位照片")
                  : draft.input.destinationId == nil ? L10n.ui("选择所属地点") : !validInput ? L10n.ui("补充线路信息") : L10n.ui("重试"))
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
      ["out_and_back": L10n.ui("往返"), "loop": L10n.ui("环线"), "point_to_point": L10n.ui("单程")][draft.input.routeType] ?? ""
    let difficulty = HikingRouteDifficulty(rawValue: draft.input.difficulty)?.title ?? L10n.ui("请选择难度")
    return difficulty + " · " + (type.isEmpty ? L10n.ui("请选择走法") : type)
  }
  private var trimLabel: String {
    let a = draft.input.trimStartM ?? 0
    let b = draft.input.trimEndM ?? 0
    return a == b ? (a == 0 ? L10n.ui("不隐藏") : L10n.ui("各 {1} m", "\(a)")) : "\(a) / \(b) m"
  }
  private var selectionLabel: String {
    if initialSource.record == nil {
      return draft.input.includeGPXWaypoints == true ? L10n.ui("公开 {1} 个", "\(sourceMarkers.count)") : L10n.ui("不公开")
    }
    guard let preview, readyInput == draft.input else { return L10n.ui("待核对") }
    return L10n.ui("{1} 个标记点 · {2} 张照片", "\(preview.waypoints.count)", "\(preview.photos.count)")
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
            Text(L10n.ui("私密原图")).font(.caption).padding(8).background(.regularMaterial, in: Capsule())
              .padding(8)
          }
      }
      LabeledContent(
        draft.input.title,
        value: preview.map { String(format: "%.2f km", $0.distanceM / 1000) } ?? L10n.ui("待预览")
      ).font(.headline)
    }
  }

  private func prepare() async {
    guard let api, let account = loadedAccount, !previewing, !isLoadingSource, !sending, !managing,
      draft.submission == nil,
      local != nil || draft.input.gpx != nil
    else { return }
    if readyInput == draft.input, preview != nil { return }
    if automaticDestination, let old = readyInput, draft.published == nil,
       old.trimStartM != draft.input.trimStartM || old.trimEndM != draft.input.trimEndM {
      draft.input.destinationId = nil
      draft.input.destinationName = nil
      draft.input.destinationRevision = nil
      matches = []
    }
    previewing = true
    preview = nil
    readyInput = nil
    actionError = nil
    defer { previewing = false }
    if path.lines.isEmpty { path = PublicationPath(sourceLines) }
    unlocated = []
    if draft.input.trimStartM == nil { draft.input.trimStartM = 0 }
    if draft.input.trimEndM == nil { draft.input.trimEndM = 0 }
    if draft.input.destinationId == nil {
      let lines = path.cropped(start: draft.input.trimStartM ?? 0, end: draft.input.trimEndM ?? 0)
      let candidates = try? await api.candidates(segments: HikingGeometry.preview(lines).lines)
      guard active(account) else { return }
      matches = candidates?.items ?? []
      if let candidate = matches.first(where: { $0.id == candidates?.suggestedDestinationId })
      {
        automaticDestination = true
        draft.input.destinationId = candidate.id
        draft.input.destinationRevision = candidate.destination.revision
        draft.input.destinationName = candidate.destination.name
        if let record=initialSource.record,draft.input.title==record.activity {
            draft.input.title = record.activity == "徒步" ? L10n.joining([candidate.destination.name, L10n.ui(record.activity)]) : record.activity
        }
      }
    }
    guard validInput, let id = draft.input.destinationId else { return }
    if let local {
      let photos = local.unlocatedPhotos(for: draft.input)
      if !photos.isEmpty && photos.map({ $0.id.uuidString.lowercased() }).sorted() != draft.input.confirmedUnlocatedPhotoIds {
        unlocated = photos
        return
      }
    }
    let snapshot = draft.input
    do {
      let value: HikingRoutePublicationPreview
      if let local {
        value = try local.preview(snapshot)
      } else {
        value = try await api.publicationPreview(input: snapshot, destinationID: id,
            published: draft.published, replacing: draft.lastPreviewID)
      }
      guard active(account), snapshot == draft.input else { return }
      preview = value
      if initialSource.record == nil { draft.lastPreviewID = value.id }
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
      Section(L10n.ui("线路资料")) {
        TextField(L10n.ui("线路名称"), text: $draft.input.title)
        TextField(L10n.ui("线路说明（可选）"), text: $draft.input.description, axis: .vertical)
          .lineLimit(2...5)
        Picker(L10n.ui("难度"), selection: $draft.input.difficulty) {
          if initialSource.record != nil { Text(L10n.ui("请选择")).tag("") }
          ForEach(HikingRouteDifficulty.allCases) { Text($0.title).tag($0.rawValue) }
        }
        Picker(L10n.ui("走法"), selection: $draft.input.routeType) {
          if initialSource.record != nil { Text(L10n.ui("请选择")).tag("") }
          Text(L10n.ui("往返")).tag("out_and_back")
          Text(L10n.ui("环线")).tag("loop")
          Text(L10n.ui("穿越")).tag("point_to_point")
        }
        Picker(L10n.ui("完整度"), selection: $draft.input.coverage) {
          Text(L10n.ui("部分线路")).tag("partial")
          Text(L10n.ui("完整线路")).tag("complete")
        }
        TextField(L10n.ui("预计分钟数（可选）"), value: $draft.input.estimatedDurationMinutes, format: .number)
          .keyboardType(.numberPad)
      }
    }
    .disabled(sending)
  }

  private func publishedSection(_ route: HikingRoutePublicationDraft.Published) -> some View {
    Section(L10n.ui("发布状态")) {
      Label(
        route.withdrawn ? L10n.ui("线路已下架") : L10n.ui("线路已公开"),
        systemImage: route.withdrawn ? "eye.slash" : "checkmark.circle"
      )
      .foregroundStyle(route.withdrawn ? Color.secondary : Color.green)
      LabeledContent(L10n.ui("线路版本"), value: L10n.ui("第 {1} 版", "\(route.versionNo)"))
      if let details = publishedDetails, let lines = details.geometry?.lines {
        PublicationMap(lines: lines).frame(height: 160).listRowInsets(EdgeInsets())
        Text(details.title).font(.headline)
      }
      if operatorLocked {
        Text(L10n.ui("该线路由管理员下架，无法自行重新发布。"))
      } else if route.withdrawn {
        Button(L10n.ui("编辑并重新发布")) {
          editing = true
          Task {
            if initialSource.record != nil {await loadActivity()}
            await prepare()
          }
        }
      } else {
        if let api, let publishedDetails {
          NavigationLink(L10n.ui("查看公开线路")) {
            HikingPublishedRouteView(api: api, initial: publishedDetails)
          }
        }
        Button(L10n.ui("编辑并发布新版")) {
          editing = true
          Task {
            if initialSource.record != nil {await loadActivity()}
            await prepare()
          }
        }
        Button(L10n.ui("下架线路"), role: .destructive) { confirmWithdraw = true }
          .disabled(sending)
      }
      if case .gpx = initialSource, existing == nil, libraryEntry == nil {
        Button(L10n.ui("从另一份 GPX 创建线路")) { confirmNew = true }
      }
    }
  }

  private var validInput: Bool {
    let input = draft.input
    let title = input.title.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimStart = input.trimStartM ?? 0
    let trimEnd = input.trimEndM ?? 0
    let minutesOK = input.estimatedDurationMinutes.map { (1...10_080).contains($0) } ?? true
    guard (1...120).contains(title.unicodeScalars.count), input.description.unicodeScalars.count <= 4_000,
      HikingRouteDifficulty(rawValue: input.difficulty) != nil,
      ["out_and_back", "loop", "point_to_point"].contains(input.routeType),
      input.destinationId != nil, minutesOK,
      (0...1_000_000).contains(trimStart), (0...1_000_000).contains(trimEnd)
    else { return false }
    switch initialSource {
    case .activity: return sourceError == nil && local != nil && path.length > 0
    case .gpx:
      return input.gpx != nil && sourceLines.contains { $0.count >= 2 }
        && (input.includeGPXWaypoints == false || sourceMarkers.count <= 1000)
    }
  }

  private func load() async {
    guard let api, let account = api.accountID else {
      loadedAccount = nil
      draft = .init()
      sourceLines = []
      sourceMarkers = []
      preview = nil
      return
    }
    operatorLocked = false
    automaticDestination = false
    local = nil
    matches = []
    path = PublicationPath([])
    readyInput = nil
    loadedAccount = account
    if let record = initialSource.record, queue.intent(owner: account, activity: record.id) != nil {
      return
    }
    draft = .init()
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
        draft.input.title = record.activity == "徒步" ? L10n.joining([destination?.name, L10n.ui(record.activity)].compactMap { $0 }) : record.activity
        draft.input.routeType = "point_to_point"
        draft.input.difficulty = HikingRouteDifficulty.moderate.rawValue
        draft.input.destinationId = destination?.id
        draft.input.destinationName = destination?.name
      }
    } catch {
      draftError = L10n.ui("无法读取本机草稿。{1}", "\(error.localizedDescription)")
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
        if let trim = existing.trim, trim.count == 2 {
          draft.input.trimStartM = Int(trim[0])
          draft.input.trimEndM = Int(trim[1])
        }
      }
      if draft.input.destinationId != existing.route.destinationId {
        draft.input.destinationRevision = nil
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
    guard api?.accountID != nil,
          case .activity(let record, let session, _) = initialSource,
          let cloud, !isLoadingSource else { return }
    isLoadingSource = true
    defer { isLoadingSource = false }
    unlocated = []
    draft.input.confirmedUnlocatedPhotoIds = nil
    local = nil
    path = PublicationPath([])
    preview = nil
    readyInput = nil
    sourceError = nil
    let state = cloud.activityState(for: record)
    do {
      sourceLines = session.segments(for: record)
      let source = try HikingLocalPublication(record: record, session: session, lines: sourceLines, state: state)
      guard source.points.count <= 1_000, source.photos.count <= 1_000 else {
        sourceError = Self.publicationMessage(DestinationAPIError.http(422, "ACTIVITY_CONTENT_LIMIT"))
        return
      }
      local = source
      path = source.path
      guard path.length > 0 else {
        sourceError = L10n.ui("这次活动没有可绘制的轨迹，无法发布。")
        return
      }
      if state?.hasConflict == true || state?.deleted == true {
        sourceError = L10n.ui("活动在其他设备上有更新，请先核对同步冲突。")
      }
    } catch {
      if local == nil { sourceError = L10n.ui("无法读取活动轨迹或照片，请检查本机记录。") }
    }
  }

  private var uploadConfirmation: String {
    guard let record = initialSource.record, let cloud, let preview else { return "" }
    let p = cloud.photoProgress(for: record)
    let remaining = max(0, p.total - p.uploaded)
    let photos = remaining > 0 ? L10n.ui("还有 {1} 张照片待上传。", "\(remaining)") : ""
    return L10n.ui("{1}仅授权上传本次活动，不改变自动备份设置。完成后自动公开线路、{2} 个标记点和 {3} 张照片。", "\(photos)", "\(preview.waypoints.count)", "\(preview.photos.count)")
  }

  private func queueActivity() {
    guard let api, let account = api.accountID, let cloud, let local,
          case .activity(let record, let session, _) = initialSource,
          let preview, canPublish, let files else { return }
    do {
      try cloud.enrollForPublication(record)
      guard let state = cloud.activityState(for: record), !state.hasConflict, !state.deleted,
            state.ownerID == account,
            local.revision == nil || state.localRevision == local.revision,
            (state.serverRevision == local.remoteRevision || state.serverRevision == local.remoteRevision + 1),
            let store = session.store,
            HikingLocalPublication.digest(try store.segments(for: record.id)) == HikingLocalPublication.digest(sourceLines)
      else { throw DestinationAPIError.http(409, "ROUTE_SOURCE_CHANGED") }
      let frozen = try store.frozenActivityUpload(ownerID: account, activityID: local.source)
      let target = HikingPublicationIntent.targetRevision(server: state.serverRevision, local: state.localRevision,
                                                          acknowledged: state.ackedRevision, frozen: frozen?.localRevision)
      let hashes = cloud.photoItems(for: record).reduce(into: [UUID: String]()) { result, photo in
        result[photo.id] = photo.sha256
      }
      let intent = HikingPublicationIntent(
        account: account, activityID: local.source, key: UUID(), title: preview.title,
        phase: state.isPending ? .waitingSync : .prepared,
        input: draft.input, previous: draft.published, localRevision: state.localRevision,
        sourceRevision: target,
        trackHash: HikingLocalPublication.digest(sourceLines),
        scope: HikingPublicationScope(preview),
        approvedPhotoHashes: hashes)
      try files.write(draft)
      try queue.enqueue(intent, api: api, cloud: cloud, session: session)
      if presentedAsSheet { dismiss() }
    } catch {
      actionError = L10n.ui("无法保存发布请求。请检查本机空间和活动同步状态，重新预览后再试。")
      readyInput = nil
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
      submission = .init(previewID: previewID, key: previewID)
    } else {
      return
    }
    var performing = draft
    performing.submission = submission
    do { try files.write(performing) } catch {
      actionError = L10n.ui("无法保存发布请求，请释放本机空间后重试。")
      return
    }
    draft = performing
    sending = true
    actionError = nil
    defer { sending = false }
    do {
      let response = try await api.publishGPX(submission)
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
        if existing == nil && libraryEntry == nil { try files.write(.init()) }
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
          actionError = L10n.ui("无法更新本机草稿。请保留当前页面后重试。")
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
      L10n.ui("该预览已经发布，请到公开线路中管理。")
    case DestinationAPIError.http(409, "REVISION_CONFLICT"):
      L10n.ui("线路已在其他设备更新，请关闭并刷新后再编辑。")
    case DestinationAPIError.http(403, "ROUTE_WITHDRAWN_BY_OPERATOR"):
      L10n.ui("该线路由管理员下架，暂时不能发布。")
    case DestinationAPIError.http(409, "ROUTE_SOURCE_CHANGED"):
      L10n.ui("活动的云端版本有变化，请按最新版本重新预览。")
    case DestinationAPIError.http(409, "ROUTE_DESTINATION_CHANGED"):
      L10n.ui("目的地有变化，请重新选择地点并生成预览。")
    case DestinationAPIError.http(422, "ACTIVITY_CONTENT_LIMIT"):
      L10n.ui("单次活动最多可发布 1000 个标记点和 1000 张照片，完整记录已保留在本机。")
    case DestinationAPIError.http(422, "INVALID_ROUTE_WAYPOINT"):
      L10n.ui("部分标记点距离轨迹过远，请返回记录核对位置。")
    case DestinationAPIError.http(422, "ROUTE_PHOTO_POSITION_REQUIRED"),
         DestinationAPIError.http(422, "ROUTE_PHOTO_CONFIRMATION_MISMATCH"):
      L10n.ui("照片位置已变化，请重新读取活动并核对无定位照片。")
    case DestinationAPIError.http(422, "TRIM_REMOVES_ROUTE"):
      L10n.ui("裁剪后没有剩余轨迹，请减少移除的米数。")
    case DestinationAPIError.http(422, "GPX_TOO_MANY_WAYPOINTS"):
      L10n.ui("一条线路最多可公开 1000 个航点。请精简 GPX 文件，或关闭「公开 GPX 航点」后重新预览。")
    case DestinationAPIError.http(403, _): L10n.ui("没有权限公开这条线路，请核对账号。")
    case DestinationAPIError.http(422, _): L10n.ui("线路信息不完整，请核对轨迹、地点和照片。")
    case DestinationAPIError.http: L10n.ui("暂时无法准备线路，已保留草稿，请稍后重试。")
    default: L10n.ui("暂时无法准备线路，已保留草稿，请稍后重试。")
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
    preview?.thumbnailChoices(local: local?.photos ?? []) ?? []
  }
}
