import CryptoKit
import Foundation

struct HikingHomePlanCache {
    struct Entry: Codable {
        let summary: HikingHomePlanSummary
        let savedAt: Date

        func serverNow(at current: Date) -> Date {
            guard let reference = summary.serverTime else { return current }
            return reference.addingTimeInterval(max(0, current.timeIntervalSince(savedAt)))
        }
    }

    private let file: URL

    init(server: URL, accountID: Int64) {
        let hostKey = SHA256.hash(data: Data(server.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined()
        file = URL.applicationSupportDirectory
            .appending(path: "HikingHomePlans/\(hostKey)/\(accountID).json")
    }

    func load(now: Date = .now) -> Entry? {
        guard let bytes = try? Data(contentsOf: file), let entry = try? JSONDecoder().decode(Entry.self, from: bytes)
        else { return nil }
        let age = now.timeIntervalSince(entry.savedAt)
        guard (0...43_200).contains(age) else { clear(); return nil }
        return entry
    }

    func save(_ entry: Entry) throws {
        var directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try JSONEncoder().encode(entry).write(to: file, options: [.atomic, .completeFileProtection])
    }

    func clear() {
        try? FileManager.default.removeItem(at: file)
    }
}
