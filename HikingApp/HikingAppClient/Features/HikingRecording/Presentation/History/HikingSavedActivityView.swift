import SwiftUI
import CoreLocation
import MapKit

struct HikingSavedActivityView: View {
    @ObservedObject var session: HikingRecordingSession
    let record: HikingSavedRecord
    let onOpenRecording: () -> Void
    var onDeleted: (() -> Void)?
    var showInitialSaveFeedback = false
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
    @State private var didPresentInitialFeedback = false
    @State private var showSaveFeedback = false
    @State private var showPhotos = false
    @State private var headerPage = 0
    @State private var photoPage = 0
    @State private var readError: String?

    private var photos: [UUID] {
        guard let cover = albumValue.effectiveCoverID else { return [] }
        return [cover] + albumValue.photoIDs.filter { $0 != cover }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero.clipShape(.rect(cornerRadius:24)).padding(.horizontal,16)
                VStack(alignment: .leading, spacing: 16) {
                    Text(record.activity).font(.largeTitle.bold())
                    Label(record.startedAt.formatted(date: .long, time: .shortened), systemImage: "calendar")
                        .font(.subheadline).foregroundStyle(.secondary)
                    keyMetrics
                    if let cloud, destinationAPI?.accountID != nil {
                        HikingPhotoSyncStatus(cloud: cloud, record: record)
                    }
                    if record.pointCount>=2 { publicationCard }
                    if let profile,!profile.samples.isEmpty {
                        VStack(alignment:.leading,spacing:8){
                            Text("海拔变化").font(.headline)
                            HikingElevationChart(profile:profile).frame(height:100)
                        }.padding().background(.background,in:.rect(cornerRadius:22))
                    }
                    if destinationAPI != nil || assignedDestination != nil {
                        Button { showDestinationPicker = true } label: {
                            LabeledContent("主要地点", value: assignedDestination?.name ??
                                (assignedDestination == nil ? places.first(where: { $0.placeMatch.primary })?.name : nil)
                                ?? "选择地点")
                        }.buttonStyle(.plain)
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
                    LabeledContent("累计下降", value: record.descentText)
                    LabeledContent("有效轨迹点", value: String(record.pointCount))
                    if !waypoints.isEmpty { waypointList }
                    album
                    HikingActivityFileBackup(record: record)
                    if record.pointCount > 0 || !waypoints.isEmpty {
                        NavigationLink {
                            HikingActivityGPXExport(session: session, record: record)
                        } label: {
                            Label("导出 GPX", systemImage: "square.and.arrow.up")
                        }
                    } else {
                        Text("这次活动仅保存了用时，没有可导出的轨迹点或航点。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(20)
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
                    Button("删除这次活动", systemImage: "trash", role: .destructive) { proposedDeletion = record }
                } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("活动操作")
            }
        }
        .modifier(HikingActivityDeletion(session: session, proposed: $proposedDeletion) {
            if let onDeleted { onDeleted() } else { dismiss() }
        })
        .task(id: destinationAPI?.accountID) {
            publication=nil;publicationNote=nil;showPublisher=false
            places = []
            await checkPublication()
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
            loadReview()
            assignedDestination = try? session.store?.destination(for: record.id)
            publishedReference = try? session.store?.readPublishedReference(for: record.id)
            if showInitialSaveFeedback && !didPresentInitialFeedback {
                didPresentInitialFeedback = true
                showSaveFeedback = true
            }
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
            HikingActivityDestinationPicker(segments: segments, current: assignedDestination) { value in
                guard let store = session.store else { throw HikingReviewError.unavailable }
                try store.saveDestination(value, for: record.id)
                assignedDestination = try store.destination(for: record.id)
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
                        if segments.contains(where: { $0.count >= 2 }) {
                            Button(session.canResume ? "设为当前活动的参考线路" : "以此为参考开始记录") {
                                session.selectReference(record)
                                guard session.referenceRecordID == record.id else {
                                    replayError = session.locationMessage
                                    return
                                }
                                if !session.canResume { session.start() }
                                leaveMapForRecorder()
                            }.buttonStyle(.borderedProminent).tint(.green).foregroundStyle(.black)
                        }
                        if session.canResume {
                            Button("返回当前活动", action: leaveMapForRecorder)
                        }
                        Button("关闭地图") { mapPreview = nil }
                        metrics
                        HikingElevationChart(profile: preview.elevation)
                    }.frame(maxWidth: .infinity).padding()
                }
                .presentationDetents([.height(132), .medium])
                .presentationBackgroundInteraction(.enabled)
                .presentationDragIndicator(.visible)
                .interactiveDismissDisabled()
                .sheet(item: $selectedMapWaypoint) { HikingWaypointDetail(waypoint: $0) }
                .sheet(item: $selectedCluster) { HikingWaypointClusterList(waypoints: $0.members) }
                .alert("无法设置参考线路", isPresented: Binding(get: { replayError != nil }, set: { if !$0 { replayError = nil } })) {
                    Button("好") {}
                } message: { Text(replayError ?? "") }
            }
        }
        .fullScreenCover(isPresented: $showPhotos) {
            NavigationStack {
                gallery(selection: $photoPage, fullScreen: true)
                    .background(.black)
                    .navigationTitle("\(photoPage + 1) / \(photos.count)")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { showPhotos = false } } }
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
            headerPage = 0
        } catch { readError = error.localizedDescription }
    }

    private func checkPublication() async {
        guard let api=destinationAPI,let account=api.accountID else{return}
        lookupError=false
        if let cloud, let id = UUID(uuidString: record.id) {
            await publicationQueue.restore(api: api, cloud: cloud, session: session, activity: id)
        }
        do{
            let result=try await api.ownedRoutes(activity:record.id)
            guard account==destinationAPI?.accountID,!Task.isCancelled else{return}
            publication=result.items.first(where:{$0.status=="published"}) ?? result.items.first
        }catch{lookupError=true}
    }
    private var publicationCard: some View {
        let pending = publicationQueue.intent(owner: destinationAPI?.accountID, activity: record.id)
        let signedIn = destinationAPI?.accountID != nil
        let live = publication?.status == "published"
        return VStack(alignment: .leading, spacing: 12) {
            if let pending {
                Button { showPublisher = true } label: {
                    HStack {
                        Label(pending.status, systemImage: pending.needsReview ? "exclamationmark.circle" : "clock")
                            .font(.headline).foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }.frame(minHeight: 44)
                }
                if let issue = pending.issue {
                    Text(issue).font(.footnote).foregroundStyle(.secondary)
                } else if pending.job?.state == "blocked" {
                    Text("照片处理未完成，点按查看详情。").font(.footnote).foregroundStyle(.secondary)
                } else if pending.phase != .cancelling && !pending.needsReview {
                    Text(live ? "新版完成前，当前版本仍可查看。" : "照片全部就绪后自动发布，可离开此页面。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if live, let item = publication, let api = destinationAPI {
                NavigationLink {
                    HikingPublishedRouteView(api: api, initial: item.route)
                } label: {
                    HStack {
                        Label("已发布", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        Spacer()
                        Text("查看公开线路")
                        Image(systemName: "chevron.right")
                    }.frame(minHeight: 44)
                }
            }
            if pending == nil {
                if let publicationNote { Text(publicationNote).font(.footnote).foregroundStyle(.secondary) }
                if lookupError {
                    Text("暂时无法更新公开状态，可先保存到本机。").font(.footnote).foregroundStyle(.secondary)
                }
                Button {
                    if !signedIn { planning.signIn() }
                    else { showPublisher = true }
                } label: {
                    Text(!signedIn ? "登录后发布线路" : publication == nil ? "发布线路" : "管理公开线路")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 36)
                }.buttonStyle(.glassProminent).controlSize(.large)
                 .accessibilityIdentifier("hiking.publication.fromActivity")
            }
            if let message = publicationQueue.storageError {
                Text(message).font(.footnote).foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder private var hero: some View {
        if !photos.isEmpty {
            gallery(selection: $headerPage, fullScreen: false)
                .frame(height: 285)
                .overlay(alignment: .bottomTrailing) {
                    if !segments.isEmpty || !waypoints.isEmpty {
                        routeMap(interactive: false)
                            .frame(width: 70, height: 70).clipShape(RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white, lineWidth: 2))
                            .overlay { openMapButton }.padding(12)
                    }
                }
        } else if !segments.isEmpty || !waypoints.isEmpty {
            routeMap(interactive: false).frame(height: 240).overlay { openMapButton }
        } else {
            ContentUnavailableView("尚无轨迹点", systemImage: "map")
                .frame(maxWidth: .infinity).frame(height: 148).background(.quaternary.opacity(0.5))
        }
    }

    private func gallery(selection: Binding<Int>, fullScreen: Bool) -> some View {
        TabView(selection: selection) {
            ForEach(Array(photos.enumerated()), id: \.element) { index, id in
                Group {
                    if fullScreen {
                        ActivityPhoto(url: session.photoURL(id, for: record), fill: false)
                    } else {
                        Button { photoPage = index; showPhotos = true } label: {
                            ActivityPhoto(url: session.photoURL(id, for: record), fill: true)
                        }.buttonStyle(.plain).accessibilityLabel("查看照片 \(index + 1)")
                    }
                }.tag(index)
            }
        }.tabViewStyle(.page(indexDisplayMode: photos.count > 1 ? .automatic : .never))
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
            }.accessibilityIdentifier("history.editReview")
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
    private var additionalMetrics: some View {
        let elapsed = max(record.seconds, Int(record.endedAt.timeIntervalSince(record.startedAt)))
        let total = Duration.seconds(elapsed).formatted(.time(pattern: .hourMinuteSecond))
        let moving = record.movingSeconds.map { Duration.seconds($0).formatted(.time(pattern: .hourMinuteSecond)) }
        let pace: String
        if let seconds = record.movingSeconds, seconds > 0, record.distanceMeters > 0 {
            pace = Duration.seconds(Int(Double(seconds) * 1000 / record.distanceMeters)).formatted(.time(pattern: .minuteSecond))
        } else {
            pace = "—"
        }
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 20) {
            metric(moving ?? "—", "估算移动用时")
            metric(pace, "移动配速 / km")
            metric(total, "总历时")
        }.padding(.vertical, 4)
    }

    private func metric(_ value: String, _ name: String) -> some View {
        VStack(spacing: 5) {
            Text(name).font(.subheadline).foregroundStyle(.secondary)
            Text(value).font(.title3.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.75)
        }.accessibilityElement(children: .combine)
    }

    private var album: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("活动照片").font(.title3.bold())
                Spacer()
                Button {
                    editingPhotos = true
                } label: { Label("添加照片", systemImage: "plus") }
                .disabled(readError != nil)
                .accessibilityIdentifier("history.addPhotos")
            }
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(Array(photos.enumerated()), id: \.element) { index, id in
                        Button { photoPage = index; showPhotos = true } label: {
                            ActivityPhoto(url: session.photoURL(id, for: record, thumbnail: true), fill: true)
                                .frame(width: 90, height: 90).clipShape(RoundedRectangle(cornerRadius: 12))
                        }.buttonStyle(.plain).accessibilityLabel("查看照片 \(index + 1)")
                    }
                }
            }
        }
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
            let preview = await Task.detached(priority: .userInitiated) {
                UIImage(contentsOfFile: url.path)?.preparingThumbnail(of: CGSize(width: 1600, height: 1600))
            }.value
            if !Task.isCancelled { image = preview }
        }
    }
}
