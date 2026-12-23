import Foundation

struct HikingRoutePublicationFiles {
    let accountID: Int64
    let activityID: UUID?
    var isRecoveredPublication = false
    var routeID: UUID?
    var libraryID: UUID?

    private var draftURL: URL {
        let name = libraryID.map { "Library-" + $0.uuidString } ?? (isRecoveredPublication ? "Recovered" : routeID.map { "Route-"+$0.uuidString } ?? activityID?.uuidString ?? "GPX")
        return URL.applicationSupportDirectory
            .appending(path: "HikingPublicationDrafts/\(accountID)", directoryHint: .isDirectory)
            .appending(path: "\(name).json")
    }

    func read() throws -> HikingRoutePublicationDraft? {
        guard FileManager.default.fileExists(atPath: draftURL.path) else { return nil }
        return try JSONDecoder().decode(HikingRoutePublicationDraft.self, from: Data(contentsOf: draftURL))
    }

    func write(_ draft: HikingRoutePublicationDraft) throws {
        var folder = draftURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try JSONEncoder().encode(draft).write(to: draftURL, options: [.atomic, .completeFileProtection])
    }
}

nonisolated struct HikingPublicationGPX: Sendable {
    typealias SourceError = HikingGPXDocument.SourceError
    let text: String
    let segments: [[[Double]]]
    let markers: [HikingGPXPoint]

    @concurrent static func read(_ url: URL) async throws -> Self {
        let imported = try await HikingGPXFiles.imported(url)
        guard let text = String(data: imported.bytes, encoding: .utf8) else { throw SourceError.invalid }
        return try make(text, parsed: imported.document)
    }

    @concurrent static func restore(_ text: String) async throws -> Self {
        try make(text, parsed: HikingGPXDocument.parse(text))
    }

    private static func make(_ text: String, parsed: HikingGPXDocument) throws -> Self {
        let lines = parsed.tracks.isEmpty ? parsed.routes : parsed.tracks
        guard lines.contains(where: { $0.points.count >= 2 }) else { throw SourceError.noTrack }
        guard lines.reduce(0, { $0 + $1.points.count }) <= 500_000 else { throw SourceError.tooManyPoints }
        return Self(text: text, segments: lines.map { $0.points.map { [$0.lon, $0.lat] } }.mapPreview(), markers: parsed.markers)
    }
}
