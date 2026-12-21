import QuickLook
import SwiftUI

struct QuickLookPreviewBridge: UIViewControllerRepresentable {
    let inputs: [FilePreviewInput?]
    let startIndex: Int
    let onSelect: (Int) -> Void
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        let coordinator = context.coordinator
        controller.dataSource = coordinator
        controller.delegate = coordinator
        controller.currentPreviewItemIndex = startIndex
        coordinator.observation = controller.observe(\.currentPreviewItemIndex, options: [.new]) { [weak coordinator] controller, _ in
            Task { @MainActor [weak controller, weak coordinator] in
                guard let index = controller?.currentPreviewItemIndex,
                      let coordinator, coordinator.items.indices.contains(index) else { return }
                coordinator.onSelect(index)
            }
        }
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        // Never reset the user's swipe position when a download finishes.
        let items = context.coordinator.items
        for index in inputs.indices where items[index].input != inputs[index] {
            items[index].input = inputs[index]
            if index == controller.currentPreviewItemIndex { controller.refreshCurrentPreviewItem() }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
        let items: [PreviewItem]
        let onSelect: (Int) -> Void
        let onDismiss: () -> Void
        var observation: NSKeyValueObservation?

        init(_ preview: QuickLookPreviewBridge) {
            items = preview.inputs.map(PreviewItem.init)
            onSelect = preview.onSelect
            onDismiss = preview.onDismiss
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { items.count }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            items[index]
        }

        func previewControllerWillDismiss(_ controller: QLPreviewController) { onDismiss() }
    }

    final class PreviewItem: NSObject, QLPreviewItem {
        var input: FilePreviewInput?
        init(_ input: FilePreviewInput?) { self.input = input }
        var previewItemURL: URL? { input?.fileURL }
        var previewItemTitle: String? { input?.resolvedDisplayName }
    }
}
