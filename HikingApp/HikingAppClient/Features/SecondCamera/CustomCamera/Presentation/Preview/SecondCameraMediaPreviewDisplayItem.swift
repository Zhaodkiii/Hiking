import Foundation
import UIKit

/// 公共 Viewport 的无业务渲染模型。
struct SecondCameraMediaPreviewDisplayItem: Identifiable {
    let id: UUID
    let title: String?
    let revision: Int
    let thumbnail: UIImage?
    let content: Content

    enum Content {
        case idle
        case loading
        case image(UIImage)
        case video(URL)
        case failure(SecondCameraMediaPreviewLoadError)
    }

    var imageIdentity: String {
        "\(id.uuidString)-\(revision)"
    }
}

/// 公共图片预览加载失败原因。
enum SecondCameraMediaPreviewLoadError: Error, Equatable, Sendable {
    case fileMissing
    case unsupportedType
    case cannotCreateImageSource
    case cannotDecodeImage
    case cancelled

    nonisolated var localizedUserMessage: String {
        switch self {
        case .fileMissing:
            return SecondCameraEditorL10n.PublicPreview.fileMissing
        case .unsupportedType, .cannotCreateImageSource, .cannotDecodeImage, .cancelled:
            return SecondCameraEditorL10n.PublicPreview.imageLoadFailed
        }
    }

    nonisolated var logCode: String {
        switch self {
        case .fileMissing: return "file_missing"
        case .unsupportedType: return "unsupported_type"
        case .cannotCreateImageSource: return "cannot_create_image_source"
        case .cannotDecodeImage: return "cannot_decode_image"
        case .cancelled: return "cancelled"
        }
    }
}
