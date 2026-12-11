import CryptoKit
import Foundation

struct HikingPlanDraftStore {
    let baseURL: URL
    let accountID: Int64?
    let planID: String?

    private var file: URL {
        let server = SHA256.hash(data: Data(baseURL.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        let owner = accountID.map(String.init) ?? "guest"
        return URL.applicationSupportDirectory
            .appending(path: "HikingPlanDrafts/\(server)/\(owner)", directoryHint: .isDirectory)
            .appending(path: "\(planID.flatMap(UUID.init(uuidString:))?.uuidString ?? "new").json")
    }

    func load() throws -> HikingPlanDraft? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try JSONDecoder().decode(HikingPlanDraft.self, from: Data(contentsOf: file))
    }

    func save(_ draft: HikingPlanDraft) throws {
        var directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try directory.setResourceValues(resources)
        try JSONEncoder().encode(draft).write(to: file, options: [.atomic, .completeFileProtection])
    }

    func remove() throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try FileManager.default.removeItem(at: file)
    }
}
