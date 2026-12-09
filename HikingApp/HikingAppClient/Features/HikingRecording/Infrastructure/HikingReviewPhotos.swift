import Foundation
import ImageIO
import UniformTypeIdentifiers

enum HikingReviewPhotos {
    @concurrent static func write(_ data: Data, into folder: URL) async throws {
        // Both files use a private per-photo directory. No database reference is published until both exist.
        let fm = FileManager.default
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 720,
                  kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw HikingReviewError.unreadablePhoto }
        try Task.checkCancellation()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            try data.write(to: folder.appendingPathComponent("original"), options: .atomic)
            let url = folder.appendingPathComponent("preview.jpg")
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
            else { throw HikingReviewError.unreadablePhoto }
            CGImageDestinationAddImage(dest, thumb, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw HikingReviewError.unreadablePhoto }
            try Task.checkCancellation()
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }
}
