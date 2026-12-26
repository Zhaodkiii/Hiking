import SwiftUI

/// Keep a fixed coordinate system for the entire album. Only the three nearest
/// pages own views. A decoded image arriving mid-drag must never move the pager.
struct PhotoPager<Page: View>: UIViewControllerRepresentable {
    let count: Int
    @Binding var index: Int
    let page: (Int) -> Page

    func makeUIViewController(context: Context) -> PhotoPagerController<Page> {
        PhotoPagerController()
    }

    func updateUIViewController(_ controller: PhotoPagerController<Page>, context: Context) {
        controller.configure(count: count, index: index, page: page, select: { index = $0 })
    }
}

final class PhotoPagerController<Page: View>: UIViewController, UIScrollViewDelegate {
    private let scroll = UIScrollView()
    private var hosts: [Int: UIHostingController<Page>] = [:]
    private var makePage: ((Int) -> Page)?
    private var mountedCenter = -1
    private var count = 0
    private var current = 0
    private var select: ((Int) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.isPagingEnabled = true
        scroll.bounces = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.delegate = self
        scroll.accessibilityIdentifier = "photoPager"
        view.addSubview(scroll)
    }

    func configure(count: Int, index: Int, page: @escaping (Int) -> Page, select: @escaping (Int) -> Void) {
        loadViewIfNeeded()
        self.select = select
        let jump = current != index || self.count != count
        self.count = count
        current = index
        makePage = page
        mount(around: jump ? index : mountedCenter, refresh: true)
        layoutPages(jump: jump)
    }

    private func mount(around center: Int, refresh: Bool) {
        guard let page = makePage, count > 0 else { return }
        mountedCenter = center
        let range = max(0, center - 1)..<min(count, center + 2)
        for (key, host) in hosts where !range.contains(key) {
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            hosts[key] = nil
        }
        for key in range {
            if let host = hosts[key] {
                if refresh { host.rootView = page(key) }
            } else {
                let host = UIHostingController(rootView: page(key))
                host.safeAreaRegions = []
                addChild(host)
                host.view.backgroundColor = .clear
                host.view.clipsToBounds = true
                scroll.addSubview(host.view)
                host.didMove(toParent: self)
                hosts[key] = host
            }
            hosts[key]?.view.accessibilityElementsHidden = key != current
        }
    }

    // A new flick can interrupt deceleration before the selection is committed.
    // Prepare the next neighbor without changing the binding or content offset.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scroll.isDragging || scroll.isDecelerating, scroll.bounds.width > 0, count > 0 else { return }
        let position = scroll.contentOffset.x / scroll.bounds.width
        guard abs(position - CGFloat(mountedCenter)) > 0.75 else { return }
        let center = min(count - 1, max(0, Int(position.rounded())))
        guard center != mountedCenter else { return }
        mount(around: center, refresh: false)
        layoutPages(jump: false)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutPages(jump: false)
    }

    private func layoutPages(jump: Bool) {
        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let resized = scroll.bounds.width != size.width
        if scroll.frame != view.bounds { scroll.frame = view.bounds }
        let content = CGSize(width: size.width * CGFloat(count), height: size.height)
        if scroll.contentSize != content { scroll.contentSize = content }
        for (key, host) in hosts {
            let frame = CGRect(x: CGFloat(key) * size.width, y: 0, width: size.width, height: size.height)
            if host.view.frame != frame { host.view.frame = frame }
        }
        if jump || resized {
            scroll.setContentOffset(CGPoint(x: CGFloat(current) * size.width, y: 0), animated: false)
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { settle() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle() }

    private func settle() {
        guard scroll.bounds.width > 0, count > 0 else { return }
        let target = min(count - 1, max(0, Int((scroll.contentOffset.x / scroll.bounds.width).rounded())))
        guard current != target else { return }
        current = target
        select?(target)
    }
}
