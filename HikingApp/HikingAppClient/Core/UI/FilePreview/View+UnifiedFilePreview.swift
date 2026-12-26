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

    /// A thumbnail in another hosting hierarchy (e.g. a reusable UIKit cell or the
    /// map behind a sheet) cannot be resolved by SwiftUI's matched namespace.
    @ViewBuilder
    func imagePreviewPresentation<Item: Identifiable, Content: View>(
        item: Binding<Item?>, sourceView: @escaping @MainActor (Item) -> UIView?,
        onDismiss: @escaping () -> Void, @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        switch AppEnvironment.imagePreviewStyle {
        case .quickLook:
            sheet(item: item, onDismiss: onDismiss, content: content)
        case .secondCamera:
            background {
                FullScreenZoomPresenter(item: item, sourceView: sourceView, onDismiss: onDismiss, style: .dark, content: content)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Resolve the source at transition time, even across sheet and map hosting hierarchies.
struct FullScreenZoomPresenter<Item: Identifiable, Content: View>: UIViewControllerRepresentable {
    @Binding var item: Item?
    let sourceView: @MainActor (Item) -> UIView?
    let onDismiss: () -> Void
    var style: UIUserInterfaceStyle = .unspecified
    var onPresent: () -> Void = {}
    let content: (Item) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    final class Presenter: UIViewController {
        var pending: (() -> Void)?
        weak var gallery: UIViewController?
        private var visible = false

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            visible = true
            schedule()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            visible = false
        }

        // A cell can be tapped during the navigation push. Keep the last request
        // until the presenter is on screen, then present outside SwiftUI layout.
        func schedule() {
            guard visible, pending != nil else { return }
            Task { @MainActor [weak self] in
                guard let self, visible, view.window != nil else { return }
                pending?()
            }
        }
    }

    // Full-screen presentation can suspend SwiftUI updates in the underlying map.
    // Observe the binding from the visible page, including when returning from a nested viewer.
    struct Page: View {
        @Binding var selection: Item?
        let content: Content
        let close: () -> Void

        var body: some View {
            content.onChange(of: selection?.id) {
                if selection == nil { close() }
            }
        }
    }

    final class Gallery: UIHostingController<Page> {
        var finished: (() -> Void)?
        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            guard isBeingDismissed || presentingViewController == nil else { return }
            finished?()
            finished = nil
        }
    }

    func makeUIViewController(context: Context) -> Presenter {
        let presenter = Presenter()
        presenter.view.backgroundColor = .clear
        return presenter
    }

    func updateUIViewController(_ presenter: Presenter, context: Context) {
        guard let item, presenter.gallery == nil else {
            presenter.pending = nil
            return
        }
        presenter.pending = { [weak presenter] in
            guard let presenter, presenter.gallery == nil, presenter.view.window != nil,
                  self.item?.id == item.id else { return }
            presenter.pending = nil
            let gallery = Gallery(rootView: Page(selection: $item, content: content(item)) { [weak presenter] in
                guard let page = presenter?.gallery, !page.isBeingDismissed else { return }
                if page.isBeingPresented, let transition = page.transitionCoordinator {
                    transition.animate(alongsideTransition: nil) { _ in page.dismiss(animated: true) }
                } else {
                    page.dismiss(animated: true)
                }
            })
            gallery.overrideUserInterfaceStyle = style
            gallery.modalPresentationStyle = .fullScreen
            if !reduceMotion, sourceView(item) != nil {
                gallery.preferredTransition = .zoom { [sourceView] _ in sourceView(item) }
            } else {
                gallery.modalTransitionStyle = .crossDissolve
            }
            gallery.finished = { [weak presenter] in
                presenter?.gallery = nil
                if self.item?.id == item.id { self.item = nil }
                else if self.item != nil { return }
                onDismiss()
            }
            onPresent()
            presenter.gallery = gallery
            presenter.present(gallery, animated: true)
        }
        presenter.schedule()
    }
}
