import Foundation
import ImageIO
import UniformTypeIdentifiers
import UIKit
import CryptoKit

/// No cookies, credentials, implicit disk cache or redirects. Stop while streaming, including chunked responses.
nonisolated final class HikingImageTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Response: Sendable {
        let bytes: Data
        let http: HTTPURLResponse
    }

    private let limit: Int
    // URLSession calls all delegate methods on a serial queue. Cancellation only touches the task.
    private var response: HTTPURLResponse?
    private var buffer = Data()
    private let output = AsyncThrowingStream<Response, Error>.makeStream()

    private init(limit: Int) { self.limit = limit }

    static func get(_ request: URLRequest, limit: Int) async throws -> Response {
        guard let url = request.url, url.scheme?.lowercased() == "https", url.host != nil,
              url.user == nil, url.password == nil, limit > 0 else { throw URLError(.unsupportedURL) }
        let delegate = HikingImageTransfer(limit: limit)
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForResource = 45
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: request)
        try Task.checkCancellation()
        task.resume()
        for try await response in delegate.output.stream {
            try Task.checkCancellation()
            return response
        }
        throw CancellationError()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            finish(.failure(URLError(.badServerResponse)))
            return completionHandler(.cancel)
        }
        guard http.statusCode == 200 else {
            finish(.success(Response(bytes: Data(), http: http)))
            return completionHandler(.cancel)
        }
        guard response.expectedContentLength <= limit else {
            finish(.failure(URLError(.dataLengthExceedsMaximum)))
            return completionHandler(.cancel)
        }
        self.response = http
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard data.count <= limit - buffer.count else {
            finish(.failure(URLError(.dataLengthExceedsMaximum)))
            return dataTask.cancel()
        }
        buffer.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
        else if let response { finish(.success(Response(bytes: buffer, http: response))) }
        else { finish(.failure(URLError(.badServerResponse))) }
    }

    private func finish(_ result: Result<Response, Error>) {
        switch result {
        case .success(let response):
            output.continuation.yield(response)
            output.continuation.finish()
        case .failure(let error):
            output.continuation.finish(throwing: error)
        }
    }
}

/// Decoding off the main actor bounds peak memory even for a photo gallery with many visible cells.
actor HikingImageDecoder {
    static let shared = HikingImageDecoder()

    nonisolated static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func valid(_ source: CGImageSource) -> Bool {
        guard (1...256).contains(CGImageSourceGetCount(source)),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...32_768).contains(width), (1...32_768).contains(height),
              width * height <= 128_000_000 else { return false }
        return true
    }

    func validate(_ data: Data, expectedDigest: String? = nil, mime: String? = nil) throws -> String {
        try Task.checkCancellation()
        if let mime, !mime.hasPrefix("image/"), mime != "application/octet-stream" {
            throw URLError(.cannotDecodeContentData)
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              Self.valid(source), CGImageSourceGetStatus(source) == .statusComplete,
              thumbnail(source, pixels: 2) != nil else { throw URLError(.cannotDecodeContentData) }
        if let mime, mime.lowercased().hasPrefix("image/") {
            guard let rawType = CGImageSourceGetType(source), let actual = UTType(rawType as String),
                  let declared = UTType(mimeType: mime.lowercased()),
                  actual == declared || actual.conforms(to: declared) else {
                throw URLError(.cannotDecodeContentData)
            }
        }
        let digest = Self.digest(data)
        if let expectedDigest, expectedDigest.lowercased() != digest { throw HikingOSSFileError.corruptFile }
        return digest
    }

    func image(_ data: Data, pixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return thumbnail(source, pixels: pixels)
    }

    func image(at url: URL, pixels: Int) -> UIImage? {
        guard url.isFileURL, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return thumbnail(source, pixels: pixels)
    }

    private func thumbnail(_ source: CGImageSource, pixels: Int) -> UIImage? {
        guard !Task.isCancelled, Self.valid(source), (1...4096).contains(pixels) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: thumb)
    }
}
