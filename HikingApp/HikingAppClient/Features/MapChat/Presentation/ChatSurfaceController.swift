import UIKit
import SwiftUI

/// Navigation requests are consumed once. Database acknowledgements and layout
/// passes never create a new request.
struct ChatScrollRequest {
    let token = UUID()
    let key: String
    var centered = false
    var offset: CGFloat = 0
}

struct ChatSurface: UIViewControllerRepresentable {
    let room: ChatRoom
    let messages: [ChatMessage]
    let pending: [String: String]
    let firstUnread: String?
    let highlighted: String?
    let header: String?
    let jump: Int
    let initial: ChatScrollRequest?
    let target: ChatScrollRequest?
    let previewing: Bool
    let runtime: ChatRuntime
    let viewport: ChatTimelineViewport
    let configuration: (ChatMessage?, ChatMessage?) -> any UIContentConfiguration
    let bottom: AnyView
    let bottomChanged: (Bool) -> Void
    let saveAnchor: (String?, CGFloat) -> Void

    func makeUIViewController(context: Context) -> ChatSurfaceController {
        ChatSurfaceController()
    }

    func updateUIViewController(_ controller: ChatSurfaceController, context: Context) {
        controller.update(self)
    }

    static func dismantleUIViewController(_ controller: ChatSurfaceController, coordinator: ()) {
        controller.stopPrefetch()
        controller.savePosition()
    }
}

/// The collection owns its content offset. A short transcript always starts
/// at zero, even during self-sizing, keyboard transitions and receipt updates.
private final class TranscriptCollection: UICollectionView, ChatPhotoScrollState {
    private var lastMotion: CFTimeInterval = 0
    var suppressPhotoTap: Bool { CACurrentMediaTime() - lastMotion < 0.09 }
    func recordMotion() { lastMotion = CACurrentMediaTime() }

    var followsTail = true
    var adjusting = false
    var geometryChanged: (() -> Void)?
    private var previousSize = CGSize.zero
    private var previousContent = CGSize.zero

    var endOffset: CGFloat { max(0, contentSize.height - bounds.height) }

    func alignEnd() {
        guard bounds.height > 0, !isDragging, !isDecelerating else { return }
        let y = endOffset
        guard abs(y - contentOffset.y) > 0.25 else { return }
        adjusting = true
        contentOffset = CGPoint(x: 0, y: y)
        adjusting = false
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.height > 0, bounds.width > 0 else { return }
        let resized = previousSize != bounds.size || previousContent != contentSize
        previousSize = bounds.size
        previousContent = contentSize
        if resized {
            if followsTail || endOffset == 0 { alignEnd() }
            geometryChanged?()
        }
    }
}

final class ChatSurfaceController: UIViewController, UICollectionViewDelegate {
    private typealias Source = UICollectionViewDiffableDataSource<Int, String>
    private let headerKey = "chat.earlier"
    private var source: Source!
    private let dock = UIHostingController(rootView: AnyView(EmptyView()))
    private let list: TranscriptCollection = {
        let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(48))
        let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)])
        let section = NSCollectionLayoutSection(group: group)
        section.contentInsets.bottom = 14
        return TranscriptCollection(frame: .zero, collectionViewLayout: UICollectionViewCompositionalLayout(section: section))
    }()
    private let back = UIButton(type: .system)
    private var model: ChatSurface?
    private var indices: [String: Int] = [:]
    private var tail = ChatTailPosition()
    private var unseen = ChatUnreadPosition()
    private var pendingTarget: ChatScrollRequest?
    private var appliedTarget: UUID?
    private var lastBottom: Bool?
    private var applying = false
    private var sample: ChatTailPosition.Sample?
    private var lastBackTitle: String?
    private let prefetch = ChatThumbnailPrefetch()
    private var lastWindow: ClosedRange<Int>?
    private var direction = -1
    private var sampledY: CGFloat?
    private var queued = false

    func stopPrefetch() {
        prefetch.cancel()
        lastWindow = nil
        sampledY = nil
    }

    private func requestPrefetch(force: Bool = false) {
        guard !applying, model?.previewing == false else { return }
        if force { lastWindow = nil }
        guard !queued, force || abs((sampledY ?? .infinity) - list.contentOffset.y) >= 26 else { return }
        queued = true
        // A single sample after layout, even if self-sizing adjusted several cells.
        Task { @MainActor [weak self] in
            guard let self else { return }
            queued = false
            guard let model, !model.previewing, list.window != nil else { return }
            // Prepared cells may extend well beyond the viewport during a fast fling.
            let visible = list.indexPathsForVisibleItems.compactMap { path -> Int? in
                guard let frame = list.layoutAttributesForItem(at: path)?.frame,
                      list.bounds.intersects(frame) else { return nil }
                return source.itemIdentifier(for: path).flatMap { indices[$0] }
            }
            guard let first = visible.min(), let last = visible.max() else { return }
            let window = first...last
            let y = list.contentOffset.y
            var next = direction
            if let sampledY, abs(y - sampledY) >= 12 { next = y > sampledY ? 1 : -1 }
            sampledY = y
            guard window != lastWindow || next != direction else { return }
            lastWindow = window
            direction = next
            prefetch.schedule(in: model.messages, visible: window, direction: direction, runtime: model.runtime)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        requestPrefetch(force: true)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        stopPrefetch()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        list.backgroundColor = .systemBackground
        view.clipsToBounds = true
        list.accessibilityIdentifier = "chat.timeline"
        list.contentInsetAdjustmentBehavior = .never
        list.automaticallyAdjustsScrollIndicatorInsets = false
        list.keyboardDismissMode = .interactive
        list.showsVerticalScrollIndicator = false
        list.alwaysBounceVertical = true
        list.allowsSelection = false
        list.clipsToBounds = true
        list.delegate = self
        list.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "message")
        list.geometryChanged = { [weak self] in self?.measure() }
        source = Source(collectionView: list) { [weak self] collection, path, key in
            guard let self, let model else { return nil }
            let cell = collection.dequeueReusableCell(withReuseIdentifier: "message", for: path)
            cell.backgroundConfiguration = .clear()
            cell.accessibilityIdentifier = key
            if let i = indices[key] {
                cell.contentConfiguration = model.configuration(model.messages[i], i > 0 ? model.messages[i - 1] : nil)
            } else {
                cell.contentConfiguration = model.configuration(nil, nil)
            }
            return cell
        }
        // The dock participates in UIKit layout, never in the scrolling content.
        // Only the window's keyboard guide moves it. Disable the child host's
        // separate keyboard and safe-area adjustments.
        dock.safeAreaRegions = []
        dock.sizingOptions = [.intrinsicContentSize]
        dock.view.backgroundColor = .secondarySystemBackground
        dock.view.setContentHuggingPriority(.required, for: .vertical)
        dock.view.setContentCompressionResistancePriority(.defaultHigh, for: .vertical)
        addChild(dock)
        for child in [list, dock.view!, back] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        dock.didMove(toParent: self)
        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.image = UIImage(systemName: "arrow.down")
        config.imagePadding = 5
        config.buttonSize = .small
        back.configuration = config
        back.accessibilityIdentifier = "chat.returnToBottom"
        back.isHidden = true
        back.addTarget(self, action: #selector(returnTapped), for: .touchUpInside)
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: view.topAnchor),
            list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            list.heightAnchor.constraint(greaterThanOrEqualToConstant: 0),
            list.bottomAnchor.constraint(equalTo: dock.view.topAnchor),
            dock.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dock.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dock.view.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            back.trailingAnchor.constraint(equalTo: list.trailingAnchor, constant: -16),
            back.bottomAnchor.constraint(equalTo: list.bottomAnchor, constant: -12)
        ])
    }

    func update(_ next: ChatSurface) {
        loadViewIfNeeded()
        let old = model
        let first = old == nil
        let sent = !first && old?.jump != next.jump
        model = next
        next.viewport.controller = self
        dock.rootView = next.bottom
        if first { pendingTarget = next.initial }
        if let target = next.target, target.token != appliedTarget {
            appliedTarget = target.token
            pendingTarget = target
        }
        if !next.previewing, old?.previewing == true, let anchor = next.viewport.previewAnchor {
            next.viewport.previewAnchor = nil
            if anchor.followsTail { follow() }
            else if anchor.needsRestore(current: frame(anchor.key)) {
                pendingTarget = ChatScrollRequest(key: anchor.key, offset: anchor.offset)
            }
        }
        if sent {
            pendingTarget = nil
            follow()
        }
        if pendingTarget != nil { detach() }

        let changed = first || old?.messages != next.messages || old?.pending != next.pending ||
            old?.header != next.header || old?.firstUnread != next.firstUnread ||
            old?.highlighted != next.highlighted || old?.room.capabilities != next.room.capabilities ||
            old?.room.peer != next.room.peer || old?.room.state != next.room.state
        if changed { apply(next, previous: old) }
        if next.previewing { stopPrefetch() }
        else if changed || old?.previewing == true { requestPrefetch(force: true) }
        if sent { list.alignEnd() }
        if pendingTarget != nil { view.setNeedsLayout() }
    }

    private func apply(_ next: ChatSurface, previous: ChatSurface?) {
        let keep = tail.following || pendingTarget != nil || list.isDragging || list.isDecelerating ? nil : firstVisible()
        let prior = indices
        indices.removeAll(keepingCapacity: true)
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        var keys: [String] = []
        var dirty: [String] = []
        if next.header != nil {
            keys.append(headerKey)
            if previous?.header != nil, previous?.header != next.header { dirty.append(headerKey) }
        }
        let roomChanged = previous?.room.capabilities != next.room.capabilities ||
            previous?.room.peer != next.room.peer || previous?.room.state != next.room.state
        let last = previous?.messages.last(where: { $0.liveSequence > 0 })?.liveSequence ?? 0
        for (i, msg) in next.messages.enumerated() {
            let key = msg.liveKey
            guard indices[key] == nil else { continue }
            indices[key] = i
            keys.append(key)
            if let j = prior[key], let previous {
                let old = previous.messages[j]
                let priorRow = j > 0 ? previous.messages[j - 1] : nil
                let preceding = i > 0 ? next.messages[i - 1] : nil
                if roomChanged || old != msg || priorRow != preceding ||
                    (previous.highlighted == old.id) != (next.highlighted == msg.id) ||
                    (previous.firstUnread == old.id) != (next.firstUnread == msg.id) ||
                    msg.clientMessageId.map({ previous.pending[$0] != next.pending[$0] }) == true {
                    dirty.append(key)
                }
            } else if previous != nil, !tail.following, !msg.mine, msg.liveSequence > last {
                unseen.append(msg.id)
            }
        }
        snapshot.appendItems(keys)
        snapshot.reconfigureItems(dirty)
        applying = true
        UIView.performWithoutAnimation {
            source.apply(snapshot, animatingDifferences: false)
            if list.bounds.height > 0 {
                list.layoutIfNeeded()
                if let keep, abs((frame(keep.key)?.minY ?? .infinity) - keep.offset) > 1 {
                    restore(keep)
                } else if tail.following { list.alignEnd() }
            }
        }
        var empty = UIContentUnavailableConfiguration.empty()
        empty.text = L10n.ui("暂无消息")
        empty.image = UIImage(systemName: "bubble.left.and.bubble.right")
        list.backgroundView = next.messages.isEmpty ? UIContentUnavailableView(configuration: empty) : nil
        applying = false
        measure()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard list.bounds.height > 0, let target = pendingTarget else { return }
        pendingTarget = nil
        list.layoutIfNeeded()
        restore(target)
        measure()
    }

    private func restore(_ target: ChatScrollRequest) {
        guard let path = source.indexPath(for: target.key) else {
            if list.endOffset == 0 { follow() }
            return
        }
        applying = true
        defer { applying = false }
        list.scrollToItem(at: path, at: target.centered ? .centeredVertically : .top, animated: false)
        list.layoutIfNeeded()
        guard !target.centered, let attr = list.layoutAttributesForItem(at: path) else { return }
        let y = min(list.endOffset, max(0, attr.frame.minY - target.offset))
        if abs(list.contentOffset.y - y) > 0.5 { list.contentOffset.y = y }
    }

    private func firstVisible() -> ChatScrollRequest? {
        for path in list.indexPathsForVisibleItems.sorted() {
            guard let key = source.itemIdentifier(for: path), indices[key] != nil,
                  let frame = frame(key), frame.maxY > 0 else { continue }
            return ChatScrollRequest(key: key, offset: frame.minY)
        }
        return nil
    }

    private func frame(_ key: String) -> CGRect? {
        guard let path = source.indexPath(for: key), let attr = list.layoutAttributesForItem(at: path) else { return nil }
        return attr.frame.offsetBy(dx: 0, dy: -list.bounds.minY)
    }

    func capture(_ key: String) -> ChatPreviewAnchor? {
        ChatPreviewAnchor(key: key, frame: frame(key), followsTail: tail.following)
    }

    func savePosition() {
        guard let model, !model.previewing else { return }
        if tail.following { model.saveAnchor(nil, 0) }
        else if let top = firstVisible(), let i = indices[top.key] {
            model.saveAnchor(model.messages[i].id, top.offset)
        }
    }

    private func follow() {
        tail.follow()
        list.followsTail = true
        unseen = ChatUnreadPosition()
        back.isHidden = true
    }

    private func detach() {
        tail.navigateToHistory()
        list.followsTail = false
    }

    @objc private func returnTapped() {
        if let id = unseen.first, let row = model?.messages.first(where: { $0.id == id }) {
            unseen = ChatUnreadPosition()
            restore(ChatScrollRequest(key: row.liveKey))
        } else {
            follow()
            list.alignEnd()
        }
        measure()
    }

    private func measure() {
        guard !applying, model != nil, list.bounds.height > 0, pendingTarget == nil else { return }
        let current = ChatTailPosition.Sample(content: list.contentSize.height, viewport: list.bounds.height,
                                              offset: list.contentOffset.y)
        if !list.adjusting, current.movedIntoHistory(from: sample) { detach() }
        sample = current
        tail.measure(current.distance)
        list.followsTail = tail.following
        if tail.atBottom { unseen = ChatUnreadPosition() }
        back.isHidden = !tail.showsReturn
        if !back.isHidden {
            let title = unseen.count > 0 ? L10n.ui("有 {1} 条新消息", "\(unseen.count)") : L10n.ui("回到底部")
            if lastBackTitle != title {
                back.configuration?.title = title
                lastBackTitle = title
            }
        }
        guard lastBottom != tail.atBottom else { return }
        lastBottom = tail.atBottom
        // Do not publish into SwiftUI during a UICollectionView layout pass.
        Task { @MainActor [weak self] in
            guard let self else { return }
            model?.bottomChanged(tail.atBottom)
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView.isDragging || scrollView.isDecelerating { list.recordMotion() }
        measure()
        requestPrefetch()
    }
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        pendingTarget = nil
        model?.viewport.previewAnchor = nil
        tail.gesture(true)
    }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { finishScroll() }
    }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { finishScroll() }
    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool { detach(); return true }
    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) { finishScroll() }
    private func finishScroll() {
        list.recordMotion()
        requestPrefetch(force: true)
        tail.gesture(false)
        measure()
        savePosition()
    }
}
