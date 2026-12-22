import SwiftUI

enum ImagePreviewStyle {
    case quickLook
    case secondCamera

    func resolved(for inputs: [FilePreviewInput]) -> Self {
        !inputs.isEmpty && inputs.allSatisfy(\.isImage) ? self : .quickLook
    }
}

extension View {
    @ViewBuilder
    func imagePreviewPresentation<Content: View>(
        isPresented: Binding<Bool>, style: ImagePreviewStyle = AppEnvironment.imagePreviewStyle,
        onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        switch style {
        case .quickLook:
            sheet(isPresented: isPresented, onDismiss: onDismiss, content: content)
        case .secondCamera:
            fullScreenCover(isPresented: isPresented, onDismiss: onDismiss) {
                content().preferredColorScheme(.dark)
            }
        }
    }

    @ViewBuilder
    func imagePreviewPresentation<Item: Identifiable, Content: View>(
        item: Binding<Item?>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        switch AppEnvironment.imagePreviewStyle {
        case .quickLook:
            sheet(item: item, onDismiss: onDismiss, content: content)
        case .secondCamera:
            fullScreenCover(item: item, onDismiss: onDismiss) { content($0).preferredColorScheme(.dark) }
        }
    }

    func unifiedFilePreview(
        isPresented: Binding<Bool>, inputs: [FilePreviewInput], startIndex: Int = 0,
        onDismiss: (() -> Void)? = nil
    ) -> some View {
        imagePreviewPresentation(isPresented: isPresented, style: AppEnvironment.imagePreviewStyle.resolved(for: inputs),
                                 onDismiss: onDismiss) {
            UnifiedFilePreview(inputs: inputs, startIndex: startIndex) {
                isPresented.wrappedValue = false
            }
        }
    }
}
