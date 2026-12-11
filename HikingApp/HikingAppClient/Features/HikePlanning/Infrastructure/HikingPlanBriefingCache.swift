import CryptoKit
import Foundation

struct HikingPlanBriefingCache {
    struct Entry: Codable, Identifiable {
        var id: String { briefing.planId }
        let title: String
        let savedAt: Date
        let startAllowed: Bool
        let briefing: HikingPlanMemberBriefing
    }

    private let directory: URL

    init(server: URL, accountID: Int64, workspace: URL? = nil) {
        let hostKey = SHA256.hash(data: Data(server.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined()
        let root = workspace ?? URL.applicationSupportDirectory.appending(path: "HikingPlanBriefings", directoryHint: .isDirectory)
        directory = root.appending(path: hostKey, directoryHint: .isDirectory)
            .appending(path: String(accountID), directoryHint: .isDirectory)
    }

    func save(_ briefing: HikingPlanMemberBriefing, title: String, startAllowed: Bool, now: Date = .now) throws {
        guard let file = file(for: briefing.planId) else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let record = Entry(title: title, savedAt: now, startAllowed: startAllowed, briefing: briefing)
        try JSONEncoder().encode(record).write(to: file, options: [.atomic, .completeFileProtection])
    }

    func load(_ planID: String, now: Date = .now) -> Entry? {
        guard let file = file(for: planID), let data = try? Data(contentsOf: file),
              let entry = try? JSONDecoder().decode(Entry.self, from: data),
              entry.briefing.planId.caseInsensitiveCompare(planID) == .orderedSame else { return nil }
        let age = now.timeIntervalSince(entry.savedAt)
        guard age >= 0, age <= 12 * 60 * 60 else {
            remove(planID)
            return nil
        }
        return entry
    }

    func entries() -> [Entry] {
        let paths = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return paths.filter { $0.pathExtension == "json" }
            .compactMap { load($0.deletingPathExtension().lastPathComponent) }
            .sorted { $0.savedAt > $1.savedAt }
    }

    func remove(_ planID: String) {
        guard let file = file(for: planID) else { return }
        try? FileManager.default.removeItem(at: file)
    }

    func clear() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func file(for planID: String) -> URL? {
        UUID(uuidString: planID).map { directory.appending(path: "\($0.uuidString.lowercased()).json") }
    }
}
