import SwiftUI
import CoreLocation
import MapKit

struct HikingSavedActivityView: View {
    @ObservedObject var session: HikingRecordingSession
    let record: HikingSavedRecord
    var onDeleted: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var review: HikingReview?
    @State private var segments: [[CLLocationCoordinate2D]] = []
    @State private var editing = false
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
                    LabeledContent("有效轨迹点", value: String(record.pointCount))
                    if !photos.isEmpty { album }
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
        .task(id: record.id) { segments = session.segments(for: record); loadReview() }
        .sheet(isPresented: $editing, onDismiss: loadReview) {
            HikingReviewEditorView(session: session, record: record,
                                   onClose: { editing = false }, onSaved: { editing = false })
                .presentationDetents([.large])
        }
        .fullScreenCover(isPresented: $showMap) {
            NavigationStack {
                routeMap(interactive: true)
                    .navigationTitle("活动轨迹").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { showMap = false } } }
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
                    if !segments.isEmpty {
                        Button { showMap = true } label: {
                            routeMap(interactive: false)
                                .frame(width: 70, height: 70).clipShape(RoundedRectangle(cornerRadius: 14))
                                .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white, lineWidth: 2))
                        }.buttonStyle(.plain).accessibilityLabel("查看活动轨迹").padding(12)
                    }
                }
        } else if !segments.isEmpty {
            Button { showMap = true } label: { routeMap(interactive: false).frame(height: 240) }
                .buttonStyle(.plain).accessibilityLabel("查看活动轨迹")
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

    private func routeMap(interactive: Bool) -> some View {
        Map(interactionModes: interactive ? .all : []) {
            ForEach(segments.indices, id: \.self) { index in
                let segment = segments[index]
                if segment.count > 1 {
                    MapPolyline(coordinates: segment).stroke(.green, lineWidth: 4)
                } else if let only = segment.first {
                    Marker("轨迹点", coordinate: only)
                }
            }
        }.allowsHitTesting(interactive)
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
        let pace = record.distanceMeters > 0 ? Duration.seconds(Int(Double(record.seconds) * 1000 / record.distanceMeters)).formatted(.time(pattern: .minuteSecond)) : "—"
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 20) {
            metric("\(String(format: "%.2f", record.distanceMeters / 1000)) km", "距离")
            metric("\(Int(record.ascentMeters.rounded())) m", "爬升")
            metric(duration, "有效用时")
            metric("\(Int(record.descentMeters.rounded())) m", "下降")
            metric(pace, "活动配速 / km")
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
            Text("活动照片").font(.title3.bold())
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
