import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Quick Look requires a typed local URL. Keep originals intact and own only this presentation's files.
actor PreviewImageFiles {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    deinit { try? FileManager.default.removeItem(at: directory) }

    func image(at url: URL, title: String, isThumbnail: Bool = false) throws -> FilePreviewInput {
        try Task.checkCancellation()
        let target = try destination(CGImageSourceCreateWithURL(url as CFURL, nil))
        try FileManager.default.linkItem(at: url, to: target)
        return FilePreviewInput(fileURL: target, displayName: title, isThumbnail: isThumbnail)
    }

    func image(data: Data, title: String, isThumbnail: Bool = false) throws -> FilePreviewInput {
        try Task.checkCancellation()
        let target = try destination(CGImageSourceCreateWithData(data as CFData, nil))
        try data.write(to: target, options: .atomic)
        return FilePreviewInput(fileURL: target, displayName: title, isThumbnail: isThumbnail)
    }

    private func destination(_ source: CGImageSource?) throws -> URL {
        guard let source, HikingImageDecoder.valid(source), CGImageSourceGetStatus(source) == .statusComplete,
              let type = CGImageSourceGetType(source),
              let ext = UTType(type as String)?.preferredFilenameExtension else {
            throw URLError(.cannotDecodeContentData)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    }
}
