import SwiftUI
import CoreLocation
import MapKit

struct HikingSavedActivityView: View {
    @ObservedObject var session: HikingRecordingSession
    let record: HikingSavedRecord
    var onDeleted: (() -> Void)?
    var showInitialSaveFeedback = false
    @Environment(\.dismiss) private var dismiss
    @State private var review: HikingReview?
    @State private var segments: [[CLLocationCoordinate2D]] = []
    @State private var waypoints: [HikingWaypoint] = []
    @State private var selectedWaypoint: HikingWaypoint?
    @State private var selectedMapWaypoint: HikingWaypoint?
    @State private var selectedCluster: HikingWaypointGroup?
    @State private var editing = false
    @State private var editingPhotos = false
    @State private var didPresentInitialFeedback = false
    @State private var showSaveFeedback = false
    @State private var showMap = false
    @State private var showPhotos = false
    @State private var headerPage = 0
    @State private var photoPage = 0
    @State private var confirmDelete = false
    @State private var readError: String?
    @State private var deleteError = false

    private var photos: [UUID] {
        guard let review else { return [] }
        guard let cover = review.effectiveCoverID else { return review.photoIDs }
        return [cover] + review.photoIDs.filter { $0 != cover }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero
                VStack(alignment: .leading, spacing: 16) {
                    Text(record.activity).font(.largeTitle.bold())
                    Label(record.startedAt.formatted(date: .long, time: .shortened), systemImage: "calendar")
                        .font(.subheadline).foregroundStyle(.secondary)
                    reviewSummary
                    Divider().padding(.vertical, 4)
                    metrics
                    Divider().padding(.vertical, 4)
                    LabeledContent("开始", value: record.startedAt.formatted())
                    LabeledContent("结束", value: record.endedAt.formatted())
                    LabeledContent("累计下降", value: "\(Int(record.descentMeters.rounded())) m")
                    LabeledContent("有效轨迹点", value: String(record.pointCount))
                    if !waypoints.isEmpty { waypointList }
                    album
                }
                .padding(20)
            }
        }
        .navigationTitle("活动详情").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("删除这次活动", systemImage: "trash", role: .destructive) { confirmDelete = true }
                } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("活动操作")
            }
        }
        .task(id: record.id) {
            segments = session.segments(for: record)
            waypoints = session.waypoints(for: record)
            loadReview()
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
        .sheet(isPresented: $editing, onDismiss: loadReview) {
            HikingReviewEditorView(session: session, record: record,
                                   onClose: { editing = false }, onSaved: {
                                       editing = false
                                       showSaveFeedback = true
                                   }, initialPhotoSection: editingPhotos)
                .presentationDetents([.large])
        }
        .sheet(item: $selectedWaypoint) { point in
            HikingWaypointDetail(waypoint: point)
        }
        .fullScreenCover(isPresented: $showMap) {
            NavigationStack {
                routeMap(interactive: true)
                    .navigationTitle("活动轨迹").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { showMap = false } } }
            }
            .sheet(item: $selectedMapWaypoint) { point in HikingWaypointDetail(waypoint: point) }
            .sheet(item: $selectedCluster) { HikingWaypointClusterList(waypoints: $0.members) }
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
        .confirmationDialog("删除这次活动？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除活动", role: .destructive) {
                if session.delete(record) {
                    if let onDeleted { onDeleted() } else { dismiss() }
                } else { deleteError = true }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("本机的轨迹、评价、草稿和活动照片将一起删除。") }
        .alert("删除失败", isPresented: $deleteError) { Button("好") {} } message: {
            Text(session.locationMessage ?? "请稍后重试。")
        }
    }

    private func loadReview() {
        do {
            review = try session.review(for: record)
            readError = nil
            headerPage = 0
        } catch { readError = error.localizedDescription }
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
        Button { showMap = true } label: {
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
                            })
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
            Button { editingPhotos = false; editing = true } label: {
                Label(review == nil ? "添加评价和照片" : "编辑评价和照片", systemImage: "square.and.pencil")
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

    private var metrics: some View {
        let duration = Duration.seconds(record.seconds).formatted(.time(pattern: .hourMinuteSecond))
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
            metric("\(String(format: "%.2f", record.distanceMeters / 1000)) km", "距离")
            metric("\(Int(record.ascentMeters.rounded())) m", "爬升")
            metric(duration, "有效用时")
            metric(moving ?? "—", "估算移动用时")
            metric(pace, "移动配速 / km")
            metric(total, "总历时")
        }.padding(.vertical, 4)
    }

    private func metric(_ value: String, _ name: String) -> some View {
        VStack(spacing: 5) {
            Text(value).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.65)
            Text(name).font(.caption).foregroundStyle(.secondary)
        }.accessibilityElement(children: .combine)
    }

    private var album: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("活动照片").font(.title3.bold())
                Spacer()
                Button {
                    editingPhotos = true
                    editing = true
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
