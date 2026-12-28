import SwiftUI
import UIKit

extension EnvironmentValues {
    @Entry var attachmentSearch = ""
}

enum ChatAttachmentError {
    static func message(_ error: Error) -> String {
        switch error {
        case let e as URLError where [.notConnectedToInternet, .networkConnectionLost].contains(e.code): L10n.ui("网络不可用或当前仅使用本地数据，请检查后重试")
        case let e as URLError where e.code == .timedOut: L10n.ui("连接超时，请重试")
        case DestinationAPIError.signIn, DestinationAPIError.http(401, _): L10n.ui("登录已失效，请重新登录")
        case DestinationAPIError.http(403, _): L10n.ui("当前没有访问权限")
        case DestinationAPIError.http(404, _), DestinationAPIError.http(410, _): L10n.ui("内容已失效或不再公开")
        case DestinationAPIError.http(429, _): L10n.ui("操作频繁，请稍后重试")
        case is DestinationAPIError, is URLError: L10n.ui("暂时无法连接服务，请稍后重试")
        case is ChatFailure, is ChatAlbumFailure: error.localizedDescription
        default: L10n.ui("暂时无法完成操作，请重试")
        }
    }
}

/// UIKit owns both transitions. The presenting chat and the dimming view never translate.
struct ChatAttachmentPresenter: UIViewControllerRepresentable {
    let visible: Bool
    let config: ChatAlbumPicker
    let didClose: () -> Void
    let open: () -> Void

    func makeUIViewController(context: Context) -> AttachmentAnchor { AttachmentAnchor() }
    func updateUIViewController(_ anchor: AttachmentAnchor, context: Context) {
        anchor.request = visible ? config : nil
        anchor.didClose = didClose
        anchor.open = open
        anchor.sync()
    }
    static func dismantleUIViewController(_ anchor: AttachmentAnchor, coordinator: ()) {
        anchor.detach()
    }
}

final class AttachmentAnchor: UIViewController {
    var request: ChatAlbumPicker?
    var didClose: (() -> Void)?
    var open: (() -> Void)?
    override func accessibilityActivate() -> Bool {
        guard request == nil, !closing, let open else { return false }
        open()
        return true
    }
    private var sheet: ChatAlbumController?
    private var closing = false
    private var scheduled = false
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        sync()
    }

    func sync() {
        guard !scheduled else { return }
        scheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.apply()
        }
    }

    private func apply() {
        guard !closing else { return }
        if let sheet {
            if let request, sheet.config.roomID == request.roomID {
                sheet.updateConfiguration(request)
                return
            }
            closing = true
            sheet.animateExit { [weak self, weak sheet] in
                guard let self, let sheet, sheet === self.sheet else { return }
                sheet.stop()
                sheet.presentingViewController?.dismiss(animated: false)
                self.sheet = nil
                self.closing = false
                if self.request == nil { self.didClose?() }
                else { self.sync() }
            }
        } else if let request, viewIfLoaded?.window != nil {
            let sheet = ChatAlbumController(config: request)
            self.sheet = sheet
            present(sheet, animated: false) { [weak sheet] in sheet?.animateEntry() }
        }
    }

    func detach() {
        request = nil
        didClose = nil
        open = nil
        sheet?.stop()
        sheet?.presentingViewController?.dismiss(animated: false)
        sheet = nil
    }
}

@Observable final class AttachmentQuery {
    var text = ""
}

private struct EmbeddedAttachment: View {
    let content: AnyView
    let query: AttachmentQuery
    var body: some View {
        NavigationStack { content }
            .environment(\.attachmentSearch, query.text)
    }
}

final class AttachmentTabs {
    var current = "相册"
    var active: UIViewController?
    var retained: [String: UIViewController] = [:]
    var queries: [String: AttachmentQuery] = [:]
    var searching = false
    let indicator = UIView()
    let search = UISearchTextField()
    let searchButton = UIButton(type: .system)
    let label = UILabel()
    let feedback = UISelectionFeedbackGenerator()
    var onAlbum: Bool { current == "相册" }
    var isMap: Bool { current == "位置" || current == "大致位置" }
    var canSearch: Bool { ["路线","行程","提到地点","地点","收藏"].contains(current) }
}

extension ChatAlbumController {
    func animateEntry() {
        ChatPhotoTiming.mark("panel_visible", config.timingID)
        view.layoutIfNeeded()
        backdrop.alpha = 0
        let reduced = UIAccessibility.isReduceMotionEnabled
        panel.alpha = reduced ? 0 : 1
        if !reduced { slidePanel(from: view.bounds.height - panel.frame.minY, to: 0, duration: 0.32) }
        UIView.animate(withDuration: reduced ? 0.15 : 0.26) {
            self.backdrop.alpha = 1
            self.panel.alpha = 1
        }
    }

    // Additive translation keeps Auto Layout, detents and rotation in the panel's coordinate space.
    private func slidePanel(from: CGFloat, to: CGFloat, duration: Double) {
        let animation = CABasicAnimation(keyPath: "transform.translation.y")
        animation.fromValue = from
        animation.toValue = to
        animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.8, 0.25, 1)
        animation.duration = duration
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = to == 0
        panel.layer.add(animation, forKey: "attachmentSlide")
    }

    func animateExit(completion: @escaping () -> Void) {
        view.endEditing(true)
        view.isUserInteractionEnabled = false
        camera.setActive(false)
        let reduced = UIAccessibility.isReduceMotionEnabled
        let duration = reduced ? 0.13 : 0.24
        if !reduced {
            let start = panel.layer.presentation()?.transform.m42 ?? 0
            slidePanel(from: start, to: view.bounds.height - panel.frame.minY + 8, duration: duration)
        }
        UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) {
            self.backgroundMaterial.effect = nil
            self.backdrop.alpha = 0
            if reduced { self.panel.alpha = 0 }
        } completion: { [id = config.timingID] _ in
            ChatPhotoTiming.mark("panel_closed", id)
            completion()
        }
    }

    func installTabs() {
        tabs.indicator.backgroundColor = .secondarySystemFill
        tabs.indicator.isUserInteractionEnabled = false
        categories.addSubview(tabs.indicator)
        tabs.label.font = .preferredFont(forTextStyle: .headline)
        tabs.label.adjustsFontForContentSizeCategory = true
        tabs.label.textAlignment = .center
        tabs.label.accessibilityTraits = .header
        tabs.search.accessibilityIdentifier = "chat.attach.searchField"
        tabs.search.returnKeyType = .search
        tabs.search.addAction(UIAction { [weak self] _ in
            guard let self, tabs.search.markedTextRange == nil else { return }
            tabs.queries[tabs.current]?.text = tabs.search.text ?? ""
        }, for: .editingChanged)
        tabs.search.addAction(UIAction { [weak self] _ in self?.tabs.search.resignFirstResponder() }, for: .editingDidEndOnExit)
        tabs.searchButton.accessibilityIdentifier = "chat.attach.search"
        tabs.searchButton.configuration = .glass()
        tabs.searchButton.tintColor = .label
        tabs.searchButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if tabs.searching {
                endSearch()
            } else {
                tabs.searching = true
                snap(true)
                refreshHeader()
                tabs.search.becomeFirstResponder()
            }
        }, for: .touchUpInside)
        [tabs.label, tabs.search, tabs.searchButton].forEach(header.addSubview)
        refreshHeader()
    }

    func endSearch() {
        tabs.search.resignFirstResponder()
        tabs.searching = false
        tabs.search.text = ""
        tabs.queries[tabs.current]?.text = ""
        refreshHeader()
    }

    func refreshHeader() {
        titleButton.isHidden = !tabs.onAlbum
        tabs.label.text = tabs.current
        tabs.label.isHidden = tabs.onAlbum || tabs.searching
        tabs.search.isHidden = !tabs.searching
        tabs.search.placeholder = L10n.joining([L10n.ui("搜索"), L10n.ui(tabs.current == "提到地点" ? "地点" : tabs.current)])
        tabs.searchButton.isHidden = !tabs.canSearch
        tabs.searchButton.configuration?.image = UIImage(systemName: tabs.searching ? "xmark" : "magnifyingglass")
        tabs.searchButton.accessibilityLabel = tabs.searching ? L10n.ui("取消搜索") : L10n.ui("搜索")
        grip.accessibilityLabel = L10n.ui("调整附件面板高度")
    }

    func chooseCategory(_ name: String) {
        guard !stopped, !appending, export == nil, presentedViewController == nil,
              name != tabs.current, name == "相册" || config.categories.contains(name) else { return }
        guard name == "相册" || config.page != nil else { return }
        let old = tabs.active
        let start = tabs.current
        let oldIndex = config.categories.firstIndex(of: start) ?? -1
        let newIndex = config.categories.firstIndex(of: name) ?? -1
        view.endEditing(true)
        tabs.searching = false
        old?.willMove(toParent: nil)
        old?.view.removeFromSuperview()
        old?.removeFromParent()
        tabs.active = nil
        tabs.current = name
        month.alpha = 0
        grid.isHidden = !tabs.onAlbum
        if !tabs.onAlbum {
            camera.setActive(false)
            let query = tabs.queries[name] ?? AttachmentQuery()
            tabs.queries[name] = query
            tabs.search.text = query.text
            tabs.searching = !query.text.isEmpty
            let host: UIViewController
            if let retained = tabs.retained[name] { host = retained }
            else if let page = config.page?(name) {
                let child = UIHostingController(rootView: EmbeddedAttachment(content: page, query: query))
                child.safeAreaRegions = []
                host = child
                if tabs.canSearch && name != "收藏" { tabs.retained[name] = host }
            } else { return }
            addChild(host)
            panel.insertSubview(host.view, belowSubview: header)
            tabs.active = host
            host.didMove(toParent: self)
        } else { updateCamera() }
        refreshHeader()
        refreshSelection()
        let buttons = categories.subviews.compactMap { $0 as? UIButton }
        for button in buttons {
            let active = button.accessibilityLabel == name
            button.isSelected = active
            button.accessibilityTraits = active ? [.button, .selected] : .button
            if active {
                categories.scrollRectToVisible(button.frame.insetBy(dx: -8, dy: 0), animated: !UIAccessibility.isReduceMotionEnabled)
                UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.23,
                               delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                    self.tabs.indicator.frame = button.frame
                }
            }
        }
        view.layoutIfNeeded()
        let incoming = tabs.active?.view ?? grid
        if !UIAccessibility.isReduceMotionEnabled && !conserveResources {
            incoming.alpha = 0.45
            incoming.transform = CGAffineTransform(translationX: newIndex > oldIndex ? 24 : -24, y: 0)
            UIView.animate(withDuration: 0.22, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {
                incoming.alpha = 1
                incoming.transform = .identity
            }
        }
        tabs.feedback.selectionChanged()
        UIAccessibility.post(notification: .layoutChanged, argument: tabs.onAlbum ? titleButton : tabs.label)
    }

    func layoutTabs() {
        tabs.label.frame = titleButton.frame
        tabs.search.frame = titleButton.frame.insetBy(dx: 2, dy: 6)
        tabs.searchButton.frame = CGRect(x: panel.bounds.width - 59, y: close.frame.minY, width: 44, height: 44)
        tabs.indicator.layer.cornerRadius = (bar.bounds.height - 8) / 2
        if let selected = categories.subviews.compactMap({ $0 as? UIButton }).first(where: { $0.accessibilityTraits.contains(.selected) }) {
            tabs.indicator.frame = selected.frame
        }
        guard let host = tabs.active else { return }
        let top = header.frame.maxY
        let ceiling = view.keyboardLayoutGuide.layoutFrame.minY - panel.frame.minY
        let bottom = ceiling > top ? min(ceiling, bar.frame.minY - 4) : bar.frame.minY - 4
        host.view.frame = CGRect(x: 0, y: top, width: panel.bounds.width, height: max(1, bottom - top))
    }
}
