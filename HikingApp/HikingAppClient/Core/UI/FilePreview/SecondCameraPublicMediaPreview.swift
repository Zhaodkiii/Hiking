import ImageIO
import SwiftUI

/// Read-only gallery. The camera owns the zoom/pan implementation and the rail cell design.
struct SecondCameraPublicMediaPreview: View {
    let items: [FilePreviewInput?]
    @Binding var index: Int
    let thumbnail: UnifiedFilePreview.Thumbnail?
    let failed: Bool
    let retry: () -> Void
    let close: () -> Void

    var body: some View {
        TabView(selection: $index) {
            ForEach(items.indices, id: \.self) { page in
                Group {
                    if let item = items[page] {
                        CameraPreviewPage(input: item)
                    } else if failed && page == index {
                        Button("加载失败，重试", systemImage: "arrow.clockwise", action: retry)
                            .buttonStyle(.bordered)
                    } else {
                        ProgressView().tint(.white)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .tag(page)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .overlay(alignment: .topLeading) {
            Button(action: close) {
                Image(systemName: "xmark").font(.headline).foregroundStyle(.white)
                    .frame(width: 44, height: 44).background(.black.opacity(0.55), in: Circle())
            }
            .accessibilityLabel("关闭")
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
                                               selected: page == index, load: thumbnail) {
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

private struct CameraPreviewPage: View {
    let input: FilePreviewInput
    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Group {
            if failed {
                Button("解码失败，重试", systemImage: "arrow.clockwise") { attempt += 1 }
            } else {
                SecondCameraMediaPreviewViewport(item: .init(
                    id: input.id, title: input.resolvedDisplayName, revision: 0, thumbnail: nil,
                    content: image.map { .image($0) } ?? .loading
                ), contentInsets: .zero)
            }
        }
        .task(id: attempt) {
            failed = false
            let result = await CameraPreviewDecoder.image(input.fileURL, pixels: 4096)
            guard !Task.isCancelled else { return }
            image = result
            failed = result == nil
        }
    }
}

private struct CameraPreviewThumbnail: View {
    let input: FilePreviewInput?
    let page: Int
    let count: Int
    let selected: Bool
    let load: UnifiedFilePreview.Thumbnail?
    let select: () -> Void
    @State private var image: UIImage?

    var body: some View {
        SecondCameraPreviewRailCellView(
            thumbnail: image, isSelected: selected,
            accessibilityLabelText: "第 \(page + 1) 张，共 \(count) 张", onSelect: select
        )
        .task(id: input?.id) {
            guard image == nil else { return }
            let result: UIImage?
            if let input {
                result = await CameraPreviewDecoder.image(input.fileURL, pixels: 144)
            } else {
                result = await load?(page)
            }
            if !Task.isCancelled { image = result }
        }
    }
}

private enum CameraPreviewDecoder {
    @concurrent static func image(_ url: URL, pixels: Int) async -> UIImage? {
        guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}
