import Foundation

/// Private working files. Only the flattened photo is registered with the transfer queue.
struct HikingPhotoMarkup {
    let original: Data
    let layers: Data

    func write(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        try original.write(to: folder.appendingPathComponent("source"), options: options)
        try layers.write(to: folder.appendingPathComponent("layers.json"), options: options)
    }
}
