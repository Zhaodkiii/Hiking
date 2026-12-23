import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated enum ChatMediaTransfer {
    /// Decode the first frame, orient and re-encode pixels only. No source EXIF/GPS is copied.
    @concurrent static func jpeg(_ data: Data, sizes: [Int] = [2560, 1600]) async throws -> Data {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1 else { throw ChatFailure.image }
        for size in sizes {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: size]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw ChatFailure.image }
            let buffer = NSMutableData()
            guard let writer = CGImageDestinationCreateWithData(buffer, UTType.jpeg.identifier as CFString, 1, nil)
            else { throw ChatFailure.image }
            CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.84] as CFDictionary)
            guard CGImageDestinationFinalize(writer) else { throw ChatFailure.image }
            if buffer.length <= 8_388_608 { return buffer as Data }
        }
        throw ChatFailure.image
    }

    static func request(_ grant: ChatUpload, count: Int) throws -> URLRequest {
        guard grant.method == "PUT", let url = URL(string: grant.url), url.scheme == "https",
              let host = url.host?.lowercased(), host.hasSuffix(".aliyuncs.com"),
              host.contains(".oss-") || host.contains(".oss."), url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, count > 0, count <= min(grant.maxBytes, 8_388_608),
              try ChatWire.date(grant.expiresAt) > Date() else { throw ChatFailure.upload }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 90)
        request.httpMethod = "PUT"
        request.httpShouldHandleCookies = false
        let allowed = ["content-md5", "content-type", "x-oss-object-acl", "x-oss-forbid-overwrite"]
        for (key, value) in grant.headers {
            guard allowed.contains(key.lowercased()), !value.contains("\r"), !value.contains("\n") else { throw ChatFailure.upload }
            request.setValue(value, forHTTPHeaderField: key)
        }
        guard request.value(forHTTPHeaderField: "Content-Type") == "image/jpeg",
              (request.value(forHTTPHeaderField: "x-oss-object-acl") ?? "private") == "private" else { throw ChatFailure.upload }
        return request
    }

    @concurrent static func put(_ grant: ChatUpload, media: ChatAllocateMediaBody, file: URL,
                                progress: @escaping @Sendable (Double) -> Void) async throws {
        let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
        try await put(grant, media: media, bytes: bytes, progress: progress)
    }

    @concurrent static func put(_ grant: ChatUpload, media: ChatAllocateMediaBody, bytes: Data,
                                progress: @escaping @Sendable (Double) -> Void) async throws {
        let request = try request(grant, count: media.bytes)
        guard media.bytes == bytes.count, media.sha256 == ChatDatabase.fingerprint(bytes) else { throw ChatFailure.image }
        try Task.checkCancellation()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let delegate = ChatUploadDelegate(progress: progress)
        let (_, response) = try await session.upload(for: request, from: bytes, delegate: delegate)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { throw ChatFailure.upload }
    }
}

private nonisolated final class ChatUploadDelegate: NSObject, URLSessionTaskDelegate {
    let progress: @Sendable (Double) -> Void
    init(progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        if totalBytesExpectedToSend > 0 { progress(Double(totalBytesSent) / Double(totalBytesExpectedToSend)) }
    }
}

extension ChatMediaTransfer {
    @concurrent static func describe(_ photos: [Data], sources: [String], high: Bool) async throws -> [ChatAllocateMediaBody] {
        guard photos.count == sources.count else { throw ChatFailure.image }
        return try zip(photos, sources).map { bytes, origin in
            try Task.checkCancellation()
            guard ["album", "camera"].contains(origin), (1...8_388_608).contains(bytes.count),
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
                width: width, height: height, quality: high ? "high" : "standard")
        }
    }
}
