import CryptoKit
import Foundation

/// Value sent after the activity manifest has been admitted but before all
/// private files are available. It must be persisted before the first POST so
/// a timeout can be reconciled even if the private revision commits meanwhile.
struct HikingPendingPublicationRequest: Codable, Equatable {
    let activityId: String
    let snapshotId: String
    let destinationId: String
    let destinationRevision: Int?
    let title: String
    let description: String
    let difficulty: String
    let routeType: String
    let coverage: String
    let estimatedDurationS: Int?
    let trimStartM: Int
    let trimEndM: Int
    let confirmedUnlocatedPhotoIds: [String]?
    let routeId: String?
    let expectedVersionId: String?
    let scopeSchema: Int
    let scopeHash: String

    init(activityID: UUID, snapshotID: UUID, trackSHA256: String, photoSHA256: [UUID: String],
         input: HikingRoutePublicationInput, previous: HikingRoutePublicationDraft.Published?,
         scope: HikingPublicationScope) throws {
        guard let destination = input.destinationId.flatMap(UUID.init(uuidString:)), scope.destination == destination,
              Self.isSHA256(trackSHA256) else { throw DestinationAPIError.http(409, "SCOPE_CHANGED") }
        scopeSchema = 1
        activityId = activityID.uuidString.lowercased()
        snapshotId = snapshotID.uuidString.lowercased()
        destinationId = destination.uuidString.lowercased()
        destinationRevision = input.destinationRevision
        title = input.title.trimmingCharacters(in: .whitespacesAndNewlines)
        description = input.description.trimmingCharacters(in: .whitespacesAndNewlines)
        difficulty = input.difficulty
        routeType = input.routeType
        coverage = input.coverage
        estimatedDurationS = input.estimatedDurationMinutes.map { $0 * 60 }
        trimStartM = input.trimStartM ?? 0
        trimEndM = input.trimEndM ?? 0
        confirmedUnlocatedPhotoIds = input.confirmedUnlocatedPhotoIds?.sorted()
        routeId = previous?.routeID.lowercased()
        expectedVersionId = previous?.versionID.lowercased()
        var digest = SHA256()
        // Length-prefixed UTF-8 fields are deliberately independent of the
        // platform's JSON escaping, key ordering and floating-point formatting.
        func append(_ value: String) {
            let bytes = value.precomposedStringWithCanonicalMapping.utf8
            digest.update(data: Data("\(bytes.count):".utf8))
            digest.update(data: Data(bytes))
        }
        append(String(scopeSchema))
        append(activityId)
        append(snapshotId)
        append(trackSHA256)
        append(destinationId)
        append(destinationRevision.map(String.init) ?? "")
        append(title)
        append(description)
        append(difficulty)
        append(routeType)
        append(coverage)
        append(estimatedDurationS.map(String.init) ?? "")
        append(String(trimStartM))
        append(String(trimEndM))
        append(routeId ?? "")
        append(expectedVersionId ?? "")
        append(String(scope.points.count))
        for point in scope.points {
            append(point.id.uuidString.lowercased())
            append(point.name)
            append(point.note)
            append(String(point.lat))
            append(String(point.lon))
        }
        append(String(scope.photos.count))
        for photo in scope.photos {
            guard let hash = photoSHA256[photo.id], Self.isSHA256(hash) else {
                throw DestinationAPIError.http(409, "SCOPE_CHANGED")
            }
            append(photo.id.uuidString.lowercased())
            append(photo.waypoint?.uuidString.lowercased() ?? "")
            append(hash)
        }
        if let ids = confirmedUnlocatedPhotoIds, !ids.isEmpty {
            append("unlocated")
            append(String(ids.count))
            for id in ids { append(id) }
        }
        scopeHash = digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func isSHA256(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
