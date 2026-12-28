import Foundation

enum SecondCameraPhotoLibraryError: LocalizedError {
    case emptySelection
    case unsupportedType
    case imageLoadFailed
    case videoLoadFailed
    case videoCopyFailed
    case mediaBuildFailed

    var errorDescription: String? {
        switch self {
        case .emptySelection:
            return L10n.ui("未选择媒体")
        case .unsupportedType:
            return L10n.ui("暂不支持该媒体类型")
        case .imageLoadFailed:
            return L10n.ui("图片读取失败")
        case .videoLoadFailed:
            return L10n.ui("视频读取失败")
        case .videoCopyFailed:
            return L10n.ui("视频复制失败")
        case .mediaBuildFailed:
            return L10n.ui("媒体生成失败")
        }
    }
}
