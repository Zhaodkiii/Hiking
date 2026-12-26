import CoreLocation
import Foundation

/// Keep the projected detail separate from the overview, including across live location ticks.
struct LiveRouteDetail {
    let versionID: String
    let lines: [[CLLocationCoordinate2D]]

    static func focus(in routes: [HikingPublishedRoute], selectedID: String?,
                      standalone: Bool) -> HikingPublishedRoute? {
        if let selectedID { return routes.first { $0.versionId == selectedID } }
        return standalone && routes.count == 1 ? routes.first : nil
    }

    static func load(_ route: HikingPublishedRoute, api: DestinationAPI) async throws -> Self {
        let version = try await api.routeForFollowing(versionID: route.versionId)
        return try await prepare(version, for: route)
    }

    static func prepare(_ version: HikingPublishedRoute, for route: HikingPublishedRoute) async throws -> Self {
        try Task.checkCancellation()
        guard version.geometryObject == nil, version.id == route.id, version.versionId == route.versionId,
              let geometry = version.geometry, geometry.hasValidReferenceGeometry else {
            throw DestinationAPIError.response
        }
        let projected = await project(geometry.lines)
        try Task.checkCancellation()
        guard !projected.isEmpty else { throw DestinationAPIError.response }
        return Self(versionID: route.versionId, lines: projected)
    }

    @concurrent private static func project(_ lines: [[CLLocationCoordinate2D]]) async -> [[CLLocationCoordinate2D]] {
        HikingCoordinates.project(lines).filter { $0.count >= 2 }
    }
}
