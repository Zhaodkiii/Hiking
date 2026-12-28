import SwiftUI

struct HikingWaypointThumbnail: View {
    let url: URL
    var fit = false
    var pixels: Int?
    @State private var displayed: URL?
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(uiColor: .secondarySystemBackground)
                if let image, displayed == url {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
                        .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                } else {
                    if fit && displayed == url {
                        Label(L10n.ui("照片暂不可用"), systemImage: "photo.badge.exclamationmark")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Image(systemName: "photo").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task(id: url) {
            guard displayed != url || image == nil else { return }
            let result = await HikingImageDecoder.shared.image(at: url, pixels: pixels ?? (fit ? 1280 : 320))
            guard !Task.isCancelled else { return }
            image = result
            displayed = url
        }
    }

    static func mapImage(at url: URL) async -> UIImage? {
        await HikingImageDecoder.shared.image(at: url, pixels: 144)
    }
}

struct HikingWaypointDetail: View {
    let waypoint: HikingWaypoint
    @Environment(\.dismiss) private var dismiss
    @Namespace private var photoTransition
    @State private var showPhoto = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let url = waypoint.photoURL {
                        if FileManager.default.fileExists(atPath: url.path) {
                            Button { showPhoto = true } label: {
                                HikingWaypointThumbnail(url: url, fit: true)
                                    .frame(height: 260)
                                    .clipShape(RoundedRectangle(cornerRadius: 16))
                                    .overlay(alignment: .bottomTrailing) {
                                        Label("\(waypoint.photoURLs.count)", systemImage: "photo.stack")
                                            .padding(9).background(.regularMaterial, in: Capsule()).padding(8)
                                    }
                            }.buttonStyle(.plain)
                            .matchedTransitionSource(id: 0, in: photoTransition)
                            .accessibilityLabel(L10n.ui("查看沿途照片原图"))
                        } else {
                            ContentUnavailableView(L10n.ui("本机未找到照片文件"), systemImage: "photo")
                        }
                    }
                    Label(waypoint.title, systemImage: waypoint.symbol).font(.title2.bold())
                    LabeledContent(L10n.ui("距起点"), value: waypoint.distanceMeters.map(RecordingRouteDistance.text) ?? "—")
                    LabeledContent(L10n.ui("标记海拔"), value: waypoint.altitudeMeters.map { "\(Int($0.rounded())) m" } ?? "—")
                    LabeledContent(L10n.ui("记录时间"), value: waypoint.createdAt.formatted(date: .abbreviated, time: .standard))
                    LabeledContent(L10n.ui("纬度"), value: String(format: "%.6f°", waypoint.coordinate.latitude)).textSelection(.enabled)
                    LabeledContent(L10n.ui("经度"), value: String(format: "%.6f°", waypoint.coordinate.longitude)).textSelection(.enabled)
                    if !waypoint.note.isEmpty {
                        Divider()
                        Text(waypoint.note).textSelection(.enabled)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
            .navigationTitle(L10n.ui("沿途标记")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.ui("完成")) { dismiss() } } }
            .imagePreviewPresentation(isPresented: $showPhoto, in: photoTransition) {
                if !waypoint.photoURLs.isEmpty {
                    UnifiedFilePreview(count: waypoint.photoURLs.count) { index, files in
                        try await files.image(at: waypoint.photoURLs[index], title: L10n.ui("沿途照片"))
                    }
                }
            }
        }
    }
}
