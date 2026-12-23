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
        TabView(selection: $index) {
            ForEach(items.indices, id: \.self) { page in
                CameraPreviewPage(
                    page: page, input: items[page], selected: page == index, resolved: resolvedImage?(page),
                    preview: frames[page] ?? (initialFrame?.page == page ? initialFrame?.image : nil),
                    failed: failed && page == index, retry: retry
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .tag(page)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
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
    let preview: UIImage?
    let failed: Bool
    let retry: () -> Void
    @State private var image: UIImage?
    @State private var decodeFailed = false
    @State private var attempt = 0

    var body: some View {
        Group {
            if let resolved {
                SecondCameraMediaPreviewViewport(item: .init(
                    id: pageID, title: "图片", revision: 0, thumbnail: nil,
                    content: .image(resolved)
                ), contentInsets: .zero)
            } else if let image, let input {
                SecondCameraMediaPreviewViewport(item: .init(
                    id: input.id, title: input.resolvedDisplayName, revision: 0, thumbnail: nil,
                    content: .image(image)
                ), contentInsets: .zero)
            } else {
                PreviewImageLoading(page: page, load: nil, prepared: preview, selected: selected,
                                    failed: failed || decodeFailed) {
                    if decodeFailed { attempt += 1 } else { retry() }
                }
            }
        }
        .task(id: DecodeID(input: input?.id, attempt: attempt)) {
            decodeFailed = false
            guard let input else { image = nil; return }
            let result = await HikingImageDecoder.shared.image(at: input.fileURL, pixels: 4096)
            guard !Task.isCancelled else { return }
            if let result { image = result }
            else { image = nil; decodeFailed = true }
        }
        .onDisappear { image = nil }
    }

    private struct DecodeID: Equatable {
        let input: UUID?
        let attempt: Int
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
            accessibilityLabelText: "第 \(page + 1) 张，共 \(count) 张", onSelect: select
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
