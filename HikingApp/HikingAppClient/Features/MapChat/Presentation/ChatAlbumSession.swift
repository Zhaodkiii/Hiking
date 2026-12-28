import UIKit
import ImageIO
@preconcurrency import Photos

enum ChatAlbumFailure: LocalizedError {
    case unavailable, animated, cloud, permission, full
    nonisolated var errorDescription: String? {
        switch self {
        case .unavailable: L10n.ui("照片不可用，请重新选择")
        case .animated: L10n.ui("动图仅发送当前静态画面，是否继续？")
        case .cloud: L10n.ui("照片下载中断，请检查网络后重试")
        case .permission: L10n.ui("照片已被删除或访问权限已改变，请移除后再试")
        case .full: L10n.ui("已达到本次选择上限")
        }
    }
}

/// The asset identifier never leaves the presentation session. A camera capture
/// has no asset and receives an independent identity even when its pixels match.
struct ChatAlbumItem: Identifiable {
    let id: String
    let asset: PHAsset?
    var rendered: UIImage?
    // Selection-only preview. Never encoded, uploaded, or used in place of an edit.
    var senderThumbnail: UIImage?
    var edited = false
    var unavailable = false
    var acceptsStill = false

    init(asset: PHAsset) {
        self.asset = asset
        id = asset.localIdentifier
    }

    init(restoring row: ChatAlbumSnapshot.Item, asset: PHAsset?, rendered: UIImage?) {
        id = row.id
        self.asset = asset
        self.rendered = rendered
        edited = row.edited
        acceptsStill = row.acceptsStill
        unavailable = (row.fromLibrary && asset == nil) || ((row.edited || !row.fromLibrary) && rendered == nil)
    }

    init(capture: UIImage) {
        asset = nil
        id = UUID().uuidString
        rendered = capture
    }
}

final class ChatAlbumSession {
    let limit: Int
    var selected: [ChatAlbumItem] = []
    var excluded = Set<String>()
    var caption: String
    var original = false
    var grouped = true

    init(limit: Int, caption: String) {
        self.limit = min(9, max(0, limit))
        self.caption = caption
    }

    func index(_ id: String) -> Int? { selected.firstIndex { $0.id == id } }

    func append(_ items: [ChatAlbumItem]) throws {
        guard items.count + selected.count <= limit else { throw ChatAlbumFailure.full }
        let ids = Set(items.map(\.id))
        guard ids.count == items.count, ids.isDisjoint(with: excluded),
              ids.isDisjoint(with: selected.map(\.id)) else { throw ChatAlbumFailure.unavailable }
        selected.append(contentsOf: items)
    }

    func move(from: Int, to: Int) {
        guard from != to, selected.indices.contains(from), selected.indices.contains(to) else { return }
        selected.insert(selected.remove(at: from), at: to)
    }

    func invalidateMissing(_ valid: Set<String>) {
        for i in selected.indices where selected[i].asset != nil && !valid.contains(selected[i].id) {
            selected[i].unavailable = true
            selected[i].rendered = nil
        }
    }
}

enum ChatAlbumMedia {
    // Use the current version, including any adjustments made in Photos.
    static func image(_ item: ChatAlbumItem, edge: Int?, progress: @escaping @MainActor @Sendable (Double) -> Void) async throws -> UIImage {
        guard !item.unavailable else { throw ChatAlbumFailure.permission }
        if let image = item.rendered { return image }
        guard let asset = item.asset else { throw ChatAlbumFailure.unavailable }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        options.progressHandler = { value, _, _, _ in Task { @MainActor in progress(value) } }
        let results = AsyncThrowingStream<Data, Error> { continuation in
            let request = PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, info in
                if let data { continuation.yield(data); continuation.finish() }
                else if info?[PHImageCancelledKey] as? Bool == true { continuation.finish(throwing: CancellationError()) }
                else { continuation.finish(throwing: ChatAlbumFailure.cloud) }
            }
            continuation.onTermination = { reason in
                if case .cancelled = reason { PHImageManager.default().cancelImageRequest(request) }
            }
        }
        for try await data in results {
            try Task.checkCancellation()
            return try await decode(data, edge: edge, acceptStill: item.acceptsStill || item.edited)
        }
        throw CancellationError()
    }

    @concurrent static func decode(_ data: Data, edge: Int?, acceptStill: Bool) async throws -> UIImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { throw ChatAlbumFailure.unavailable }
        if !acceptStill && CGImageSourceGetCount(source) > 1 &&
            (properties[kCGImagePropertyGIFDictionary] != nil || properties[kCGImagePropertyPNGDictionary] != nil) {
            throw ChatAlbumFailure.animated
        }
        // Bound the decoded pixel surface without rejecting a large source file.
        let pixels = Double(width) * Double(height)
        guard pixels > 0 else { throw ChatAlbumFailure.unavailable }
        let edgeBudget = Int(Double(max(width, height)) * min(1, sqrt(48_000_000 / pixels)))
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(edge ?? 16384, max(1, edgeBudget))
        ] as CFDictionary
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { throw ChatAlbumFailure.unavailable }
        return UIImage(cgImage: cg)
    }

    // Re-render pixels with no EXIF, location, embedded preview or source metadata.
    // Never fall back to the original data if an edited image fails to encode.
    @concurrent static func encode(_ image: UIImage, original: Bool) async throws -> Data {
        try Task.checkCancellation()
        let size = image.size.applying(.init(scaleX: image.scale, y: image.scale))
        guard size.width > 0, size.height > 0 else { throw ChatAlbumFailure.unavailable }
        let maxEdge: CGFloat = original ? 16384 : 2048
        let ratio = min(1, maxEdge / max(size.width, size.height), sqrt(48_000_000 / (size.width * size.height)))
        let target = CGSize(width: max(1, (size.width * ratio).rounded()), height: max(1, (size.height * ratio).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 1
        format.preferredRange = .standard
        let rect = CGRect(origin: .zero, size: target)
        let data = UIGraphicsImageRenderer(size: target, format: format).jpegData(withCompressionQuality: original ? 0.95 : 0.84) { ctx in
            UIColor.white.setFill()
            ctx.fill(rect)
            image.draw(in: rect)
        }
        guard !data.isEmpty else { throw ChatAlbumFailure.unavailable }
        return data
    }
}

final class ChatAlbumSource: NSObject, PHPhotoLibraryChangeObserver {
    struct Folder: Identifiable {
        let id: String
        let title: String
        let collection: PHAssetCollection?
        let count: Int
        let cover: PHAsset?
    }

    let manager = PHCachingImageManager()
    var assets: PHFetchResult<PHAsset>?
    var collection: PHAssetCollection?
    var offsets: [String: CGFloat] = [:]
    var changed: (() -> Void)?
    private var cached: [PHAsset] = []
    private var size = CGSize.zero
    var key: String { collection?.localIdentifier ?? "" }
    var access: PHAuthorizationStatus { PHPhotoLibrary.authorizationStatus(for: .readWrite) }
    var allowed: Bool { access == .authorized || access == .limited }

    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor [weak self] in self?.changed?() }
    }

    @concurrent static func fetch(_ collection: PHAssetCollection?) async -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        if let collection { return PHAsset.fetchAssets(in: collection, options: options) }
        return PHAsset.fetchAssets(with: options)
    }

    @concurrent static func folders() async -> [Folder] {
        let all = await fetch(nil)
        var list = [Folder(id: "", title: L10n.ui("最近"), collection: nil, count: all.count, cover: all.firstObject)]
        for type in [PHAssetCollectionType.album, .smartAlbum] {
            let groups = PHAssetCollection.fetchAssetCollections(with: type, subtype: .any, options: nil)
            for i in 0..<groups.count {
                if Task.isCancelled { return [] }
                let group = groups[i]
                if [.smartAlbumUserLibrary, .smartAlbumAllHidden].contains(group.assetCollectionSubtype) { continue }
                let result = await fetch(group)
                guard result.count > 0 else { continue }
                list.append(Folder(id: group.localIdentifier, title: group.localizedTitle ?? L10n.ui("相簿"), collection: group, count: result.count, cover: result.firstObject))
            }
        }
        return list
    }

    func warm(_ range: Range<Int>, pixelSize: CGSize) {
        guard let assets, !range.isEmpty, range.upperBound <= assets.count else { return }
        if size == pixelSize, let mid = cached.dropFirst(cached.count / 2).first,
           mid == assets.object(at: range.lowerBound + range.count / 2), cached.count == range.count { return }
        let next = assets.objects(at: IndexSet(integersIn: range))
        let oldSet = Set(cached), newSet = Set(next)
        manager.stopCachingImages(for: size == pixelSize ? Array(oldSet.subtracting(newSet)) : cached, targetSize: size, contentMode: .aspectFill, options: nil)
        manager.startCachingImages(for: size == pixelSize ? Array(newSet.subtracting(oldSet)) : next, targetSize: pixelSize, contentMode: .aspectFill, options: nil)
        size = pixelSize
        cached = next
    }

    func purge() {
        manager.stopCachingImagesForAllAssets()
        cached.removeAll()
    }
}
