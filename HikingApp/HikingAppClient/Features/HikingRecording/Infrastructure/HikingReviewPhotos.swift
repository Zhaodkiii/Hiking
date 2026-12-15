import Foundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

enum HikingReviewPhotos {
    @concurrent static func digest(_ data: Data) async -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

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
            let digest = await digest(data)
            try Data(digest.utf8).write(to: folder.appendingPathComponent("sha256"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            try data.write(to: folder.appendingPathComponent("original"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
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
