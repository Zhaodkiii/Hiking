import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated enum ChatMediaTransfer {
    /// Decode the first frame, orient and re-encode pixels only. No source EXIF/GPS is copied.
    @concurrent static func jpeg(_ data: Data, edge: Int = 2048) async throws -> Data {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1 else { throw ChatFailure.image }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: edge]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw ChatFailure.image }
        let buffer = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(buffer, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw ChatFailure.image }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.84] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw ChatFailure.image }
        guard buffer.length > 0 else { throw ChatFailure.image }
        return buffer as Data
    }

    static func request(_ grant: ChatUpload, count: Int) throws -> URLRequest {
        guard grant.method == "PUT", let url = URL(string: grant.url), count <= grant.maxBytes,
              try ChatWire.date(grant.expiresAt) > Date() else { throw ChatFailure.upload }
        do {
            return try HikingDirectUpload.request(url: url, headers: grant.headers, mime: "image/jpeg", size: count)
        } catch { throw ChatFailure.upload }
    }

    @concurrent static func put(_ grant: ChatUpload, media: ChatAllocateMediaBody, bytes: Data,
                                progress: @escaping @Sendable (Double) -> Void) async throws {
        let request = try request(grant, count: media.bytes)
        // ChatStore.transferBytes verified the persisted SHA-256. OSS verifies the signed Content-MD5.
        guard media.bytes == bytes.count else { throw ChatFailure.image }
        try Task.checkCancellation()
        do {
            _ = try await HikingDirectUpload.put(request, bytes: bytes, progress: progress)
        } catch is HikingOSSFileError { throw ChatFailure.upload }
    }
}

extension ChatMediaTransfer {
    @concurrent static func describe(_ photos: [Data], sources: [String], high: Bool) async throws -> [ChatAllocateMediaBody] {
        guard photos.count == sources.count else { throw ChatFailure.image }
        return try zip(photos, sources).map { bytes, origin in
            try Task.checkCancellation()
            guard ["album", "camera"].contains(origin), !bytes.isEmpty,
                  let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
                  CGImageSourceGetCount(source) == 1,
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  props[kCGImagePropertyGPSDictionary] == nil,
                  let width = props[kCGImagePropertyPixelWidth] as? Int,
                  let height = props[kCGImagePropertyPixelHeight] as? Int
            else { throw ChatFailure.image }
            return ChatAllocateMediaBody(clientMediaId: UUID().uuidString.lowercased(), mime: "image/jpeg",
                bytes: bytes.count, sha256: ChatDatabase.fingerprint(bytes), source: origin,
                width: width, height: height, quality: high ? "high" : "standard",
                contentMd5: HikingDirectUpload.contentMD5(bytes))
        }
    }
}
