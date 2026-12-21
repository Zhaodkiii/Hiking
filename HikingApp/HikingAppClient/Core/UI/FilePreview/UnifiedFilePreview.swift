import SwiftUI

/// Both renderers use the same selection, file lifetime and on-demand loading.
struct UnifiedFilePreview: View {
    typealias Loader = @MainActor (Int, PreviewImageFiles) async throws -> FilePreviewInput
    typealias Thumbnail = @MainActor (Int) async -> UIImage?
    private let thumbnail: Thumbnail?
    private let style: ImagePreviewStyle
    private let load: Loader
    private let onClose: (() -> Void)?
    private let onSelection: ((Int) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var files = PreviewImageFiles()
    @State private var items: [FilePreviewInput?]
    @State private var index: Int
    @State private var retry = 0
    @State private var failedIndex: Int?

    init(inputs: [FilePreviewInput], startIndex: Int = 0, onClose: (() -> Void)? = nil) {
        self.init(count: inputs.count, startIndex: startIndex, style: AppEnvironment.imagePreviewStyle.resolved(for: inputs), onClose: onClose) { index, _ in
            inputs[index]
        }
        _items = State(initialValue: inputs.map { $0.isLocalFileAvailable ? $0 : nil })
    }

    init(count: Int, startIndex: Int = 0, style: ImagePreviewStyle = AppEnvironment.imagePreviewStyle,
         onSelection: ((Int) -> Void)? = nil,
         thumbnail: Thumbnail? = nil, onClose: (() -> Void)? = nil, load: @escaping Loader) {
        _items = State(initialValue: Array(repeating: nil, count: count))
        _index = State(initialValue: min(max(0, startIndex), max(0, count - 1)))
        self.style = style
        self.thumbnail = thumbnail
        self.onSelection = onSelection
        self.onClose = onClose
        self.load = load
    }

    var body: some View {
        Group {
            if style == .secondCamera && !items.isEmpty {
                SecondCameraPublicMediaPreview(
                    items: items, index: Binding(get: { index }, set: select),
                    thumbnail: thumbnail, failed: failedIndex == index,
                    retry: { retry += 1 }, close: close
                )
            } else {
                quickLook
            }
        }
        .task(id: [index, retry]) {
            failedIndex = nil
            guard items.indices.contains(index), items[index] == nil else { return }
            let page = index
            do {
                let input = try await load(page, files)
                try Task.checkCancellation()
                guard input.isLocalFileAvailable else { throw CocoaError(.fileNoSuchFile) }
                items[page] = input
            } catch {
                if !Task.isCancelled { failedIndex = page }
            }
        }
    }

    private func select(_ selected: Int) {
        guard items.indices.contains(selected), selected != index else { return }
        index = selected
        onSelection?(selected)
    }

    private var quickLook: some View {
        NavigationStack {
            ZStack {
                if items.contains(where: { $0 != nil }) {
                    QuickLookPreviewBridge(inputs: items, startIndex: index, onSelect: select, onDismiss: close)
                }
                if items.isEmpty {
                    ContentUnavailableView("没有可预览的文件", systemImage: "doc")
                } else if items[index] == nil {
                    Color(uiColor: .systemBackground).allowsHitTesting(false)
                    if failedIndex == index {
                        Button("加载失败，重试", systemImage: "arrow.clockwise") { retry += 1 }
                    } else {
                        ProgressView("正在加载")
                    }
                }
            }
            .navigationTitle(items.count > 1 ? "\(index + 1) / \(items.count)" : items.first.flatMap { $0?.resolvedDisplayName } ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成", action: close) } }
        }
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }
}
