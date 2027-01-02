import CoreLocation
import Foundation

/// Keep the projected detail separate from the overview, including across live location ticks.
struct LiveRouteDetail {
    let route: HikingPublishedRoute
    var versionID: String { route.versionId }
    let lines: [[CLLocationCoordinate2D]]

    static func focus(in routes: [HikingPublishedRoute], selectedID: String?,
                      standalone: Bool) -> HikingPublishedRoute? {
        if let selectedID { return routes.first { $0.versionId == selectedID } }
        return standalone && routes.count == 1 ? routes.first : nil
    }

    static func load(_ route: HikingPublishedRoute, api: DestinationAPI) async throws -> Self {
        if route.teamOnly == true { return try await prepare(route, for: route) }
        var version = try await api.routeForFollowing(versionID: route.versionId)
        if version.waypoints == nil {
            let metadata: HikingPublishedRoute?
            if route.waypoints != nil { metadata = route }
            else { metadata = try? await api.routeMetadata(versionID: route.versionId) }
            if let metadata, metadata.id == route.id, metadata.versionId == route.versionId {
                version.waypoints = metadata.waypoints
                version.photos = metadata.photos
                if version.elevationProfile == nil { version.elevationProfile = metadata.elevationProfile }
            }
        }
        if version.elevationProfile == nil { version.elevationProfile = route.elevationProfile }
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
        return Self(route: version, lines: projected)
    }

    @concurrent private static func project(_ lines: [[CLLocationCoordinate2D]]) async -> [[CLLocationCoordinate2D]] {
        HikingCoordinates.project(lines).filter { $0.count >= 2 }
    }
}
