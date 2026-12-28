import SwiftUI

/// Keep the tapped group's membership fixed while edits and deletions update its contents.
struct HikingRecordingWaypointBrowser: View {
    @ObservedObject var session: HikingRecordingSession
    let members: Set<String>
    @Binding var highlighted: String?
    @Environment(\.dismiss) private var dismiss
    @State private var selection: String
    @State private var editing = false
    @State private var deleting = false
    @State private var title = ""
    @State private var note = ""
    @State private var failure: String?
    @State private var fullScreen = false
    @Namespace private var zoom

    init(session: HikingRecordingSession, points: [HikingWaypoint], start: String, highlighted: Binding<String?>) {
        self.session = session
        members = Set(points.map(\.id))
        _selection = State(initialValue: start)
        _highlighted = highlighted
    }

    var body: some View {
        let points = session.waypoints.filter { members.contains($0.id) }
        NavigationStack {
            if let index = points.firstIndex(where: { $0.id == selection }) {
                let point = points[index]
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            metric(L10n.ui("距起点"), point.distanceMeters.map(RecordingRouteDistance.text))
                            metric(L10n.ui("标记海拔"), point.altitudeMeters.map { "\(Int($0.rounded())) m" })
                            Spacer()
                            Button { move(index - 1, in: points) } label: {
                                Image(systemName: "chevron.left").frame(width: 36, height: 44)
                            }.disabled(index == 0).accessibilityLabel(L10n.ui("上一处"))
                            Text("\(index + 1) / \(points.count)").monospacedDigit().font(.subheadline)
                            Button { move(index + 1, in: points) } label: {
                                Image(systemName: "chevron.right").frame(width: 36, height: 44)
                            }.disabled(index + 1 == points.count).accessibilityLabel(L10n.ui("下一处"))
                        }
                        TabView(selection: $selection) {
                            ForEach(points) { item in
                                page(item).tag(item.id)
                            }
                        }
                        .tabViewStyle(.page(indexDisplayMode: .never))
                        .frame(height: 190).clipShape(.rect(cornerRadius: 15))
                        if !point.note.isEmpty { Text(point.note).textSelection(.enabled) }
                        Text(point.createdAt.formatted(date: .abbreviated, time: .standard))
                            .font(.footnote).foregroundStyle(.secondary)
                        Text(String(format: "%.6f°, %.6f°", point.coordinate.latitude, point.coordinate.longitude))
                            .font(.footnote.monospacedDigit()).foregroundStyle(.secondary).textSelection(.enabled)
                    }.padding(.horizontal, 18).padding(.bottom)
                }
                .navigationTitle(point.title).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("完成")) { dismiss() } }
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button(L10n.ui("编辑标记"), systemImage: "pencil") {
                                title = point.title
                                note = point.note
                                editing = true
                            }
                            Button(L10n.ui("删除标记"), systemImage: "trash", role: .destructive) { deleting = true }
                        } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel(L10n.ui("标记操作"))
                    }
                }
                .alert(L10n.ui("编辑标记"), isPresented: $editing) {
                    TextField(L10n.ui("名称"), text: $title)
                    TextField(L10n.ui("说明"), text: $note)
                    Button(L10n.ui("取消"), role: .cancel) {}
                    Button(L10n.ui("保存")) {
                        do { try session.changeWaypoint(id: point.id, edits: (title.trimmingCharacters(in: .whitespacesAndNewlines), note)) }
                        catch { failure = error.localizedDescription }
                    }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .alert(point.photoURL == nil ? L10n.ui("删除这个标记？") : L10n.ui("删除这个标记及其照片？"), isPresented: $deleting) {
                    Button(L10n.ui("取消"), role: .cancel) {}
                    Button(L10n.ui("删除"), role: .destructive) {
                        do {
                            try session.changeWaypoint(id: point.id, edits: nil)
                            if points.count == 1 { highlighted = nil; dismiss() }
                            else { move(index + 1 < points.count ? index + 1 : index - 1, in: points) }
                        } catch { failure = error.localizedDescription }
                    }
                }
                .imagePreviewPresentation(isPresented: $fullScreen, sourceID: selection, in: zoom) {
                    let photos = points.flatMap { point in point.photoURLs.map { (point: point, url: $0) } }
                    if let start = photos.firstIndex(where: { $0.point.id == selection }) {
                        UnifiedFilePreview(count: photos.count, startIndex: start, onSelection: { index in
                            if photos.indices.contains(index) { selection = photos[index].point.id }
                        }, thumbnail: { index in
                            await HikingWaypointThumbnail.mapImage(at: photos[index].url)
                        }) { index, files in
                            try await files.image(at: photos[index].url, title: photos[index].point.title)
                        }
                    }
                }
            }
        }
        .onChange(of: selection, initial: true) { highlighted = selection }
        .alert(L10n.ui("无法修改标记"), isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button(L10n.ui("好")) {}
        } message: { Text(failure ?? "") }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }

    private func move(_ index: Int, in points: [HikingWaypoint]) {
        guard points.indices.contains(index) else { return }
        selection = points[index].id
    }

    private func metric(_ label: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value ?? "—").font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }.accessibilityElement(children: .combine)
    }

    @ViewBuilder private func page(_ point: HikingWaypoint) -> some View {
        if let url = point.photoURL {
            Button { fullScreen = true } label: {
                HikingWaypointThumbnail(url: url, fit: true, pixels: 900)
                    .overlay(alignment: .bottomTrailing) {
                        Label("\(point.photoURLs.count)", systemImage: "photo.stack")
                            .padding(10).background(.regularMaterial, in: Capsule()).padding(8)
                    }
            }.buttonStyle(.plain).accessibilityLabel(L10n.ui("放大照片"))
                .matchedTransitionSource(id: point.id, in: zoom)
        } else {
            Label(point.title, systemImage: point.symbol).font(.title3)
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary)
        }
    }
}
