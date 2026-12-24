import SwiftUI
import CoreLocation
import MapKit

struct HikingSavedActivityView: View {
    @ObservedObject var session: HikingRecordingSession
    let record: HikingSavedRecord
    let onOpenRecording: () -> Void
    var onDeleted: (() -> Void)?
    var localPreview = false
    @State private var proposedDeletion: HikingSavedRecord?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.destinationAPI) private var destinationAPI
    @Environment(\.hikingPlanningActions) private var planning
    @Environment(\.hikingActivityCloudSync) private var cloud
    @ObservedObject private var publicationQueue = HikingPublicationCoordinator.shared
    @State private var showPublisher=false
    @State private var publication:HikingOwnedRoute?
    @State private var publicationNote:String?
    @State private var lookupError=false
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var profile:HikingElevationProfile?
    @State private var places: [HikingPlaceActivity] = []
    @State private var assignedDestination: HikingActivityDestination?
    @State private var publishedReference: HikingPublishedReference?
    @State private var showDestinationPicker = false
    @State private var review: HikingReview?
    @State private var segments: [[CLLocationCoordinate2D]] = []
    @State private var mapSamples: [[HikingMapSample]] = []
    @State private var signalGaps = 0
    @State private var mapMode: HikingMapMode = .normal
    @State private var waypoints: [HikingWaypoint] = []
    @State private var selectedWaypoint: HikingWaypoint?
    @State private var selectedMapWaypoint: HikingWaypoint?
    @State private var selectedCluster: HikingWaypointGroup?
    @State private var editing = false
    @State private var editingPhotos = false
    @State private var albumValue = HikingReview()
    @State private var importing = false
    @State private var albumError: String?
    @State private var mapPanel = false
    @State private var openRecorderAfterMap = false
    private struct MapPreview: Identifiable {
        let id: String
        let elevation: HikingElevationProfile
    }
    @State private var mapPreview: MapPreview?
    @State private var showSaveFeedback = false
    @Namespace private var photoTransition
    @State private var showPhotos = false
    @State private var source: HikingLocalPublication?
    @State private var input = HikingRoutePublicationInput()
    @State private var suggested: HikingActivityDestination?
    @State private var editingTitle = false
    @State private var titleDraft = ""
    @State private var privacy = false
    @State private var submitting = false
    @State private var withdrawal = false
    @State private var withdrawalKey = UUID()
    @State private var checkUnknown = false
    @State private var quickError: String?
    @State private var cropped: HikingRoutePublicationPreview?
    @State private var visiblePhotos: [HikingPublicationPhotoChoice] = []
    @State private var matchID = UUID()
    @State private var showDetails = false
    @State private var loadedOwner: Int64?
    @State private var draftFailed = false
    @State private var photoPage = 0
    @State private var readError: String?

    private var pending: HikingPublicationIntent? {
        publicationQueue.intent(owner: destinationAPI?.accountID, activity: record.id)
    }

    private var live: Bool { publication?.status == "published" }
    private var trimmed: Bool { (input.trimStartM ?? 0) > 0 || (input.trimEndM ?? 0) > 0 }
    private var destination: HikingActivityDestination? { assignedDestination ?? suggested }
    private var files: HikingRoutePublicationFiles? {
        guard let account = destinationAPI?.accountID, let id = UUID(uuidString: record.id) else { return nil }
        return HikingRoutePublicationFiles(accountID: account, activityID: id)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero.clipShape(.rect(cornerRadius:24)).padding(.horizontal,16)
                VStack(alignment: .leading, spacing: 16) {
                    headline
                    keyMetrics
                    HikingReplayEntry(record: record, title: displayedTitle, lines: segments, samples: mapSamples,
                                      start: input.trimStartM ?? 0, end: input.trimEndM ?? 0,
                                      unavailable: draftFailed || (trimmed && source == nil))
                    HikingTrackQualityNotice(gaps: signalGaps, health: record.statsVersion == "healthkit")
                    photoStrip
                    if !localPreview { publicationCard }
                    DisclosureGroup(isExpanded: $showDetails) {
                        VStack(alignment: .leading, spacing: 16) {
                            activityData
                        }.padding(.vertical, 14)
                    } label: {
                        Label("更多活动数据", systemImage: "chart.xyaxis.line").foregroundStyle(.primary).frame(minHeight: 44)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
            }
        }
        .background(Color(uiColor:.systemGroupedBackground))
        .sheet(isPresented:$showPublisher,onDismiss:{ Task{await checkPublication()} }){
            NavigationStack{
                HikingRoutePublicationView(initialSource:.activity(record,session,assignedDestination),
                    existing:publication,onChange:{result in
                        publicationNote=result.withdrawn ? "已下架，原始活动仍保留":"发布成功，原活动仍仅自己可见"
                    },presentedAsSheet:true)
            }.presentationDragIndicator(.visible)
        }
        .navigationTitle("活动详情").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if !localPreview, record.pointCount > 1 {
                        NavigationLink {
                            ActivityRouteBuilder(session: session, record: record, openRecording: onOpenRecording)
                        } label: { Label("生成或查看线路", systemImage: "map") }
                    }
                    Button("编辑活动相册", systemImage: "photo.on.rectangle") { editingPhotos = true }
                        .accessibilityIdentifier("history.addPhotos").disabled(pending != nil)
                    Button(review == nil ? "添加评价" : "编辑评价", systemImage: "star") { editing = true }
                        .disabled(pending != nil)
                    if record.pointCount > 0 || !waypoints.isEmpty {
                        NavigationLink { HikingActivityGPXExport(session: session, record: record) } label: {
                            Label("导出 GPX", systemImage: "square.and.arrow.up")
                        }
                    }
                    if destinationAPI != nil && pending == nil && publication == nil {
                        Button("更改所属地点", systemImage: "mappin") { showDestinationPicker = true }
                    }
                    if publication != nil || pending != nil {
                        Button("管理公开线路", systemImage: "globe") { showPublisher = true }
                    }
                    Divider()
                    Button("删除这次活动", systemImage: "trash", role: .destructive) { proposedDeletion = record }
                } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("活动操作")
            }
        }
        .modifier(HikingActivityDeletion(session: session, proposed: $proposedDeletion) {
            if let onDeleted { onDeleted() } else { dismiss() }
        })
        .sheet(isPresented: $privacy, onDismiss: applyPrivacy) {
            if let source { NavigationStack { PublicationPrivacy(path: source.path, input: $input) } }
        }
        .alert("线路名称", isPresented: $editingTitle) {
            TextField("线路名称", text: $titleDraft)
            Button("保存") {
                input.title = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                saveInput()
            }.disabled(titleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || titleDraft.unicodeScalars.count > 120)
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("撤回公开线路？", isPresented: $withdrawal, titleVisibility: .visible) {
            Button("撤回线路", role: .destructive) { Task { await withdraw() } }
            Button("取消", role: .cancel) {}
        } message: { Text("停止公开浏览和下载，保留你的原始记录。") }
        .sheet(isPresented: $checkUnknown) { unknownSheet }
        .task(id: matchID) { await matchDestination() }
        .task(id: destinationAPI?.accountID) {
            publication=nil;publicationNote=nil;showPublisher=false
            places = []
            suggested = nil
            input = .init()
            loadedOwner = destinationAPI?.accountID
            prepareSource(reset: true)
            await checkPublication()
            guard !Task.isCancelled else { return }
            guard let api = destinationAPI, api.accountID != nil else { return }
            var cursor: String?
            repeat {
                guard let page = try? await api.placeActivities(activity: record.id, cursor: cursor),
                      !Task.isCancelled else { break }
                places += page.items
                cursor = page.nextCursor
            } while cursor != nil
        }
        .task(id: publicationQueue.completion) {
            if publicationQueue.completion > 0 { await checkPublication() }
        }
        .task(id: record.id) {
            profile=try? session.store?.elevationProfile(for:record.id)
            segments = session.segments(for: record)
            waypoints = session.waypoints(for: record)
            mapSamples = (try? session.store?.mapSamples(for: record.id)) ?? []
            signalGaps = mapSamples.filter { $0.first?.segmentReason == "signal_recovered" }.count
            loadReview()
            publishedReference = try? session.store?.readPublishedReference(for: record.id)
        }
        .overlay(alignment: .bottom) {
            if showSaveFeedback {
                Label("评价已保存到本机", systemImage: "checkmark.circle.fill")
                    .font(.headline).padding(.vertical, 12).padding(.horizontal, 20)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 16).allowsHitTesting(false)
            }
        }
        .task(id: showSaveFeedback) {
            guard showSaveFeedback else { return }
            UIAccessibility.post(notification: .announcement, argument: "评价已保存到本机")
            do {
                try await Task.sleep(for: .seconds(2))
                showSaveFeedback = false
            } catch { }
        }
        .sheet(isPresented: $showDestinationPicker) {
            HikingActivityDestinationPicker(segments: publicLines, current: destination) { value in
                guard let store = session.store else { throw HikingReviewError.unavailable }
                try store.saveDestination(value, for: record.id)
                assignedDestination = try store.destination(for: record.id)
                suggested = nil
                applyDestination(assignedDestination)
                saveInput()
                cloud?.wake()
            }
        }
        .sheet(isPresented: $editing, onDismiss: loadReview) {
            HikingReviewEditorView(session: session, record: record,
                                   onClose: { editing = false }, onSaved: {
                                       editing = false
                                       showSaveFeedback = true
                                   })
                .presentationDetents([.large])
        }
        .sheet(item: $selectedWaypoint) { point in
            HikingWaypointDetail(waypoint: point)
        }
        .sheet(isPresented: $editingPhotos, onDismiss: loadReview) {
            NavigationStack {
                ScrollView {
                    HikingReviewPhotosView(session: session, record: record, review: $albumValue,
                                           isImporting: $importing, onImport: persistAlbum)
                        .padding()
                }
                .navigationTitle("活动相册")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { editingPhotos = false }.disabled(importing)
                    }
                }
                .alert("照片未能保存", isPresented: Binding(get: { albumError != nil }, set: { if !$0 { albumError = nil } })) {
                    Button("好") {}
                } message: { Text(albumError ?? "") }
            }
            .interactiveDismissDisabled(importing)
            .presentationDetents([.medium, .large])
        }
        .fullScreenCover(item: $mapPreview, onDismiss: {
            if openRecorderAfterMap {
                openRecorderAfterMap = false
                onOpenRecording()
            }
        }) { preview in
            NavigationStack {
                routeMap(interactive: true)
                    .overlay(alignment: .topLeading) {
                        HikingMapLegend(mode: $mapMode,
                                        hasSpeed: mapSamples.contains { $0.compactMap(\.timestamp).count > 1 },
                                        hasAltitude: mapSamples.contains { $0.contains { $0.altitude != nil } })
                            .padding(12)
                    }
                    .navigationTitle("活动轨迹").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { mapPreview = nil } } }
            }
            .onAppear { mapPanel = true }
            .sheet(isPresented: $mapPanel) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if !localPreview, segments.contains(where: { $0.count >= 2 }) {
                            Button(session.canResume ? "沿此路线走" : "再走一次") {
                                session.selectReference(record)
                                guard session.referenceRecordID == record.id else {
                                    replayError = session.locationMessage
                                    return
                                }
                                leaveMapForRecorder()
                            }.buttonStyle(.borderedProminent).tint(.green).foregroundStyle(.black)
                        }
                        if session.canResume {
                            Button("返回当前活动", action: leaveMapForRecorder)
                        }
                        Button("关闭地图") { mapPreview = nil }
                        metrics
                        HikingTrackQualityNotice(gaps: signalGaps, health: record.statsVersion == "healthkit")
                        HikingElevationChart(profile: preview.elevation)
                    }.frame(maxWidth: .infinity).padding()
                }
                .presentationDetents([.height(132), .medium])
                .presentationBackgroundInteraction(.enabled)
                .presentationDragIndicator(.visible)
                .interactiveDismissDisabled()
                .sheet(item: $selectedMapWaypoint) { HikingWaypointDetail(waypoint: $0) }
                .sheet(item: $selectedCluster) { HikingWaypointClusterDetail(group: $0) }
                .alert("无法设置参考线路", isPresented: Binding(get: { replayError != nil }, set: { if !$0 { replayError = nil } })) {
                    Button("好") {}
                } message: { Text(replayError ?? "") }
            }
        }
        .imagePreviewPresentation(isPresented: $showPhotos, sourceID: photoPage, in: photoTransition) {
            let photos = visiblePhotos
            let urls = photos.map(originalURL)
            UnifiedFilePreview(count: urls.count, startIndex: photoPage, thumbnail: { index in
                guard let url = urls[index] else { return nil }
                return await HikingWaypointThumbnail.mapImage(at: url)
            }) { index, files in
                guard let url = urls[index] else { throw CocoaError(.fileNoSuchFile) }
                var caption = "活动照片 \(index + 1)"
                if let marker = photos[index].waypointID {
                    if let point = waypoints.first(where: { $0.id == marker.uuidString }), !point.note.isEmpty {
                        caption = point.note
                    }
                } else if let text = try? String(contentsOf: url.deletingLastPathComponent().appendingPathComponent("caption.txt"), encoding: .utf8),
                          !text.isEmpty {
                    caption = text
                }
                return try await files.image(at: url, title: caption)
            }
        }
    }

    @State private var replayError: String?

    private func leaveMapForRecorder() {
        openRecorderAfterMap = true
        mapPreview = nil
    }

    private func persistAlbum() -> Bool {
        do {
            try session.saveAlbum(albumValue, for: record)
            return true
        } catch {
            albumError = error.localizedDescription
            loadReview()
            return false
        }
    }

    private func loadReview() {
        do {
            review = try session.review(for: record)
            albumValue = try session.album(for: record).applying(to: HikingReview())
            readError = nil
            prepareSource(reset: source == nil)
        } catch { readError = error.localizedDescription }
    }

    private func checkPublication() async {
        guard let api = destinationAPI, let account = api.accountID else { return }
        lookupError = false
        if let cloud, let id = UUID(uuidString: record.id) {
            await publicationQueue.restore(api: api, cloud: cloud, session: session, activity: id)
        }
        do{
            let result=try await api.ownedRoutes(activity:record.id)
            guard account==destinationAPI?.accountID,!Task.isCancelled else{return}
            publication=result.items.first(where:{$0.status=="published"}) ?? result.items.first
            if let result = publication, let trim = result.trim, trim.count == 2, pending == nil {
                input.trimStartM = Int(trim[0])
                input.trimEndM = Int(trim[1])
                updatePreview()
            }
        } catch {
            if account == destinationAPI?.accountID && !Task.isCancelled { lookupError = true }
        }
    }
    @ViewBuilder private var hero: some View {
        if trimmed, let source {
            PublicationMap(lines: source.path.cropped(start: input.trimStartM ?? 0, end: input.trimEndM ?? 0),
                           points: cropped?.waypoints ?? [])
                .frame(height: 236).overlay { Button { privacy = true } label: { Color.clear.contentShape(Rectangle()) }
                    .accessibilityLabel("查看隐私裁剪").disabled(pending != nil || live) }
        } else if !segments.isEmpty || !waypoints.isEmpty {
            routeMap(interactive: false).frame(height: 236).overlay { openMapButton }
        } else {
            ContentUnavailableView("尚无轨迹点", systemImage: "map")
                .frame(maxWidth: .infinity).frame(height: 148).background(.quaternary.opacity(0.5))
        }
    }

    private var openMapButton: some View {
        Button {
            do {
                guard let store = session.store else { throw HikingReviewError.unavailable }
                mapPreview = MapPreview(id: record.id, elevation: try store.elevationProfile(for: record.id))
            } catch { readError = error.localizedDescription }
        } label: {
            Color.clear.overlay(alignment: .bottomTrailing) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .padding(8).background(.regularMaterial, in: Circle()).padding(7)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("查看活动轨迹")
    }

    private func routeMap(interactive: Bool) -> some View {
        HikingSavedRouteMap(segments: segments, waypoints: waypoints, interactive: interactive,
                            onSelect: { selectedMapWaypoint = $0 },
                            onCluster: { points in
                                selectedCluster = HikingWaypointGroup(members: points)
                            }, samples: mapSamples, mode: interactive ? mapMode : .normal, bottomInset: interactive ? 160 : 0)
            .id(record.id)
            .allowsHitTesting(interactive)
    }

    @ViewBuilder private func pointIcon(_ point: HikingWaypoint) -> some View {
        if let url = point.photoURL {
            HikingWaypointThumbnail(url: url)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white, lineWidth: 2))
                .shadow(radius: 2)
        } else {
            Image(systemName: point.symbol).font(.headline)
                .foregroundStyle(.white).frame(width: 42, height: 42)
                .background(Color(uiColor: HikingWaypointAnnotation.tint(for: point.symbol)), in: Circle())
        }
    }

    private var waypointList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider().padding(.vertical, 4)
            Text("沿途标记 · " + String(waypoints.count)).font(.title3.bold())
            ForEach(waypoints) { point in
                Button { selectedWaypoint = point } label: {
                    HStack(spacing: 12) {
                        pointIcon(point)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(point.title).font(.headline)
                            Text(point.createdAt.formatted(date: .omitted, time: .standard))
                                .font(.caption).foregroundStyle(.secondary)
                            if !point.note.isEmpty { Text(point.note).lineLimit(1).font(.subheadline) }
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private var reviewSummary: some View {
        if let readError {
            Text("无法读取本地评价：\(readError)").foregroundStyle(.secondary)
            Button("重新读取", action: loadReview)
        } else {
            if let review {
                HStack(spacing: 5) {
                    ForEach(1...5, id: \.self) { n in
                        Image(systemName: "star.fill").foregroundStyle(n <= review.rating ? Color.primary : Color.gray.opacity(0.22))
                    }
                }.accessibilityElement(children: .ignore).accessibilityLabel("评分 \(review.rating) / 5")
                if !review.reasons.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack { reasonChips(review) }
                        VStack(alignment: .leading) { reasonChips(review) }
                    }
                }
                if !review.notes.isEmpty { Text(review.notes).textSelection(.enabled) }
                summaryLine("难度", [review.difficulty].compactMap { $0 })
                summaryLine("路况", review.conditions.sorted())
                summaryLine("通行", review.access.sorted())
                summaryLine("停车", [review.parkingCost, review.parkingSize].compactMap { $0 })
            }
            Button { editing = true } label: {
                Label(review == nil ? "添加评价" : "编辑评价", systemImage: "square.and.pencil")
            }.disabled(pending != nil).accessibilityIdentifier("history.editReview")
        }
    }

    private func reasonChips(_ review: HikingReview) -> some View {
        ForEach(review.reasons.sorted(), id: \.self) { reason in
            Text(reason).font(.caption).fixedSize().padding(.horizontal, 9).padding(.vertical, 6)
                .overlay(Capsule().stroke(.quaternary))
        }
    }

    @ViewBuilder private func summaryLine(_ title: String, _ values: [String]) -> some View {
        if !values.isEmpty { Text("\(title) · \(values.joined(separator: "、"))").font(.subheadline) }
    }

    private var metrics:some View {
        VStack(spacing:16){keyMetrics;additionalMetrics}
    }
    private var keyMetrics:some View {
        let duration=Duration.seconds(record.seconds).formatted(.time(pattern:.hourMinuteSecond))
        return LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:dynamicType.isAccessibilitySize ? 1:3),spacing:8){
            metric(String(format:"%.2f km",record.distanceMeters/1000),"距离")
            metric(record.ascentText,"累计爬升")
            metric(duration,"有效用时")
        }
    }
    @ViewBuilder private var activityData: some View {
        if let profile,!profile.samples.isEmpty {
            VStack(alignment:.leading,spacing:8){
                Text("海拔变化").font(.headline)
                HikingElevationChart(profile:profile).frame(height:100)
            }.padding().background(.background,in:.rect(cornerRadius:22))
        }
        if destinationAPI != nil || assignedDestination != nil {
            Button { showDestinationPicker = true } label: {
                LabeledContent("主要地点", value: destination?.name ??
                    (assignedDestination == nil ? places.first(where: { $0.placeMatch.primary })?.name : nil)
                    ?? "选择地点")
            }.buttonStyle(.plain).disabled(pending != nil || publication != nil)
            ForEach(places) { item in
                let match = item.placeMatch
                if match.startHit || match.endHit || match.via {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name).font(.headline)
                        Text(match.summary).font(.subheadline).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        if let publishedReference {
            LabeledContent("参考线路", value: "\(publishedReference.title) · 第 \(publishedReference.versionNo) 版")
        }
        reviewSummary
        Divider().padding(.vertical, 4)
        additionalMetrics
        Divider().padding(.vertical, 4)
        LabeledContent("开始", value: record.startedAt.formatted())
        LabeledContent("结束", value: record.endedAt.formatted())
        LabeledContent("有效轨迹点", value: String(record.pointCount))
        if !waypoints.isEmpty { waypointList }
        if pending == nil, let cloud {
            HikingPhotoSyncStatus(cloud: cloud, record: record)
            HikingActivityFileBackup(record: record)
        }
    }

    private var additionalMetrics: some View {
        let elapsed = max(record.seconds, Int(record.endedAt.timeIntervalSince(record.startedAt)))
        let total = Duration.seconds(elapsed).formatted(.time(pattern: .hourMinuteSecond))
        let moving = record.movingSeconds.map { Duration.seconds($0).formatted(.time(pattern: .hourMinuteSecond)) }
        let rest = record.movingSeconds.map {
            Duration.seconds(max(0, record.seconds - $0)).formatted(.time(pattern: .hourMinuteSecond))
        }
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: dynamicType.isAccessibilitySize ? 1 : 3), spacing: 20) {
            metric(record.formattedPace(record.seconds), "平均配速 / km")
            metric(record.formattedPace(record.movingSeconds), "移动配速 / km")
            metric(moving ?? "—", "估算移动用时")
            metric(record.descentText, "累计下降")
            metric(rest ?? "—", "估算休息")
            metric(total, "总历时")
        }.padding(.vertical, 4)
    }

    private func metric(_ value: String, _ name: String) -> some View {
        VStack(spacing: 5) {
            Text(name).font(.subheadline).foregroundStyle(.secondary)
            Text(value).font(.title3.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.75)
        }.accessibilityElement(children: .combine)
    }

}

private struct ActivityPhoto: View {
    let url: URL?
    let fill: Bool
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(uiColor: .secondarySystemBackground)
                if let image {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
                        .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                } else { Image(systemName: "photo").foregroundStyle(.secondary) }
            }
        }
        .task(id: url) {
            image = nil
            guard let url else { return }
            let preview = await HikingImageDecoder.shared.image(at: url, pixels: 1600)
            if !Task.isCancelled { image = preview }
        }
    }
}

private extension HikingSavedActivityView {
    var publicLines: [[CLLocationCoordinate2D]] {
        guard trimmed, let source else { return segments }
        return source.path.cropped(start: input.trimStartM ?? 0, end: input.trimEndM ?? 0)
    }

    var displayedTitle: String {
        pending?.title ?? publication?.route.title ?? (input.title.isEmpty ? record.activity : input.title)
    }

    var headline: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(displayedTitle).font(.title.bold()).lineLimit(2)
                if pending == nil && publication == nil && record.pointCount >= 2 {
                    Button("修改线路名称", systemImage: "pencil") {
                        titleDraft = displayedTitle
                        editingTitle = true
                    }.labelStyle(.iconOnly).foregroundStyle(.secondary).font(.title3).frame(minWidth: 44, minHeight: 44)
                    .disabled(submitting)
                }
            }
            if live || pending?.phase == .publishedBeforeCancel {
                Label("已公开", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else if pending != nil {
                Label("尚未公开", systemImage: "lock.fill").foregroundStyle(.secondary)
            } else if publication != nil {
                Label("已撤回 · 仅自己可见", systemImage: "lock.fill").foregroundStyle(.secondary)
            } else {
                Label {
                    Text(lookupError ? "已保存 · 公开状态待确认" : "已保存 · 仅自己可见")
                } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                .foregroundStyle(.secondary)
            }
        }
    }

    func originalURL(_ item: HikingPublicationPhotoChoice) -> URL? {
        if item.waypointID == nil { return session.photoURL(item.id, for: record) ?? item.localURL }
        return item.localURL
    }

    @ViewBuilder var photoStrip: some View {
        if !visiblePhotos.isEmpty {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 6) {
                    ForEach(Array(visiblePhotos.enumerated()), id: \.element.id) { index, item in
                        Button {
                            photoPage = index
                            showPhotos = true
                        } label: {
                            Group {
                                if let url = item.localURL {
                                    HikingWaypointThumbnail(url: url)
                                } else {
                                    Image(systemName: "photo").frame(maxWidth: .infinity)
                                }
                            }
                                .frame(height: 76)
                                .containerRelativeFrame(.horizontal, count: 5, spacing: 6)
                                .clipShape(.rect(cornerRadius: 12))
                        }.buttonStyle(.plain)
                        .matchedTransitionSource(id: index, in: photoTransition)
                        .accessibilityLabel("查看照片 \(index + 1)")
                    }
                }
            }.scrollIndicators(.hidden)
        }
        HStack {
            let pointCount = cropped?.waypoints.count ?? waypoints.count
            Text("\(pointCount) 个标记点 · \(visiblePhotos.count) 张照片").font(.subheadline)
            Spacer()
            if pending == nil {
                if live {
                    Button("撤回") { withdrawal = true }.disabled(submitting)
                } else if publication == nil, let source, source.path.length > 0 {
                    Button(trimmed ? "已裁剪 · 修改" : "隐私裁剪") { privacy = true }
                        .disabled(submitting).accessibilityIdentifier("hiking.quick.privacy")
                }
            }
        }.frame(minHeight: 32)
        if trimmed, let source {
            if let cropped {
                Text("已隐藏 \(source.points.count - cropped.waypoints.count) 个标记点和 \(source.photos.count - cropped.photos.count) 张照片")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("请核对裁剪后的公开范围。").font(.footnote).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder var publicationCard: some View {
        if let pending, let cloud, let api = destinationAPI {
            HikingInlinePublication(cloud: cloud, session: session, record: record, api: api,
                                    intent: pending, open: { showPublisher = true })
        } else if let publication, let api = destinationAPI {
            if live {
                NavigationLink {
                    ActivityOwnedRouteDetail(owner: api.accountID, route: publication, session: session, onOpenRecording: onOpenRecording)
                } label: {
                    Label("查看线路", systemImage: "map").font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 36)
                }.buttonStyle(.glassProminent).controlSize(.large).accessibilityIdentifier("hiking.quick.public")
            } else {
                Button("管理公开线路") { showPublisher = true }.buttonStyle(.bordered)
            }
        } else if record.pointCount < 2 || source?.path.length == 0 {
            Label("已保留本次记录。轨迹不足，无法公开线路。", systemImage: "map")
                .foregroundStyle(.secondary).font(.footnote)
        } else {
            let signedIn = destinationAPI?.accountID != nil
            VStack(alignment: .leading, spacing: 9) {
                if signedIn {
                    Label(cloud?.isEnabled == true
                          ? "所有人可查看和下载轨迹、标记和照片。"
                          : "仅上传本次活动，公开轨迹、标记和照片。原图仅自己可见。",
                          systemImage: "globe").font(.footnote).foregroundStyle(.secondary)
                }
                Button {
                    if signedIn { Task { await submitQuick() } } else { planning.signIn() }
                } label: {
                    HStack {
                        if submitting { ProgressView() }
                        Text(!signedIn ? "登录后公开线路" : submitting ? "正在提交" : "公开线路").font(.headline)
                    }.frame(maxWidth: .infinity, minHeight: 36)
                }.buttonStyle(.glassProminent).controlSize(.large)
                    .accessibilityIdentifier("hiking.publication.fromActivity")
                    .disabled(submitting || (signedIn && (source == nil || draftFailed || loadedOwner != destinationAPI?.accountID)))
            }
        }
        if let error = quickError ?? publicationQueue.storageError ?? publicationNote {
            Text(error).font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder var unknownSheet: some View {
        if let source {
            let items = source.unlocatedPhotos(for: input)
            NavigationStack {
                List {
                    Section {
                        ForEach(items) { item in
                            ActivityPhoto(url: originalURL(item), fill: false).frame(height: 210)
                        }
                    } header: {
                        Text("无法判断这 \(items.count) 张照片是否位于隐藏路段。请检查画面是否暴露位置。")
                    }
                    Button("确认随线路公开") {
                        input.confirmedUnlocatedPhotoIds = items.map { $0.id.uuidString.lowercased() }.sorted()
                        checkUnknown = false
                        updatePreview()
                        Task { await submitQuick() }
                    }
                }.navigationTitle("核对无定位照片").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { checkUnknown = false } } }
            }
        }
    }

    func prepareSource(reset: Bool) {
        assignedDestination = try? session.store?.destination(for: record.id)
        do {
            let lines = session.segments(for: record)
            let local = try HikingLocalPublication(record: record, session: session, lines: lines,
                                                    state: cloud?.activityState(for: record))
            source = local
            if reset {
                draftFailed = false
                quickError = nil
                input = HikingQuickPublication.suggest(record: record, local: local, destination: destination)
                if let saved = try files?.read() {
                    input.trimStartM = saved.input.trimStartM
                    input.trimEndM = saved.input.trimEndM
                    if !saved.input.title.isEmpty { input.title = saved.input.title }
                    if assignedDestination == nil, let id = saved.input.destinationId, let name = saved.input.destinationName {
                        suggested = .init(id: id, name: name, assignment: .auto)
                        input.destinationId = id
                        input.destinationName = name
                    }
                }
            }
            if let approved = pending?.input {
                input = approved
            } else if !live {
                input.confirmedUnlocatedPhotoIds = nil
            }
            updatePreview()
            matchID = UUID()
        } catch {
            draftFailed = true
            quickError = "无法读取本机记录或隐私设置，请重新打开活动。"
        }
    }

    func updatePreview() {
        guard let source else { return }
        guard trimmed else { cropped = nil; visiblePhotos = source.photos; return }
        cropped = try? source.preview(input)
        let ids = Set(cropped?.photos.map(\.id) ?? [])
        visiblePhotos = source.photos.filter { ids.contains($0.id) }
    }

    func saveInput() {
        guard let files, pending == nil, publication == nil, !draftFailed else { return }
        do {
            var draft = try files.read() ?? HikingRoutePublicationDraft()
            guard draft.published == nil, draft.submission == nil else { return }
            draft.input = input
            try files.write(draft)
        } catch { quickError = "本次设置未能保存，请检查可用空间。" }
    }

    func applyPrivacy() {
        if assignedDestination == nil {
            suggested = nil
            applyDestination(nil)
        }
        updatePreview()
        saveInput()
        matchID = UUID()
    }

    func applyDestination(_ place: HikingActivityDestination?) {
        guard let source else { return }
        let before = HikingQuickPublication.suggest(record: record, local: source, destination: nil)
        let next = HikingQuickPublication.suggest(record: record, local: source, destination: place)
        let previousTitle = input.destinationName.map { name in
            HikingQuickPublication.suggest(record: record, local: source, destination: .init(id: input.destinationId ?? "", name: name)).title
        }
        if input.title == before.title || input.title == previousTitle || input.title.isEmpty {
            input.title = next.title
        }
        input.destinationId = place?.id
        input.destinationName = place?.name
        input.destinationRevision = nil
        quickError = nil
    }

    func matchDestination() async {
        guard let api = destinationAPI, let cloud, cloud.accountID == api.accountID,
              cloud.isEnabled || cloud.hasPublicationConsent(record),
              let source, source.path.length > 0, destination == nil,
              publication == nil, pending == nil, !draftFailed, !submitting else { return }
        let token = matchID
        guard let place = await HikingQuickPublication.match(api: api, local: source, input: input),
              !Task.isCancelled, token == matchID, destination == nil, pending == nil,
              !submitting, publication == nil else { return }
        suggested = place
        applyDestination(place)
    }

    func submitQuick() async {
        guard !submitting, pending == nil, publication == nil, !draftFailed,
              let api = destinationAPI, let account = api.accountID, let cloud,
              account == loadedOwner, let source else { return }
        if !source.unlocatedPhotos(for: input).isEmpty && input.confirmedUnlocatedPhotoIds == nil {
            checkUnknown = true
            return
        }
        submitting = true
        quickError = nil
        defer { submitting = false }
        do {
            try await HikingQuickPublication.publish(record: record, session: session, cloud: cloud, api: api,
                                                      destination: destination, input: input, approved: source)
        } catch HikingQuickPublication.Failure.destinationRequired {
            if account == destinationAPI?.accountID { showDestinationPicker = true }
        } catch HikingQuickPublication.Failure.sourceChanged {
            prepareSource(reset: false)
            quickError = "记录已更新，请核对最新轨迹和照片后再公开。"
        } catch HikingQuickPublication.Failure.unlocated {
            checkUnknown = true
        } catch { quickError = error.localizedDescription }
    }

    func withdraw() async {
        guard !submitting, let route = publication, let api = destinationAPI, let files else { return }
        submitting = true
        defer { submitting = false }
        do {
            try await api.withdrawPublishedRoute(route.published, key: withdrawalKey)
            guard api.accountID == destinationAPI?.accountID else { return }
            withdrawalKey = UUID()
            if var draft = try? files.read() {
                draft.published?.withdrawn = true
                try? files.write(draft)
            }
            publication = nil
            publicationNote = "公开线路已撤回，原始记录仍保留。"
            await checkPublication()
        } catch { quickError = error.localizedDescription }
    }
}
