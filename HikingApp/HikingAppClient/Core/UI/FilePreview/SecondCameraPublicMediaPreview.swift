import SwiftUI

/// Read-only gallery. The camera owns the zoom/pan implementation and the rail cell design.
struct SecondCameraPublicMediaPreview: View {
    let items: [FilePreviewInput?]
    @Binding var index: Int
    var initialFrame: (page: Int, image: UIImage)? = nil
    var resolvedImage: ((Int) -> UIImage?)? = nil
    let thumbnail: UnifiedFilePreview.Thumbnail?
    let placeholder: UnifiedFilePreview.Thumbnail?
    let failed: Bool
    let retry: () -> Void
    let close: () -> Void
    @State private var frames = PreviewNeighborhood()

    var body: some View {
        PhotoPager(count: items.count, index: $index) { page in
            CameraPreviewPage(
                page: page, input: items[page], selected: page == index, resolved: resolvedImage?(page),
                frames: frames, initial: initialFrame?.page == page ? initialFrame?.image : nil,
                local: abs(page - index) > 1 ? placeholder : nil,
                failed: failed && page == index, retry: retry
            )
        }
        .task(id: index) {
            await frames.prepare(index: index, count: items.count, local: placeholder)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            frames.trim(to: index)
        }
        .overlay(alignment: .topLeading) {
            Button(action: close) {
                Image(systemName: "xmark").font(.headline).foregroundStyle(.white)
                    .frame(width: 44, height: 44).background(.black.opacity(0.55), in: Circle())
            }
            .accessibilityLabel(L10n.ui("关闭"))
            .padding(12)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if items.count > 1 { rail }
        }
        .background(Color(.mijickBackgroundPrimary).ignoresSafeArea())
    }

    private var rail: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(items.indices, id: \.self) { page in
                        CameraPreviewThumbnail(input: items[page], page: page, count: items.count,
                                               selected: page == index, nearby: abs(page - index) <= 1, load: thumbnail,
                                               publish: { frames.offer($0, page: page) }) {
                            index = page
                        }.id(page)
                    }
                }.padding(.horizontal, 16)
            }
            .frame(height: 60)
            .onChange(of: index, initial: true) { _, value in
                reader.scrollTo(value, anchor: .center)
            }
        }
    }
}

/// Only retain the current page and immediate neighbors. Never start network work here.
@MainActor @Observable final class PreviewNeighborhood {
    private var frames: [Int: UIImage] = [:]
    private var center: Int?
    private var revision = UUID()

    subscript(_ page: Int) -> UIImage? { frames[page] }

    func offer(_ image: UIImage, page: Int) {
        guard let center, abs(page - center) <= 1 else { return }
        if let old = frames[page], old.size.width * old.scale >= image.size.width * image.scale { return }
        frames[page] = image
    }

    func trim(to page: Int) {
        revision = UUID()
        frames = frames.filter { $0.key == page }
    }

    func prepare(index: Int, count: Int, local: UnifiedFilePreview.Thumbnail?) async {
        let token = UUID()
        revision = token
        center = index
        frames = frames.filter { abs($0.key - index) <= 1 }
        guard let local else { return }
        for page in [index, index + 1, index - 1] where (0..<count).contains(page) {
            guard !Task.isCancelled, revision == token else { return }
            if let old = frames[page], old.size.width * old.scale >= 480 { continue }
            let image = await local(page)
            guard !Task.isCancelled, revision == token else { return }
            if let image { offer(image, page: page) }
        }
    }
}

private struct CameraPreviewPage: View {
    let page: Int
    let input: FilePreviewInput?
    let selected: Bool
    let resolved: UIImage?
    @State private var pageID = UUID()
    let frames: PreviewNeighborhood
    let initial: UIImage?
    let local: UnifiedFilePreview.Thumbnail?
    @State private var fallback: UIImage?
    private var preview: UIImage? { frames[page] ?? initial ?? fallback }
    let failed: Bool
    let retry: () -> Void
    @State private var image: UIImage?
    @State private var decodeFailed = false
    @State private var attempt = 0

    @Environment(\.displayScale) private var scale
    @State private var zoomed = false
    @State private var decodedID: UUID?
    @State private var decodedPixels = 0

    var body: some View {
        GeometryReader { geometry in
            let pixels = zoomed ? 4096 : min(4096, max(1, Int(ceil(max(geometry.size.width, geometry.size.height) * scale))))
            ZStack {
                if let frame = resolved ?? image ?? preview {
                    SecondCameraUIKitImagePreviewRepresentable(
                        imageID: pageID, image: frame, contentInsets: .zero, cornerRadius: 0,
                        onZoomChange: { zoomed = $0 }
                    )
                }
                if resolved == nil && (image == nil || failed || decodeFailed) {
                    PreviewImageLoading(page: page, load: nil, selected: selected,
                                        failed: failed || decodeFailed, showsPlaceholder: preview == nil && image == nil) {
                        if decodeFailed { attempt += 1 } else { retry() }
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .task {
                // Fast successive swipes can get ahead of the selected neighborhood.
                if !selected, input == nil, resolved == nil, preview == nil,
                   let local, let frame = await local(page), !Task.isCancelled {
                    fallback = frame
                }
            }
            .task(id: DecodeID(input: input?.id, attempt: attempt, pixels: pixels)) {
                decodeFailed = false
                guard let input else { image = nil; decodedID = nil; return }
                guard pixels > 1, decodedID != input.id || decodedPixels < pixels else { return }
                let result = await HikingImageDecoder.shared.image(at: input.fileURL, pixels: pixels)
                guard !Task.isCancelled else { return }
                if let result {
                    decodedID = input.id
                    decodedPixels = pixels
                    image = result
                } else if decodedID != input.id { decodeFailed = true }
            }
        }
    }

    private struct DecodeID: Equatable {
        let input: UUID?
        let attempt: Int
        let pixels: Int
    }
}

private struct CameraPreviewThumbnail: View {
    let input: FilePreviewInput?
    let page: Int
    let count: Int
    let selected: Bool
    let nearby: Bool
    let load: UnifiedFilePreview.Thumbnail?
    let publish: (UIImage) -> Void
    let select: () -> Void
    @State private var image: UIImage?

    var body: some View {
        SecondCameraPreviewRailCellView(
            thumbnail: image, isSelected: selected,
            accessibilityLabelText: L10n.ui("第 {1} 张，共 {2} 张", "\(page + 1)", "\(count)"), onSelect: select
        )
        .onChange(of: nearby) {
            if nearby, let image { publish(image) }
        }
        .task(id: input?.id) {
            if let image { publish(image); return }
            let result: UIImage?
            if let input {
                result = await HikingImageDecoder.shared.image(at: input.fileURL, pixels: 144)
            } else {
                result = await load?(page)
            }
            if let result, !Task.isCancelled { image = result; publish(result) }
        }
    }
}
