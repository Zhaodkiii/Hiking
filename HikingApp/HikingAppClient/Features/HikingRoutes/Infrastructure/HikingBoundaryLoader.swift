import Foundation
import CoreLocation

nonisolated struct HikingBoundaryObject: Codable, Sendable {
    let size: Int
    let sha256: String
    let bounds: [Double]?
}

/// Exact geometry is downloaded only after a local bounding-box hit. URLs stay in memory.
@MainActor
final class HikingBoundaryLoader {
    static let shared = HikingBoundaryLoader()

    func load(_ place: HikingDestination, api: DestinationAPI) async throws -> HikingGeometry {
        if let geometry = place.geometry { return geometry }
        guard let object = place.boundaryObject else { throw HikingOSSFileError.unavailable }
        if let current = await HikingLocalSpatial.shared.destination(server: api.baseURL, id: place.id),
           current.boundaryObject?.sha256 == object.sha256, let geometry = current.geometry { return geometry }
        try Task.checkCancellation()
        let geometry = try await HikingGeometryResources.shared.boundary(place, api: api)
        try Task.checkCancellation()
        if place.token != nil {
            try await HikingLocalSpatial.shared.install(server: api.baseURL, item: place, geometry: geometry)
        }
        return geometry
    }

    @concurrent static func decode(_ bytes: Data, expected: HikingBoundaryObject) async throws -> HikingGeometry {
        guard HikingUploadReuse.matches(bytes, sha256: expected.sha256, byteCount: expected.size),
              let geometry = try? JSONDecoder().decode(HikingGeometry.self, from: bytes),
              !geometry.polygons.isEmpty, geometry.polygons.allSatisfy({ polygon in
                  !polygon.isEmpty && polygon.allSatisfy { ring in
                      ring.count >= 4 && ring.first == ring.last && ring.allSatisfy { HikingGeometry.coordinate($0) != nil }
                  }
              }) else { throw HikingOSSFileError.corruptFile }
        return geometry
    }

    func prepare(_ places: [HikingDestination], api: DestinationAPI) async throws {
        guard !places.isEmpty else { return }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, place) in places.enumerated() {
                if index >= 4 { try await group.next() }
                try Task.checkCancellation()
                group.addTask { _ = try await self.load(place, api: api) }
            }
            try await group.waitForAll()
        }
    }
}
