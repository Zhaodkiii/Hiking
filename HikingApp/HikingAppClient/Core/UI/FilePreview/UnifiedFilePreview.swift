import SwiftUI

/// Both renderers use the same selection, file lifetime and on-demand loading.
struct UnifiedFilePreview: View {
    typealias Loader = @MainActor (Int, PreviewImageFiles) async throws -> FilePreviewInput
    typealias Thumbnail = @MainActor (Int) async -> UIImage?
    private let thumbnail: Thumbnail?
    private let placeholder: Thumbnail?
    private let initialFrame: (page: Int, image: UIImage)?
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
    @State private var upgrading = false
    @State private var upgradeIndex: Int?
    @Environment(\.dynamicTypeSize) private var typeSize

    init(inputs: [FilePreviewInput], startIndex: Int = 0, onClose: (() -> Void)? = nil) {
        self.init(count: inputs.count, startIndex: startIndex, style: AppEnvironment.imagePreviewStyle.resolved(for: inputs), onClose: onClose) { index, _ in
            inputs[index]
        }
        _items = State(initialValue: inputs.map { $0.isLocalFileAvailable ? $0 : nil })
    }

    init(count: Int, startIndex: Int = 0, style: ImagePreviewStyle = AppEnvironment.imagePreviewStyle,
         onSelection: ((Int) -> Void)? = nil,
         initialImage: UIImage? = nil, thumbnail: Thumbnail? = nil, placeholder: Thumbnail? = nil, onClose: (() -> Void)? = nil, load: @escaping Loader) {
        _items = State(initialValue: Array(repeating: nil, count: count))
        _index = State(initialValue: min(max(0, startIndex), max(0, count - 1)))
        self.style = style
        self.thumbnail = thumbnail
        self.placeholder = placeholder
        initialFrame = initialImage.map { (startIndex, $0) }
        self.onSelection = onSelection
        self.onClose = onClose
        self.load = load
    }

    var body: some View {
        Group {
            if style == .secondCamera && !items.isEmpty {
                SecondCameraPublicMediaPreview(
                    items: items, index: Binding(get: { index }, set: select),
                    initialFrame: initialFrame, thumbnail: thumbnail, placeholder: placeholder, failed: failedIndex == index,
                    retry: { retry += 1 }, close: close
                )
            } else {
                quickLook
            }
        }
        .safeAreaInset(edge: .bottom) {
            if items.indices.contains(index), items[index]?.isThumbnail == true {
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
                layout {
                    Text(upgrading ? L10n.ui("缩略图 · 正在加载大图") : L10n.ui("当前为缩略图"))
                    if !upgrading {
                        Button(L10n.ui("重新加载大图"), action: upgrade)
                            .frame(minHeight: 44)
                    }
                }.font(.subheadline).padding(.horizontal, 10)
                    .background(.regularMaterial, in: .rect(cornerRadius: 12))
                    .onReceive(NotificationCenter.default.publisher(for: .hikingPreviewNetworkRestored)) { _ in upgrade() }
            }
        }
        .task(id: [index, retry]) {
            failedIndex = nil
            guard items.indices.contains(index), items[index] == nil || upgradeIndex == index else { return }
            upgradeIndex = nil
            let page = index
            let generation = retry
            defer { if page == index && generation == retry { upgrading = false } }
            do {
                let input = try await load(page, files)
                try Task.checkCancellation()
                guard input.isLocalFileAvailable else { throw CocoaError(.fileNoSuchFile) }
                guard page == index, generation == retry else { return }
                // Keep the existing thumbnail on network failure. A recovered page replaces only itself.
                if input.isThumbnail && items[page]?.isThumbnail == true { return }
                items[page] = input
            } catch {
                if !Task.isCancelled, page == index, generation == retry {
                    if case DestinationAPIError.http(let status, _) = error, [401,403,404,410].contains(status) {
                        items[page] = nil
                    }
                    failedIndex = page
                }
            }
        }
    }

    private func upgrade() {
        guard !upgrading, items.indices.contains(index), items[index]?.isThumbnail == true else { return }
        upgrading = true
        upgradeIndex = index
        retry += 1
    }

    private func select(_ selected: Int) {
        guard items.indices.contains(selected), selected != index else { return }
        upgrading = false
        upgradeIndex = nil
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
                    ContentUnavailableView(L10n.ui("没有可预览的文件"), systemImage: "doc")
                } else if items[index] == nil {
                    Color(uiColor: .systemBackground).allowsHitTesting(false)
                    PreviewImageLoading(page: index, load: placeholder, failed: failedIndex == index) { retry += 1 }
                    if !items.contains(where: { $0 != nil }), items.count > 1 {
                        HStack {
                            Button(L10n.ui("上一张"), systemImage: "chevron.left") { select(index - 1) }
                                .disabled(index == 0)
                            Spacer()
                            Button(L10n.ui("下一张"), systemImage: "chevron.right") { select(index + 1) }
                                .disabled(index + 1 == items.count)
                        }
                        .labelStyle(.iconOnly).buttonStyle(.bordered).padding()
                    }
                }
            }
            .navigationTitle(items.count > 1 ? "\(index + 1) / \(items.count)" : items.first.flatMap { $0?.resolvedDisplayName } ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.ui("完成"), action: close) } }
        }
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }
}


/// Local-only, transient image while the selected original is being prepared.
struct PreviewImageLoading: View {
    let page: Int
    let load: UnifiedFilePreview.Thumbnail?
    var prepared: UIImage? = nil
    var selected = true
    let failed: Bool
    var showsPlaceholder = true
    let retry: () -> Void
    @State private var frame: UIImage?
    @State private var source: Int?
    @State private var loading = false

    var body: some View {
        ZStack(alignment: .bottom) {
            if let image = prepared ?? (source == page ? frame : nil) {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel(L10n.ui("当前为缩略图")).allowsHitTesting(false)
            } else if showsPlaceholder {
                Image(systemName: "photo").font(.title2).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityHidden(true)
            }
            if failed {
                Button(L10n.ui("加载失败，重试"), systemImage: "arrow.clockwise", action: retry)
                    .buttonStyle(.borderedProminent).padding(.bottom, 12)
            } else if loading && selected {
                ProgressView().controlSize(.small).padding(9)
                    .background(.regularMaterial, in: Circle()).padding(.bottom, 10)
                    .allowsHitTesting(false).accessibilityLabel(L10n.ui("正在加载大图"))
            }
        }
        .task(id: page) {
            guard let load else { return }
            let image = await load(page)
            guard !Task.isCancelled else { return }
            frame = image
            source = page
        }
        .task(id: selected ? page : nil) {
            loading = false
            guard selected else { return }
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { loading = true }
        }
    }
}


nonisolated extension Notification.Name {
    static let hikingPreviewNetworkRestored = Notification.Name("hiking.preview.networkRestored")
}
