import UIKit
@preconcurrency import Photos

/// One real camera item and lazy photo cells. Layout work is proportional to
/// the visible rows even with tens of thousands of assets in Recents.
final class ChatAlbumGrid: UICollectionViewLayout {
    private var width: CGFloat { collectionView?.bounds.width ?? 0 }
    private var count: Int { collectionView?.numberOfItems(inSection: 0) ?? 0 }

    static func frame(item: Int, width: CGFloat, scale: CGFloat) -> CGRect {
        let edge = floor(max(0, width - 2) / 3 * scale) / scale
        let step = edge + 1
        if item == 0 { return CGRect(x: 0, y: 0, width: edge, height: edge * 2 + 1) }
        let slot = item < 3 ? item : item + 1
        let col = slot % 3
        let row = slot / 3
        return CGRect(x: CGFloat(col) * step, y: CGFloat(row) * step, width: col == 2 ? width - 2 * step : edge, height: edge)
    }

    private func frame(_ item: Int) -> CGRect {
        Self.frame(item: item, width: width, scale: max(1, collectionView?.traitCollection.displayScale ?? 1))
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: width, height: max(frame(0).maxY, frame(max(0, count - 1)).maxY))
    }

    override func shouldInvalidateLayout(forBoundsChange bounds: CGRect) -> Bool {
        bounds.width != width
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        let attrs = UICollectionViewLayoutAttributes(forCellWith: indexPath)
        attrs.frame = frame(indexPath.item)
        return attrs
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard count > 0, width > 2 else { return [] }
        let step = frame(0).width + 1
        let first = rect.minY < step * 2 ? 0 : max(0, floor(rect.minY / step) * 3 - 1)
        let last = max(0, min(CGFloat(count), ceil(rect.maxY / step) * 3 + 1))
        guard first < last else { return [] }
        return (Int(first)..<Int(last)).compactMap { item in
            guard frame(item).intersects(rect) else { return nil }
            return layoutAttributesForItem(at: IndexPath(item: item, section: 0))
        }
    }
}

final class ChatAlbumThumbnail: UIImageView {
    var request: PHImageRequestID?
    weak var manager: PHImageManager?
    private var token = UUID()

    func reset() {
        token = UUID()
        image = nil
        if let request { manager?.cancelImageRequest(request) }
        request = nil
    }

    func show(_ item: ChatAlbumItem, via manager: PHImageManager, size: CGSize) {
        reset()
        contentMode = .scaleAspectFill
        clipsToBounds = true
        backgroundColor = .secondarySystemFill
        if item.unavailable { image = UIImage(systemName: "exclamationmark.triangle"); contentMode = .center; return }
        if let rendered = item.rendered { image = rendered; return }
        guard let asset = item.asset else { return }
        self.manager = manager
        let expected = token
        request = manager.requestImage(for: asset, targetSize: size, contentMode: .aspectFill, options: nil) { [weak self] result, info in
            let final = info?[PHImageResultIsDegradedKey] as? Bool != true
            Task { @MainActor [weak self] in
                guard let self, token == expected else { return }
                if let result { image = result }
                else if image == nil { image = UIImage(systemName: "icloud"); contentMode = .center }
                if final { request = nil; token = UUID() }
            }
        }
    }
}

final class ChatAlbumPhotoCell: UICollectionViewCell {
    let thumbnail = ChatAlbumThumbnail()
    let check = UIButton(type: .custom)
    let number = UILabel()
    let annotation = UILabel()
    var id = ""
    var onCheck: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        thumbnail.isAccessibilityElement = true
        thumbnail.accessibilityTraits = .button
        contentView.addSubview(thumbnail)
        contentView.addSubview(check)
        check.addSubview(number)
        number.font = .systemFont(ofSize: 14, weight: .semibold)
        number.textAlignment = .center
        number.textColor = .white
        number.layer.cornerRadius = 12.5
        number.layer.borderColor = UIColor.white.cgColor
        number.layer.borderWidth = 1.7
        number.clipsToBounds = true
        check.addAction(UIAction { [weak self] _ in self?.onCheck?() }, for: .touchUpInside)
        contentView.addSubview(annotation)
        annotation.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        annotation.textColor = .white
        annotation.layer.shadowOpacity = 0.8
        annotation.layer.shadowRadius = 2
        annotation.layer.shadowOffset = .zero
        annotation.textAlignment = .right
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        thumbnail.frame = bounds
        check.frame = CGRect(x: bounds.width - 44, y: 0, width: 44, height: 44)
        number.frame = CGRect(x: 14, y: 5, width: 25, height: 25)
        annotation.frame = CGRect(x: 6, y: bounds.height - 25, width: bounds.width - 12, height: 22)
    }

    func sync(_ asset: PHAsset, session: ChatAlbumSession) {
        let order = session.index(id)
        let video = asset.mediaType == .video
        let unavailable = order.flatMap { session.selected[$0].unavailable } == true
        let edited = order.flatMap { session.selected[$0].edited } == true
        let blocked = session.excluded.contains(id)
        check.isHidden = video || blocked
        number.text = order.map { String($0 + 1) }
        number.backgroundColor = order == nil ? .black.withAlphaComponent(0.13) : .systemBlue
        number.layer.borderWidth = order == nil ? 1.7 : 1
        thumbnail.alpha = video || blocked || (order == nil && session.selected.count >= session.limit) ? 0.5 : 1
        if video {
            let seconds = max(0, Int(asset.duration.rounded()))
            annotation.text = String(format: "%d:%02d", seconds / 60, seconds % 60)
        } else {
            annotation.text = unavailable ? L10n.ui("不可用") : blocked ? L10n.ui("已添加") : edited ? L10n.ui("已编辑") : nil
        }
        let date = asset.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? L10n.ui("照片")
        thumbnail.accessibilityLabel = [date, annotation.text, video ? L10n.ui("暂不支持发送视频") : L10n.ui("预览")].compactMap { $0 }.joined(separator: "，")
        check.accessibilityLabel = order.map { L10n.ui("取消选择第 {1} 张，共 {2} 张", "\($0 + 1)", "\(session.selected.count)") } ?? L10n.ui("选择照片")
        check.accessibilityIdentifier = "chat.album.select"
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        thumbnail.reset()
        onCheck = nil
        id = ""
    }
}

final class ChatAlbumFolderController: UITableViewController {
    var folders: [ChatAlbumSource.Folder] = []
    let source: ChatAlbumSource
    var choose: ((ChatAlbumSource.Folder?) -> Void)?
    private var loading: Task<Void, Never>?

    init(source: ChatAlbumSource) {
        self.source = source
        super.init(style: .plain)
        modalPresentationStyle = .popover
        preferredContentSize = CGSize(width: 300, height: 340)
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.rowHeight = 58
        loading = Task { [weak self] in
            let list = await ChatAlbumSource.folders()
            guard let self, !Task.isCancelled else { return }
            folders = list
            preferredContentSize.height = CGFloat(min(7, list.count + (source.access == .limited ? 1 : 0))) * 58
            tableView.reloadData()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        loading?.cancel()
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        folders.count + (source.access == .limited ? 1 : 0)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "folder") ?? UITableViewCell(style: .default, reuseIdentifier: "folder")
        for view in cell.contentView.subviews where view is ChatAlbumThumbnail { view.removeFromSuperview() }
        var config = cell.defaultContentConfiguration()
        if indexPath.row == folders.count {
            config.text = L10n.ui("管理可访问照片")
            config.textProperties.color = .systemBlue
            cell.accessoryType = .none
        } else {
            let folder = folders[indexPath.row]
            config.text = folder.title
            config.textProperties.numberOfLines = 1
            config.secondaryText = String(folder.count)
            config.directionalLayoutMargins.leading = 72
            cell.accessoryType = folder.id == source.key ? .checkmark : .none
        }
        cell.contentConfiguration = config
        if indexPath.row < folders.count, let asset = folders[indexPath.row].cover {
            let cover = ChatAlbumThumbnail(frame: CGRect(x: 14, y: 7, width: 44, height: 44))
            cover.layer.cornerRadius = 7
            cover.show(ChatAlbumItem(asset: asset), via: source.manager, size: CGSize(width: 132, height: 132))
            cell.contentView.addSubview(cover)
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let choice = indexPath.row < folders.count ? folders[indexPath.row] : nil
        dismiss(animated: true) { [choose] in choose?(choice) }
    }
}
