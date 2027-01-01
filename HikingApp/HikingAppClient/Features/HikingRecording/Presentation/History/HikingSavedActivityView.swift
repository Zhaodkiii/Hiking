import SwiftUI
import CoreLocation
import MapKit

struct HikingSavedActivityView: View {
    @ObservedObject var session: HikingRecordingSession
    let record: HikingSavedRecord
    let onOpenRecording: () -> Void
    var onDeleted: (() -> Void)?
    var localPreview = false
    var autoReplay = false
    var finishIssue: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @State private var crew: CrewReplaySync?
    @State private var ownTrack: CrewTrack?
    @State private var story: CrewTimeline?
    @State private var localPhotos: [UUID:URL] = [:]
    @State private var replayPath: HikingReplayPath?
    @State private var stops: [HikingReplayStop] = []
    @State private var replayDone = false
    @State private var collapsing = false
    @State private var shrink: CGFloat = 0
    private var detailFraction: CGFloat { expanded ? shrink : 1 }
    @State private var replayRun = 0
    private var detailsHidden: Bool { expanded || collapsing }
    @State private var showReplayCredit = false
    @State private var publicationLookup = UUID()
    @State private var checkingVisibility = true
    private var expanded: Bool { (autoReplay || replayRun > 0) && finishIssue == nil && !replayDone && !reducedMotion && !trimmed && !draftFailed }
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
    @State private var mapPanel = false
    @State private var openRecorderAfterMap = false
    private struct MapPreview: Identifiable {
        let id: String
        let elevation: HikingElevationProfile
    }
    @State private var mapPreview: MapPreview?
    @Environment(\.appFeedback) private var feedback
    @Namespace private var photoTransition
    @State private var showPhotos = false
    @State private var source: HikingLocalPublication?
    @State private var input = HikingRoutePublicationInput()
    @State private var suggested: HikingActivityDestination?
    @State private var editingTitle = false
    @State private var titleDraft = ""
    @State private var privacy = false
    @State private var submitting = false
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
        GeometryReader { viewport in
            let safe = viewport.safeAreaInsets
            let height = viewport.size.height + safe.top + safe.bottom
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    activityMap(availableHeight: height, safe: safe)
                        .clipShape(.rect(cornerRadius: 24 * detailFraction))
                        .padding(.horizontal, 16 * detailFraction)
                        .padding(.top, expanded ? safe.top * shrink : 0)
                    // Detail controls and photo grids are offscreen throughout full-screen playback.
                    if !expanded || collapsing {
                        VStack(alignment: .leading, spacing: 16) {
                            headline
                            keyMetrics
                            crewCard
                            HikingTrackQualityNotice(gaps: signalGaps, health: record.statsVersion == "healthkit")
                            photoStrip
                            if !localPreview { publicationCard }
                            DisclosureGroup(isExpanded: $showDetails) {
                                VStack(alignment: .leading, spacing: 16) {
                                    activityData
                                }.padding(.vertical, 14)
                            } label: {
                                Label(L10n.ui("更多活动数据"), systemImage: "chart.xyaxis.line").foregroundStyle(.primary).frame(minHeight: 44)
                            }
                        }
                        .padding(.horizontal, 18).padding(.vertical, 14)
                        .opacity(detailsHidden ? 0 : 1)
                        .allowsHitTesting(!detailsHidden)
                        .accessibilityHidden(detailsHidden)
                    }
                }
            }
            .ignoresSafeArea(.container, edges: expanded ? .vertical : [])
            .id(replayRun)
            .scrollDisabled(detailsHidden)
        }
        .interactiveDismissDisabled(detailsHidden)
        .task(id: destinationAPI?.accountID) {
            guard let sync = bindCrew(), sync.grant != nil else { return }
            crew = sync
            if !sync.active { sync.upload() }
            while !Task.isCancelled && sync.enabled {
                sync.fetch()
                do { try await Task.sleep(for: .seconds(detailsHidden ? 5 : 15)) } catch { return }
            }
        }
        .onChange(of: destinationAPI?.accountID) {
            crew?.invalidate()
            crew = nil
            story = nil
            if expanded { replayDone = true }
        }
        .onChange(of: crew?.peers.map(\.id)) {
            guard let story else {
                if autoReplay && replayRun == 0 && expanded && ownTrack != nil {
                    self.story = makeStory()
                }
                return
            }
            let ids = Set(crew?.peers.map(\.id) ?? [])
            if story.tracks.dropFirst().contains(where: { !ids.contains($0.id) }) {
                self.story = nil
                replayDone = true
                shrink = 1
            }
        }
        .onDisappear { crew?.invalidate() }
        .toolbar(expanded && !collapsing ? .hidden : .visible, for: .navigationBar)
        .task(id: collapsing) { if collapsing { await shrinkToDetail() } }
        .background(Color(uiColor:.systemGroupedBackground))
        .sheet(isPresented:$showPublisher,onDismiss:{ Task{await checkPublication()} }){
            NavigationStack{
                HikingRoutePublicationView(initialSource:.activity(record,session,assignedDestination),
                    existing:publication,onChange:{result in
                        publicationNote=result.withdrawn ? L10n.ui("已下架，原始活动仍保留"):L10n.ui("发布成功，原活动仍仅自己可见")
                    },presentedAsSheet:true)
            }.presentationDragIndicator(.visible)
        }
        .navigationTitle(L10n.ui("活动详情")).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if !localPreview, record.pointCount > 1 {
                        NavigationLink {
                            ActivityRouteBuilder(session: session, record: record, openRecording: onOpenRecording)
                        } label: { Label(L10n.ui("生成或查看线路"), systemImage: "map") }
                    }
                    Button(L10n.ui("编辑活动相册"), systemImage: "photo.on.rectangle") { editingPhotos = true }
                        .accessibilityIdentifier("history.addPhotos").disabled(pending != nil)
                    Button(review == nil ? L10n.ui("添加评价") : L10n.ui("编辑评价"), systemImage: "star") { editing = true }
                        .disabled(pending != nil)
                    if record.pointCount > 0 || !waypoints.isEmpty {
                        NavigationLink { HikingActivityGPXExport(session: session, record: record) } label: {
                            Label(L10n.ui("导出 GPX"), systemImage: "square.and.arrow.up")
                        }
                    }
                    if destinationAPI != nil && pending == nil && publication == nil {
                        Button(L10n.ui("更改所属地点"), systemImage: "mappin") { showDestinationPicker = true }
                    }
                    if publication != nil || pending != nil {
                        Button(L10n.ui("管理公开线路"), systemImage: "globe") { showPublisher = true }
                    }
                    if autoReplay {
                        if replayPath != nil, !trimmed, !draftFailed, !reducedMotion, replayDone {
                            Button(L10n.ui("重播"), systemImage: "arrow.counterclockwise") {
                                replay(withTeam: story != nil)
                            }.disabled(collapsing).accessibilityIdentifier("completed.replay")
                        }
                        ShareLink(item: sharedStats) {
                            Label(L10n.ui("分享数据"), systemImage: "square.and.arrow.up")
                        }
                        Button(L10n.ui("回放角色署名"), systemImage: "info.circle") { showReplayCredit = true }
                    }
                    Divider()
                    Button(L10n.ui("删除这次活动"), systemImage: "trash", role: .destructive) { proposedDeletion = record }
                } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel(L10n.ui("活动操作"))
            }
        }
        .modifier(HikingActivityDeletion(session: session, proposed: $proposedDeletion) {
            if let onDeleted { onDeleted() } else { dismiss() }
        })
        .sheet(isPresented: $privacy, onDismiss: applyPrivacy) {
            if let source { NavigationStack { PublicationPrivacy(path: source.path, input: $input) } }
        }
        .alert(L10n.ui("回放角色署名"), isPresented: $showReplayCredit) {
            Button(L10n.ui("好")) {}
        } message: {
            Text(L10n.ui("Ellie · Sprite Fright © Blender Studio / Blender Foundation · CC BY 4.0\nhttps://studio.blender.org/characters/ellie/v1/\nhttps://creativecommons.org/licenses/by/4.0/\n基于 BadmintonRally 骨骼适配，隐藏球拍并加入徒步动作。"))
        }
        .alert(L10n.ui("线路名称"), isPresented: $editingTitle) {
            TextField(L10n.ui("线路名称"), text: $titleDraft)
            Button(L10n.ui("保存")) {
                input.title = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                saveInput()
            }.disabled(titleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || titleDraft.unicodeScalars.count > 120)
            Button(L10n.ui("取消"), role: .cancel) {}
        }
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
            loadReview(initial: true)
            publishedReference = try? session.store?.readPublishedReference(for: record.id)
            if autoReplay && !expanded { replayDone = true }
            let sync = crew ?? bindCrew()
            if let sync, sync.enabled {
                crew = sync
                sync.fetch()
                if !autoReplay { replayDone = true; shrink = 1 }
                await prepareCrew(sync)
            }
            if expanded || sync?.enabled == true {
                let lines = segments
                let heights = mapSamples.map { $0.map(\.altitude) }
                let path = await Task.detached(priority: .userInitiated) {
                    HikingReplayPath(lines: lines, heights: heights)
                }.value
                guard !Task.isCancelled else { return }
                if let path, !trimmed, !draftFailed {
                    stops = HikingReplayStop.make(path: path, points: waypoints, source: source)
                    replayPath = path
                } else { replayDone = true }
            }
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
                                       feedback.success(L10n.ui("评价已保存到本机"), source: "recording.review")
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
                .navigationTitle(L10n.ui("活动相册"))
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.ui("完成")) { editingPhotos = false }.disabled(importing)
                    }
                }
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
                    .navigationTitle(L10n.ui("活动轨迹")).navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("完成")) { mapPreview = nil } } }
            }
            .onAppear { mapPanel = true }
            .sheet(isPresented: $mapPanel) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if !localPreview, segments.contains(where: { $0.count >= 2 }) {
                            Button(session.canResume ? L10n.ui("沿此路线走") : L10n.ui("再走一次")) {
                                session.selectReference(record)
                                guard session.referenceRecordID == record.id else {
                                    feedback.error(session.locationMessage ?? L10n.ui("无法设置参考线路"), source: "recording.reference")
                                    return
                                }
                                leaveMapForRecorder()
                            }.buttonStyle(.borderedProminent).tint(.green).foregroundStyle(.black)
                        }
                        if session.canResume {
                            Button(L10n.ui("返回当前活动"), action: leaveMapForRecorder)
                        }
                        Button(L10n.ui("关闭地图")) { mapPreview = nil }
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
                var caption = L10n.ui("活动照片 {1}", "\(index + 1)")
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


    private func leaveMapForRecorder() {
        openRecorderAfterMap = true
        mapPreview = nil
    }

    private func persistAlbum() -> Bool {
        do {
            try session.saveAlbum(albumValue, for: record)
            return true
        } catch {
            feedback.error(error.localizedDescription, title: L10n.ui("照片未能保存"), source: "recording.album")
            loadReview()
            return false
        }
    }

    private func loadReview() { loadReview(initial: false) }

    private func loadReview(initial: Bool) {
        do {
            review = try session.review(for: record)
            albumValue = try session.album(for: record).applying(to: HikingReview())
            readError = nil
            if !initial || source == nil { prepareSource(reset: source == nil) }
        } catch { readError = error.localizedDescription }
    }

    private func checkPublication() async {
        guard let api = destinationAPI, let account = api.accountID else {
            checkingVisibility = false
            return
        }
        checkingVisibility = true
        let request = UUID()
        publicationLookup = request
        defer { if publicationLookup == request { checkingVisibility = false } }
        lookupError = false
        if let cloud, let id = UUID(uuidString: record.id) {
            await publicationQueue.restore(api: api, cloud: cloud, session: session, activity: id)
        }
        do{
            let result=try await api.ownedRoutes(activity:record.id)
            guard request == publicationLookup, account==destinationAPI?.accountID,!Task.isCancelled else{return}
            publication=result.items.first(where:{$0.status=="published"}) ?? result.items.first
            if let result = publication, let trim = result.trim, trim.count == 2, pending == nil {
                input.trimStartM = Int(trim[0])
                input.trimEndM = Int(trim[1])
                updatePreview()
            }
        } catch {
            if request == publicationLookup && account == destinationAPI?.accountID && !Task.isCancelled { lookupError = true }
        }
    }
    private var sharedStats: String {
        let time = Duration.seconds(record.seconds).formatted(.time(pattern: .hourMinuteSecond))
        return [String(format: "%.2f km", record.distanceMeters / 1000), time, record.ascentText].joined(separator: " · ")
    }

    private func bindCrew() -> CrewReplaySync? {
        guard let api = destinationAPI, let owner = api.accountID else { return nil }
        let backend = HikingOSSBackend(baseURL: api.baseURL, accountID: owner, tokens: api.tokens)
        return session.crew(for: record.id, api: backend)
    }

    @ViewBuilder private var crewCard: some View {
        if let sync = crew, sync.enabled || sync.delayed {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(L10n.ui("同行回放"), systemImage: "person.2.fill").font(.headline)
                    Spacer()
                    Menu {
                        Button(L10n.ui("撤回本次同行回放"), role: .destructive) { sync.revoke() }
                    } label: { Image(systemName: "ellipsis.circle").frame(width: 40, height: 40) }
                }
                if sync.delayed { Text(L10n.ui("同步延迟，将自动重试")).font(.footnote) }
                if sync.enabled {
                    if sync.peers.isEmpty {
                        Label(L10n.ui("暂时没有可播放的队友轨迹"), systemImage: "clock")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Text(sync.peers.map { $0.name + ($0.finished ? "" : " · " + L10n.ui("部分轨迹")) }
                            .joined(separator: "  /  ")).font(.subheadline).lineLimit(3)
                        if story?.tracks.dropFirst().map(\.version) != sync.peers.map(\.version) {
                            Text(L10n.ui("有新的同行轨迹")).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if !trimmed && !draftFailed && !reducedMotion && replayPath != nil {
                        HStack {
                            Button(L10n.ui("同行回放")) { replay(withTeam: true) }
                                .buttonStyle(.borderedProminent).disabled(sync.peers.isEmpty || ownTrack == nil)
                            Button(L10n.ui("个人回放")) { replay(withTeam: false) }.buttonStyle(.bordered)
                        }
                    }
                }
            }
            .padding(14).background(.background,in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private func replay(withTeam: Bool) {
        guard let path = replayPath else { return }
        story = withTeam ? makeStory() : nil
        stops = HikingReplayStop.make(path: path, points: waypoints, source: source)
        shrink = 0
        replayRun += 1
        replayDone = false
    }

    private func makeStory() -> CrewTimeline? {
        guard let ownTrack, let crew, crew.authorized else { return nil }
        let others = crew.peers.filter { $0.start <= ownTrack.end && $0.end >= ownTrack.start }
        return others.isEmpty ? nil : CrewTimeline(tracks: [ownTrack] + others)
    }

    private func prepareCrew(_ sync: CrewReplaySync) async {
        guard let grant = sync.grant else { return }
        var urls = [UUID:URL]()
        let markers = waypoints.map { mark in
            let photos = mark.photoURLs.map { url in
                let id = UUID()
                urls[id] = url
                return id
            }
            return CrewMarker(title: mark.title, time: mark.createdAt.timeIntervalSince1970,
                              lat: mark.coordinate.latitude, lon: mark.coordinate.longitude, photos: photos,
                              group: mark.title.contains("合影") || mark.title.localizedCaseInsensitiveContains("group photo"))
        }
        localPhotos = urls
        if var ready = sync.prepared, ready.fixes.count == record.pointCount {
            ready.markers = markers
            ownTrack = ready
            if expanded { story = makeStory() }
            return
        }
        let lines = segments, samples = mapSamples, id = sync.id, name = L10n.ui("我")
        let track = await Task.detached(priority: .userInitiated) { () -> CrewTrack? in
            var rows = [[Double]]()
            for (segment, pair) in zip(lines,samples).enumerated() {
                for (point, fix) in zip(pair.0,pair.1) {
                    guard let t = fix.timestamp else { continue }
                    rows.append([t,point.latitude,point.longitude,fix.altitude ?? -10000,Double(segment)])
                }
            }
            return CrewTrack(item: .init(id: id, name: name, look: grant.look, version: 1, finished: true,
                                         points: rows, markers: markers))
        }.value
        guard !Task.isCancelled, crew === sync else { return }
        ownTrack = track
        if expanded { story = makeStory() }
    }

    private func collapseReplay() {
        guard !replayDone else { return }
        guard !reducedMotion else { replayDone = true; return }
        collapsing = true
    }

    // Bound the distance between map refits if a tile update stalls the main thread.
    private func shrinkToDetail() async {
        var previous = CACurrentMediaTime()
        var t = 0.0
        while t < 1 && !reducedMotion {
            do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
            guard !Task.isCancelled else { return }
            let now = CACurrentMediaTime()
            t = min(1, t + min(0.055, now - previous) / 0.9)
            previous = now
            shrink = t * t * (3 - 2 * t)
        }
        replayDone = true
        withAnimation(.easeOut(duration: 0.22)) { collapsing = false }
    }

    @ViewBuilder private func activityMap(availableHeight: CGFloat, safe: EdgeInsets) -> some View {
        if let story, let crew, crew.authorized, !trimmed, !draftFailed {
            CrewReplayView(story: story, sync: crew, localPhotos: localPhotos, safe: safe, finish: collapseReplay)
                .frame(height: 236 + max(0, availableHeight - 236) * (1 - detailFraction))
                .overlay { if !detailsHidden { openMapButton } }
        } else if let path = replayPath, !trimmed, !draftFailed, autoReplay || replayRun > 0 {
            HikingReplayView(path: path, record: record, stops: stops, samples: mapSamples, detailReady: !detailsHidden, safeInsets: safe, onFinish: collapseReplay)
            .frame(height: 236 + max(0, availableHeight - 236) * (1 - detailFraction))
            .overlay { if !detailsHidden { openMapButton } }
        } else if expanded && !draftFailed && !trimmed {
            ProgressView(L10n.ui("正在准备轨迹")).frame(maxWidth: .infinity, minHeight: max(236, availableHeight))
        } else { hero }
    }

    @ViewBuilder private var hero: some View {
        if trimmed, let source {
            PublicationMap(lines: source.path.cropped(start: input.trimStartM ?? 0, end: input.trimEndM ?? 0),
                           points: cropped?.waypoints ?? [])
                .frame(height: 236).overlay { Button { privacy = true } label: { Color.clear.contentShape(Rectangle()) }
                    .accessibilityLabel(L10n.ui("查看隐私裁剪")).disabled(pending != nil || live) }
        } else if !segments.isEmpty || !waypoints.isEmpty {
            routeMap(interactive: false).frame(height: 236).overlay { openMapButton }
        } else {
            ContentUnavailableView(L10n.ui("尚无轨迹点"), systemImage: "map")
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
        }.buttonStyle(.plain).accessibilityLabel(L10n.ui("查看活动轨迹"))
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
            Text(L10n.ui("沿途标记 · ") + String(waypoints.count)).font(.title3.bold())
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
            Text(L10n.ui("无法读取本地评价：{1}", "\(readError)")).foregroundStyle(.secondary)
            Button(L10n.ui("重新读取"), action: loadReview)
        } else {
            if let review {
                HStack(spacing: 5) {
                    ForEach(1...5, id: \.self) { n in
                        Image(systemName: "star.fill").foregroundStyle(n <= review.rating ? Color.primary : Color.gray.opacity(0.22))
                    }
                }.accessibilityElement(children: .ignore).accessibilityLabel(L10n.ui("评分 {1} / 5", "\(review.rating)"))
                if !review.reasons.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        HStack { reasonChips(review) }
                        VStack(alignment: .leading) { reasonChips(review) }
                    }
                }
                if !review.notes.isEmpty { Text(review.notes).textSelection(.enabled) }
                summaryLine(L10n.ui("难度"), [review.difficulty].compactMap { $0 })
                summaryLine(L10n.ui("路况"), review.conditions.sorted())
                summaryLine(L10n.ui("通行"), review.access.sorted())
                summaryLine(L10n.ui("停车"), [review.parkingCost, review.parkingSize].compactMap { $0 })
            }
            Button { editing = true } label: {
                Label(review == nil ? L10n.ui("添加评价") : L10n.ui("编辑评价"), systemImage: "square.and.pencil")
            }.disabled(pending != nil).accessibilityIdentifier("history.editReview")
        }
    }

    private func reasonChips(_ review: HikingReview) -> some View {
        ForEach(review.reasons.sorted(), id: \.self) { reason in
            Text(L10n.ui(reason)).font(.caption).fixedSize().padding(.horizontal, 9).padding(.vertical, 6)
                .overlay(Capsule().stroke(.quaternary))
        }
    }

    @ViewBuilder private func summaryLine(_ title: String, _ values: [String]) -> some View {
        if !values.isEmpty { Text(title + " · " + values.map { L10n.ui($0) }.joined(separator: L10n.usesChinese ? "、" : ", ")).font(.subheadline) }
    }

    private var metrics:some View {
        VStack(spacing:16){keyMetrics;additionalMetrics}
    }
    private var keyMetrics:some View {
        let duration=Duration.seconds(record.seconds).formatted(.time(pattern:.hourMinuteSecond))
        return LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:dynamicType.isAccessibilitySize ? 1:3),spacing:8){
            metric(String(format:"%.2f km",record.distanceMeters/1000),L10n.ui("距离"))
            metric(record.ascentText,L10n.ui("累计爬升"))
            metric(duration,L10n.ui("有效用时"))
        }
    }
    @ViewBuilder private var activityData: some View {
        if let profile,!profile.samples.isEmpty {
            VStack(alignment:.leading,spacing:8){
                Text(L10n.ui("海拔变化")).font(.headline)
                HikingElevationChart(profile:profile).frame(height:100)
            }.padding().background(.background,in:.rect(cornerRadius:22))
        }
        if destinationAPI != nil || assignedDestination != nil {
            Button { showDestinationPicker = true } label: {
                LabeledContent(L10n.ui("主要地点"), value: destination?.name ??
                    (assignedDestination == nil ? places.first(where: { $0.placeMatch.primary })?.name : nil)
                    ?? L10n.ui("选择地点"))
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
            LabeledContent(L10n.ui("参考线路"), value: L10n.ui("{1} · 第 {2} 版", "\(publishedReference.title)", "\(publishedReference.versionNo)"))
        }
        reviewSummary
        Divider().padding(.vertical, 4)
        additionalMetrics
        Divider().padding(.vertical, 4)
        LabeledContent(L10n.ui("开始"), value: record.startedAt.formatted())
        LabeledContent(L10n.ui("结束"), value: record.endedAt.formatted())
        LabeledContent(L10n.ui("有效轨迹点"), value: String(record.pointCount))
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
            metric(record.formattedPace(record.seconds), L10n.ui("平均配速 / km"))
            metric(record.formattedPace(record.movingSeconds), L10n.ui("移动配速 / km"))
            metric(moving ?? "—", L10n.ui("估算移动用时"))
            metric(record.descentText, L10n.ui("累计下降"))
            metric(rest ?? "—", L10n.ui("估算休息"))
            metric(total, L10n.ui("总历时"))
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
        pending?.title ?? publication?.route.title ?? (input.title.isEmpty ? L10n.ui(record.activity) : input.title)
    }

    var headline: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(displayedTitle).font(.title.bold()).lineLimit(2)
                if pending == nil && publication == nil && record.pointCount >= 2 {
                    Button(L10n.ui("修改线路名称"), systemImage: "pencil") {
                        titleDraft = displayedTitle
                        editingTitle = true
                    }.labelStyle(.iconOnly).foregroundStyle(.secondary).font(.title3).frame(minWidth: 44, minHeight: 44)
                    .disabled(submitting)
                }
            }
            visibilityMenu(compact: false)
        }
    }

    var visibilityText: String {
        if let pending {
            if pending.makePrivate == true { return pending.issue == nil ? L10n.ui("正在设为私有") : L10n.ui("私有待确认，可能仍公开") }
            if pending.phase == .publishedBeforeCancel { return L10n.ui("已公开") }
            if pending.phase == .cancelling { return L10n.ui("取消待确认") }
            if pending.needsReview { return L10n.ui("公开待处理") }
            if cloud?.accountID == nil { return L10n.ui("等待联网") }
            if pending.issue != nil { return L10n.ui("等待重试") }
            if let cloud, cloud.photoProgress(for: record).waitingForNetwork { return cloud.wifiOnly ? L10n.ui("等待 Wi-Fi") : L10n.ui("等待网络") }
            return L10n.ui("上传中")
        }
        if checkingVisibility { return L10n.ui("正在确认可见性") }
        if lookupError { return L10n.ui("公开状态待确认") }
        return live ? L10n.ui("已公开") : L10n.ui("已保存 · 仅自己可见")
    }

    func visibilityMenu(compact: Bool) -> some View {
        let publicIntent = pending != nil ? pending?.phase != .cancelling : live
        return HStack(spacing: 8) {
            Label(visibilityText, systemImage: pending == nil ? "checkmark.circle.fill" : "icloud.and.arrow.up")
                .font(.footnote).foregroundStyle(compact ? Color.white : Color.secondary)
            if !compact { Spacer() }
            Menu {
                Button(L10n.ui("公开"), systemImage: "globe") {
                    if destinationAPI?.accountID == nil { planning.signIn() }
                    else { Task { await makePublic() } }
                }.disabled(checkingVisibility || publicIntent || publication?.operatorLocked == true || record.pointCount < 2 || lookupError)
                Button(L10n.ui("仅自己可见"), systemImage: "lock") { makePrivate() }
                    .disabled(!publicIntent)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: publicIntent ? "globe" : "lock")
                    Text(pending == nil && (lookupError || checkingVisibility) ? L10n.ui("可见性") : publicIntent ? L10n.ui("公开") : L10n.ui("仅自己可见"))
                    Image(systemName: "chevron.down").font(.caption2)
                }.font(.subheadline.bold()).padding(.horizontal, 9).frame(minHeight: 34)
                    .foregroundStyle(compact ? Color.white : Color.accentColor)
                    .background(Color.accentColor.opacity(compact ? 0 : 0.1), in: Capsule())
            }.disabled(submitting || pending?.phase == .cancelling)
                .accessibilityIdentifier("activity.visibility")
        }
        .padding(.horizontal, compact ? 10 : 0)
        .background(Color.black.opacity(compact ? 0.48 : 0), in: Capsule())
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
                        .accessibilityLabel(L10n.ui("查看照片 {1}", "\(index + 1)"))
                    }
                }
            }.scrollIndicators(.hidden)
        }
        HStack {
            let pointCount = cropped?.waypoints.count ?? waypoints.count
            Text(L10n.ui("{1} 个标记点 · {2} 张照片", "\(pointCount)", "\(visiblePhotos.count)")).font(.subheadline)
            Spacer()
            if pending == nil {
                if publication == nil, let source, source.path.length > 0 {
                    Button(trimmed ? L10n.ui("已裁剪 · 修改") : L10n.ui("隐私裁剪")) { privacy = true }
                        .disabled(submitting).accessibilityIdentifier("hiking.quick.privacy")
                }
            }
        }.frame(minHeight: 32)
        if trimmed, let source {
            if let cropped {
                Text(L10n.ui("已隐藏 {1} 个标记点和 {2} 张照片", "\(source.points.count - cropped.waypoints.count)", "\(source.photos.count - cropped.photos.count)"))
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text(L10n.ui("请核对裁剪后的公开范围。")).font(.footnote).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder var publicationCard: some View {
        if let pending, pending.makePrivate == true {
            Text(pending.issue ?? L10n.ui("正在确认私有设置，确认前其他人可能仍可查看。")).font(.footnote)
        } else if let pending, let cloud, let api = destinationAPI {
            HikingInlinePublication(cloud: cloud, session: session, record: record, api: api,
                                    intent: pending, open: { showPublisher = true })
        } else if live, let publication, let api = destinationAPI {
            NavigationLink {
                ActivityOwnedRouteDetail(owner: api.accountID, route: publication, session: session, onOpenRecording: onOpenRecording)
            } label: { Label(L10n.ui("查看线路"), systemImage: "map") }
        } else if record.pointCount < 2 || source?.path.length == 0 {
            Label(L10n.ui("已保留本次记录。轨迹不足，无法公开线路。"), systemImage: "map")
                .foregroundStyle(.secondary).font(.footnote)
        } else {
            if publication?.operatorLocked == true {
                Text(L10n.ui("线路已被管理员下架。")).font(.footnote)
            } else if lookupError {
                Button(L10n.ui("重新检查公开状态")) { Task { await checkPublication() } }
            } else {
                Text(L10n.ui("公开后所有人都可查看和下载轨迹、标记和照片。原图仅自己可见。"))
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        if let error = quickError ?? publicationQueue.storageError ?? publicationNote ?? (live || pending != nil ? nil : finishIssue) {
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
                        Text(L10n.ui("无法判断这 {1} 张照片是否位于隐藏路段。请检查画面是否暴露位置。", "\(items.count)"))
                    }
                    Button(L10n.ui("确认随线路公开")) {
                        input.confirmedUnlocatedPhotoIds = items.map { $0.id.uuidString.lowercased() }.sorted()
                        checkUnknown = false
                        updatePreview()
                        Task { await submitQuick() }
                    }
                }.navigationTitle(L10n.ui("核对无定位照片")).navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("取消")) { checkUnknown = false } } }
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
            quickError = L10n.ui("无法读取本机记录或隐私设置，请重新打开活动。")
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
        } catch { quickError = L10n.ui("本次设置未能保存，请检查可用空间。") }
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
            try HikingQuickPublication.publish(record: record, session: session, cloud: cloud, api: api,
                                                      destination: destination, input: input, approved: source)
        } catch HikingQuickPublication.Failure.destinationRequired {
            if account == destinationAPI?.accountID { showDestinationPicker = true }
        } catch HikingQuickPublication.Failure.sourceChanged {
            prepareSource(reset: false)
            quickError = L10n.ui("记录已更新，请核对最新轨迹和照片后再公开。")
        } catch HikingQuickPublication.Failure.unlocated {
            checkUnknown = true
        } catch { quickError = error.localizedDescription }
    }

    func makePrivate() {
        guard let api = destinationAPI, let cloud, let id = UUID(uuidString: record.id) else { return }
        do {
            quickError = nil
            try publicationQueue.makePrivate(activity: id, published: publication, api: api, cloud: cloud, session: session)
        } catch { quickError = error.localizedDescription }
    }

    func makePublic() async {
        guard let route = publication else { await submitQuick(); return }
        guard let api = destinationAPI, !route.operatorLocked, let id = UUID(uuidString: record.id),
              !submitting, pending == nil else { return }
        submitting = true
        defer { submitting = false }
        quickError = nil
        do {
            try await api.setActivityVisibility(route.published, activity: id, isPublic: true, key: UUID())
            guard api.accountID == destinationAPI?.accountID else { return }
            if let files, var draft = try? files.read() {
                draft.published?.withdrawn = false
                try? files.write(draft)
            }
        } catch { quickError = error.localizedDescription }
        await checkPublication()
    }
}
