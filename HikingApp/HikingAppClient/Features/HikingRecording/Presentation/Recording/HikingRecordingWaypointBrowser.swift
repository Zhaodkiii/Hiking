import CoreLocation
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
    @Environment(\.appFeedback) private var feedback
    @Binding var sheetHeight: CGFloat

    init(session: HikingRecordingSession, points: [HikingWaypoint], start: String, highlighted: Binding<String?>, sheetHeight: Binding<CGFloat>) {
        self.session = session
        members = Set(points.map(\.id))
        _selection = State(initialValue: start)
        _highlighted = highlighted
        _sheetHeight = sheetHeight
    }

    var body: some View {
        let points = session.waypoints.filter { members.contains($0.id) }
        Group {
            if let index = points.firstIndex(where: { $0.id == selection }) {
                let point = points[index]
                WaypointSheetContent(point: point, points: points, selection: $selection, sheetHeight: $sheetHeight,
                    edit: {
                        title = point.title
                        note = point.note
                        editing = true
                    }, delete: { deleting = true })
                .alert(L10n.ui("编辑标记"), isPresented: $editing) {
                    TextField(L10n.ui("名称"), text: $title)
                    TextField(L10n.ui("说明"), text: $note)
                    Button(L10n.ui("取消"), role: .cancel) {}
                    Button(L10n.ui("保存")) {
                        do { try session.changeWaypoint(id: point.id, edits: (title.trimmingCharacters(in: .whitespacesAndNewlines), note)) }
                        catch { feedback.error(error.localizedDescription, title: L10n.ui("无法修改标记"), source: "recording.waypoint") }
                    }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .alert(point.photoURL == nil ? L10n.ui("删除这个标记？") : L10n.ui("删除这个标记及其照片？"), isPresented: $deleting) {
                    Button(L10n.ui("取消"), role: .cancel) {}
                    Button(L10n.ui("删除"), role: .destructive) {
                        do {
                            try session.changeWaypoint(id: point.id, edits: nil)
                            if points.count == 1 { highlighted = nil; dismiss() }
                            else { selection = points[index + 1 < points.count ? index + 1 : index - 1].id }
                        } catch { feedback.error(error.localizedDescription, title: L10n.ui("无法修改标记"), source: "recording.waypoint") }
                    }
                }
            }
        }
        .onChange(of: selection, initial: true) { highlighted = selection }
    }
}

/// Legacy recordings store the selected labels in the title or the first line of the note.
struct WaypointSummary {
    let title: String
    let note: String
    let icon: String
    let tags: [WaypointMarkers.Option]

    static func nearby(_ point: HikingWaypoint, in points: [HikingWaypoint]) -> [HikingWaypoint] {
        let origin = CLLocation(latitude: point.coordinate.latitude, longitude: point.coordinate.longitude)
        return points.filter {
            $0.id == point.id || origin.distance(from: CLLocation(latitude: $0.coordinate.latitude,
                                                                  longitude: $0.coordinate.longitude)) <= 100
        }
    }

    init(_ point: HikingWaypoint) {
        let options = WaypointMarkers.options
        let primary = options.first { $0.symbol == point.symbol }
        let lines = point.note.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        // Require a complete list and a matching primary symbol before interpreting user text.
        func markers(_ text: String) -> [WaypointMarkers.Option] {
            guard primary != nil, !text.isEmpty else { return [] }
            let names = text.components(separatedBy: text.contains("、") ? "、" : ", ")
            let items = names.compactMap { name in
                options.first { $0.name == name || L10n.ui($0.name) == name }
            }
            return items.count == names.count && items.first?.symbol == point.symbol ? items : []
        }
        let fromTitle = markers(point.title)
        let fromNote = fromTitle.isEmpty ? markers(String(lines.first ?? "")) : []
        note = fromNote.isEmpty ? point.note : (lines.count == 2 ? String(lines[1]) : "")
        title = fromTitle.count > 1 ? L10n.ui("沿途标记") : point.title
        tags = fromTitle.count > 1 ? fromTitle : fromNote
        if !tags.isEmpty {
            icon = "📍"
        } else {
            icon = primary?.emoji ?? (point.photoURL == nil ? "📍" : "📷")
        }
    }
}

struct WaypointSheetContent: View {
    let point: HikingWaypoint
    let points: [HikingWaypoint]
    @Binding var selection: String
    @Binding var sheetHeight: CGFloat
    let edit: () -> Void
    let delete: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.appFeedback) private var feedback
    @State private var photoIndex = 0
    @State private var fullScreen = false
    @Namespace private var zoom

    var body: some View {
        let summary = WaypointSummary(point)
        let urls = point.photoURLs
        let initialHeight: CGFloat = urls.isEmpty ? 200 : 410
        let height = sheetHeight > 0 ? sheetHeight : initialHeight
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header(summary)
                if !summary.tags.isEmpty {
                    ReviewTagLayout {
                        ForEach(Array(summary.tags.enumerated()), id: \.offset) { _, tag in
                            HStack(spacing: 5) {
                                Text(verbatim: tag.emoji).accessibilityHidden(true)
                                Text(L10n.ui(tag.name)).font(.subheadline.weight(.medium))
                            }
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(Color(.secondarySystemBackground), in: Capsule())
                        }
                    }
                }
                if !urls.isEmpty { gallery(urls) }
                if !summary.note.isEmpty {
                    Text(summary.note).font(.body).lineSpacing(3).textSelection(.enabled)
                }
                if urls.isEmpty || !summary.note.isEmpty { Divider() }
                metadata
                if points.count > 1 {
                    Divider()
                    pointPicker
                }
            }
            .padding(.horizontal, 18).padding(.top, 24).padding(.bottom, points.count > 1 ? 16 : 4)
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { sheetHeight = min($0, 620) }
        }
        .scrollBounceBehavior(.basedOnSize)
        .buttonStyle(.plain)
        .presentationBackground(Color(.systemBackground))
        .presentationDragIndicator(.visible)
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(height), .large])
        .imagePreviewPresentation(isPresented: $fullScreen, sourceID: photoIndex, in: zoom) {
            UnifiedFilePreview(count: urls.count, startIndex: photoIndex, thumbnail: { index in
                await HikingWaypointThumbnail.mapImage(at: urls[index])
            }) { index, files in
                try await files.image(at: urls[index], title: point.title)
            }
        }
    }

    private var timestamp: String {
        let date = point.createdAt
        if Calendar.current.isDateInToday(date) {
            return L10n.ui("今天") + " " + date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func header(_ summary: WaypointSummary) -> some View {
        HStack(spacing: 10) {
            Text(verbatim: summary.icon).font(.system(size: 32))
                .frame(width: 56, height: 56)
                .background(summary.icon == "⚠️" ? Color.yellow.opacity(0.22) : Color(.secondarySystemBackground), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(summary.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text(timestamp)
                    .font(.subheadline).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 0) {
                Menu {
                    Button(L10n.ui("编辑标记"), systemImage: "pencil", action: edit)
                    Button(L10n.ui("删除标记"), systemImage: "trash", role: .destructive, action: delete)
                } label: {
                    actionIcon("ellipsis")
                }.accessibilityLabel(L10n.ui("标记操作"))
                Button { dismiss() } label: {
                    actionIcon("xmark")
                }.accessibilityLabel(L10n.ui("关闭"))
            }
        }
    }

    private func actionIcon(_ name: String) -> some View {
        Image(systemName: name).font(.subheadline.bold()).foregroundStyle(.secondary)
            .frame(width: 34, height: 34).background(Color(.systemGray6), in: Circle())
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }

    private var metadata: some View {
        let coordinates = String(format: "%.6f°, %.6f°", point.coordinate.latitude, point.coordinate.longitude)
        return VStack(alignment: .leading, spacing: 2) {
            if point.distanceMeters != nil || point.altitudeMeters != nil {
                ReviewTagLayout {
                    if let distance = point.distanceMeters, distance.isFinite {
                        metric("point.topleft.down.to.point.bottomright.curvepath",
                               L10n.ui("距起点 {1}", RecordingRouteDistance.text(distance)))
                    }
                    if let altitude = point.altitudeMeters, altitude.isFinite {
                        metric("mountain.2", L10n.ui("海拔 {1} 米", "\(Int(altitude.rounded()))"))
                    }
                }
            }
            Button {
                UIPasteboard.general.string = coordinates
                feedback.success(L10n.ui("已复制坐标"), source: "recording.waypoint")
            } label: {
                HStack {
                    Text(coordinates).font(.footnote.monospacedDigit())
                    Spacer()
                    Image(systemName: "square.on.square").font(.subheadline)
                }.foregroundStyle(.secondary).frame(minHeight: 44).contentShape(Rectangle())
            }.accessibilityLabel(L10n.ui("复制坐标")).accessibilityValue(coordinates)
        }
    }

    private func metric(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(Color.outingGreen).accessibilityHidden(true)
            Text(text)
        }.font(.subheadline.weight(.medium)).padding(.trailing, 8)
    }

    private func gallery(_ urls: [URL]) -> some View {
        GeometryReader { geo in
            HStack(spacing: 4) {
                tile(urls[0], index: 0, count: urls.count)
                if urls.count == 2 {
                    tile(urls[1], index: 1, count: 2)
                } else if urls.count > 2 {
                    VStack(spacing: 4) {
                        tile(urls[1], index: 1, count: urls.count)
                        tile(urls[2], index: 2, count: urls.count)
                    }.frame(width: geo.size.width * 0.37)
                }
            }
        }.frame(height: 206).clipShape(.rect(cornerRadius: 16))
    }

    private func tile(_ url: URL, index: Int, count: Int) -> some View {
        let extra = index == 2 ? count - 3 : 0
        return Button {
            photoIndex = index
            fullScreen = true
        } label: {
            HikingWaypointThumbnail(url: url, pixels: index == 0 ? 1200 : 720)
                .overlay {
                    if extra > 0 {
                        Color.black.opacity(0.36)
                        Text("+\(extra)").font(.title2.bold()).foregroundStyle(.white)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if count == 1 {
                        Image(systemName: "arrow.up.right.and.arrow.down.left").font(.subheadline.bold())
                            .foregroundStyle(.white).padding(9).background(.black.opacity(0.44), in: Circle()).padding(10)
                    }
                }.contentShape(Rectangle())
        }
        .matchedTransitionSource(id: index, in: zoom)
        .accessibilityLabel(L10n.ui("照片 {1}", "\(index + 1)") + " / \(count)")
        .accessibilityHint(extra > 0 ? L10n.ui("还有 {1} 张照片", "\(extra)") : L10n.ui("放大照片"))
    }

    private var pointPicker: some View {
        VStack(spacing: 10) {
            HStack {
                Text(L10n.ui("附近标记")).font(.headline)
                Spacer()
                if let index = points.firstIndex(where: { $0.id == selection }) {
                    Text("\(index + 1) / \(points.count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 8) {
                        ForEach(points) { item in
                            let active = item.id == selection
                            Button { selection = item.id } label: {
                                HStack(spacing: 7) {
                                    if let url = item.photoURL {
                                        HikingWaypointThumbnail(url: url, pixels: 144)
                                            .frame(width: 34, height: 34).clipShape(.rect(cornerRadius: 8))
                                    } else {
                                        Text(verbatim: WaypointSummary(item).icon).font(.title2)
                                    }
                                    Text(item.title).font(.subheadline.weight(.medium)).lineLimit(1)
                                        .frame(maxWidth: 110)
                                }
                                .padding(.horizontal, 10).frame(minHeight: 52)
                                .background(active ? Color.outingGreen.opacity(0.1) : Color(.secondarySystemBackground),
                                            in: .rect(cornerRadius: 13))
                                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(active ? Color.outingGreen : .clear, lineWidth: 2))
                            }.id(item.id).accessibilityAddTraits(active ? .isSelected : [])
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onChange(of: selection, initial: true) { proxy.scrollTo(selection, anchor: .center) }
            }
        }
    }
}
