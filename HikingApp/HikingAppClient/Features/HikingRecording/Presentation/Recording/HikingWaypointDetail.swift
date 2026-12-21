import SwiftUI
import ImageIO

private actor WaypointImages {
    static let shared = WaypointImages()
    private let cache = NSCache<NSString, UIImage>()

    init() {
        cache.totalCostLimit = 20 * 1024 * 1024
    }

    func image(at url: URL, pixels: Int) -> UIImage? {
        let key = "\(pixels):\(url.path)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: thumbnail)
        cache.setObject(image, forKey: key, cost: thumbnail.bytesPerRow * thumbnail.height)
        return image
    }
}

struct HikingWaypointThumbnail: View {
    let url: URL
    var fit = false
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(uiColor: .secondarySystemBackground)
                if let image {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
                        .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                } else {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
            }
        }
        .task(id: url) {
            image = nil
            let result = await WaypointImages.shared.image(at: url, pixels: fit ? 1280 : 144)
            if !Task.isCancelled { image = result }
        }
    }

    static func mapImage(at url: URL) async -> UIImage? {
        await WaypointImages.shared.image(at: url, pixels: 144)
    }
}

struct HikingWaypointDetail: View {
    let waypoint: HikingWaypoint
    @Environment(\.dismiss) private var dismiss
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
                                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                                            .padding(9).background(.regularMaterial, in: Circle()).padding(8)
                                    }
                            }.buttonStyle(.plain).accessibilityLabel("查看沿途照片原图")
                        } else {
                            ContentUnavailableView("本机未找到照片文件", systemImage: "photo")
                        }
                    }
                    Label(waypoint.title, systemImage: waypoint.symbol).font(.title2.bold())
                    LabeledContent("记录时间", value: waypoint.createdAt.formatted(date: .abbreviated, time: .standard))
                    LabeledContent("纬度", value: String(format: "%.6f°", waypoint.coordinate.latitude)).textSelection(.enabled)
                    LabeledContent("经度", value: String(format: "%.6f°", waypoint.coordinate.longitude)).textSelection(.enabled)
                    if !waypoint.note.isEmpty {
                        Divider()
                        Text(waypoint.note).textSelection(.enabled)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
            .navigationTitle("沿途标记").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .imagePreviewPresentation(isPresented: $showPhoto) {
                if let url = waypoint.photoURL {
                    UnifiedFilePreview(count: 1) { _, files in
                        try await files.image(at: url, title: "沿途照片")
                    }
                }
            }
        }
    }
}
