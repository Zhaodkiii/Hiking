import SwiftUI

enum ImagePreviewStyle {
    case quickLook
    case secondCamera

    func resolved(for inputs: [FilePreviewInput]) -> Self {
        !inputs.isEmpty && inputs.allSatisfy(\.isImage) ? self : .quickLook
    }
}

private struct ImagePreviewTransition<ID: Hashable>: ViewModifier {
    let sourceID: ID
    let namespace: Namespace.ID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder func body(content: Content) -> some View {
        if let namespace, !reduceMotion {
            content.navigationTransition(.zoom(sourceID: sourceID, in: namespace))
        } else {
            content
        }
    }
}

extension View {
    @ViewBuilder
    func imagePreviewPresentation<ID: Hashable, Content: View>(
        isPresented: Binding<Bool>, style: ImagePreviewStyle = AppEnvironment.imagePreviewStyle,
        sourceID: ID = 0, in namespace: Namespace.ID? = nil,
        onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        switch style {
        case .quickLook:
            sheet(isPresented: isPresented, onDismiss: onDismiss, content: content)
        case .secondCamera:
            fullScreenCover(isPresented: isPresented, onDismiss: onDismiss) {
                content().preferredColorScheme(.dark)
                    .modifier(ImagePreviewTransition(sourceID: sourceID, namespace: namespace))
            }
        }
    }

    @ViewBuilder
    func imagePreviewPresentation<Item: Identifiable, ID: Hashable, Content: View>(
        item: Binding<Item?>, sourceID: KeyPath<Item, ID>, in namespace: Namespace.ID,
        onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        switch AppEnvironment.imagePreviewStyle {
        case .quickLook:
            sheet(item: item, onDismiss: onDismiss, content: content)
        case .secondCamera:
            fullScreenCover(item: item, onDismiss: onDismiss) { value in
                content(value).preferredColorScheme(.dark)
                    .modifier(ImagePreviewTransition(sourceID: value[keyPath: sourceID], namespace: namespace))
            }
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
